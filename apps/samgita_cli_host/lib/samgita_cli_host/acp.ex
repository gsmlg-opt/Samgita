defmodule SamgitaCliHost.ACP do
  @moduledoc """
  Owns one ACP v1 stdio process and serializes requests for its native session.
  Options, including the executable, environment, MCP servers and resolved cwd,
  are supplied by the host's instance and workspace configuration.
  """
  use GenServer

  alias SamgitaCliHost.ACP.Items
  @max_frame 1_048_576
  @startup_timeout 30_000
  @decision_timeout 300_000
  @max_queued_updates 128

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)
  def prompt(pid, text), do: GenServer.call(pid, {:prompt, text})
  def cancel(pid), do: GenServer.call(pid, :cancel)

  def decide(pid, request_id, option_id),
    do: GenServer.call(pid, {:decide, request_id, option_id})

  @doc "Initializes a disposable process and returns handshake metadata."
  def probe(opts) do
    opts = opts |> Keyword.put(:owner, self()) |> Keyword.put(:probe, true)

    with {:ok, pid} <- GenServer.start(__MODULE__, opts) do
      ref = Process.monitor(pid)

      try do
        receive do
          {:acp, ^pid, %{"type" => "ready"} = info} -> {:ok, Map.delete(info, "type")}
          {:acp, ^pid, %{"type" => "error", "error" => reason}} -> {:error, reason}
          {:DOWN, ^ref, :process, ^pid, _} -> {:error, :cli_exited}
        after
          @startup_timeout + 1_000 -> {:error, :handshake_timeout}
        end
      after
        Process.demonitor(ref, [:flush])
        if Process.alive?(pid), do: GenServer.stop(pid, :normal)
      end
    end
  catch
    :exit, _ -> {:error, :cli_exited}
  end

  @impl true
  def init(opts) do
    Process.flag(:sensitive, true)
    Process.flag(:trap_exit, true)
    owner = Keyword.fetch!(opts, :owner)
    path = Keyword.fetch!(opts, :executable)
    env = Keyword.get(opts, :env, %{})
    cwd = Keyword.fetch!(opts, :cwd)
    args = Keyword.get(opts, :args, [])

    # erlexec takes an argv list directly. Clear the parent's environment and
    # give this CLI its own process group. Stderr goes to /dev/null.
    os_opts = [
      :stdin,
      :stdout,
      :kill_group,
      group: 0,
      kill_timeout: 1,
      cd: cwd,
      env: [:clear | Map.to_list(env)],
      stderr: :null
    ]

    with true <- Path.type(path) == :absolute and Path.type(cwd) == :absolute,
         {:ok, process, os_pid} <- :exec.run_link([path | args], os_opts) do
      state = %{
        owner: owner,
        owner_ref: Process.monitor(owner),
        process: process,
        os_pid: os_pid,
        cwd: cwd,
        servers: Keyword.get(opts, :mcp_servers, []),
        probe: opts[:probe] == true,
        version_command:
          if(opts[:probe] == true and opts[:profile] == "grok-build", do: {path, os_opts}),
        native_id: opts[:native_id],
        trusted_snapshot: opts[:trusted_snapshot] == true,
        allow_decisions: Keyword.get(opts, :allow_decisions, true),
        phase: :initialize,
        wire_id: 1,
        turn: nil,
        decisions: %{},
        buffer: "",
        item_namespace: Base.url_encode64(:crypto.strong_rand_bytes(9), padding: false),
        history_turn: 0,
        serial: 0,
        chunk: nil,
        diagnostic: %{},
        timer: Process.send_after(self(), :setup_timeout, @startup_timeout)
      }

      {:ok, state, {:continue, :initialize}}
    else
      _ -> {:stop, :cli_start_failed}
    end
  rescue
    _ -> {:stop, :invalid_process_options}
  end

  @impl true
  def handle_continue(:initialize, state) do
    params = %{
      "protocolVersion" => 1,
      "clientCapabilities" => %{},
      "clientInfo" => %{
        "name" => "samgita-cli-host",
        "version" => Application.spec(:samgita_cli_host, :vsn) |> to_string()
      }
    }

    case request(state, state.wire_id, "initialize", params) do
      :ok -> {:noreply, state}
      {:error, reason} -> stop_with(reason, state)
    end
  end

  @impl true
  def handle_call({:prompt, text}, _from, %{phase: :ready, turn: nil} = state)
      when is_binary(text) and byte_size(text) > 0 do
    id = state.wire_id + 1
    params = %{"sessionId" => state.native_id, "prompt" => [%{"type" => "text", "text" => text}]}

    case request(state, id, "session/prompt", params) do
      :ok -> {:reply, :ok, %{state | turn: id, wire_id: id, chunk: nil}}
      failure -> {:reply, failure, state}
    end
  end

  def handle_call(:cancel, _from, %{phase: :ready, turn: id} = state) when is_integer(id) do
    case wire(state, %{
           "method" => "session/cancel",
           "params" => %{"sessionId" => state.native_id}
         }) do
      :ok ->
        case cancel_decisions(%{state | phase: :stopping}) do
          {:ok, state} -> {:reply, :ok, state}
          {:error, reason} -> stop_call(reason, state)
        end

      failure ->
        {:reply, failure, state}
    end
  end

  def handle_call({:decide, id, option}, _from, state) do
    with {:ok, %{options: options}} <- Map.fetch(state.decisions, id),
         true <- MapSet.member?(options, option),
         :ok <- decision(state, id, %{"outcome" => "selected", "optionId" => option}) do
      {:reply, :ok, forget_decision(state, id)}
    else
      _ -> {:reply, {:error, :decision_unavailable}, state}
    end
  end

  def handle_call(_, _from, state), do: {:reply, {:error, :not_available}, state}

  @impl true
  def handle_info({:stdout, os_pid, bytes}, %{os_pid: os_pid} = state) do
    result =
      if overloaded?(self(), 2048),
        do: {:error, :input_overrun},
        else: frames(state.buffer <> bytes, %{state | buffer: ""})

    case result do
      {:ok, state} -> {:noreply, state}
      {:error, reason} -> stop_with(reason, state)
    end
  end

  def handle_info({:decision_timeout, id, token}, state) do
    case state.decisions[id] do
      %{token: ^token} ->
        case decision(state, id, %{"outcome" => "cancelled"}) do
          :ok -> {:noreply, forget_decision(state, id)}
          {:error, reason} -> stop_with(reason, state)
        end

      _ ->
        {:noreply, state}
    end
  end

  def handle_info(:setup_timeout, %{phase: phase} = state)
      when phase in [:initialize, :new, :load, :resume],
      do: stop_with(:handshake_timeout, state)

  def handle_info({:EXIT, process, _}, %{process: process} = state),
    do: stop_with(:cli_exited, state)

  def handle_info({:EXIT, pid, _}, %{owner: pid} = state), do: {:stop, :normal, state}

  def handle_info({:DOWN, ref, :process, _, _}, %{owner_ref: ref} = state),
    do: {:stop, :normal, state}

  def handle_info(_, state), do: {:noreply, state}

  @impl true
  def format_status(status) do
    Map.merge(status, %{state: :redacted, reason: :driver_stopped, message: :redacted, log: []})
  end

  @impl true
  def terminate(_, state) do
    if Process.alive?(state.process), do: :exec.stop(state.process)
    :ok
  catch
    :exit, _ -> :ok
  end

  defp frames(bytes, state) do
    case :binary.match(bytes, "\n") do
      :nomatch when byte_size(bytes) <= @max_frame ->
        {:ok, %{state | buffer: bytes}}

      {length, 1} when length <= @max_frame ->
        <<line::binary-size(length), "\n", rest::binary>> = bytes

        with {:ok, %{"jsonrpc" => "2.0"} = message} <- JSON.decode(line),
             {:ok, state} <- dispatch(message, state) do
          frames(rest, state)
        else
          {:error, reason} when is_atom(reason) -> {:error, reason}
          _ -> {:error, :invalid_frame}
        end

      _ ->
        {:error, :frame_too_large}
    end
  end

  defp dispatch(
         %{"method" => "session/update", "params" => %{"sessionId" => sid, "update" => u}},
         %{native_id: sid, phase: phase} = state
       )
       when is_binary(sid) and is_map(u) and phase in [:load, :ready, :stopping] do
    {events, state} = Items.project(u, state)
    # A browser reads the host snapshot independently. If the host process
    # itself falls behind, stop the writer and surface a recoverable gap.
    Enum.reduce_while(events, {:ok, state}, fn event, acc ->
      cond do
        overloaded?(state.owner, @max_queued_updates) ->
          {:halt, {:error, :consumer_overrun}}

        event["type"] == "config_options" and not valid_options?(event["config_options"]) ->
          {:halt, {:error, :invalid_config_options}}

        true ->
          emit(state, event)
          {:cont, acc}
      end
    end)
  end

  defp dispatch(
         %{
           "method" => "session/request_permission",
           "id" => id,
           "params" => %{"sessionId" => sid, "options" => choices, "toolCall" => tool}
         },
         %{native_id: sid} = state
       )
       when (is_integer(id) or is_binary(id)) and is_list(choices) and is_map(tool) do
    options = for %{"optionId" => opt} <- choices, is_binary(opt), do: opt
    tool = Map.take(tool, ["toolCallId", "title", "kind", "status"])
    payload = %{"type" => "permission", "request_id" => id, "options" => choices, "tool" => tool}

    cond do
      Map.has_key?(state.decisions, id) ->
        {:error, :duplicate_request_id}

      state.phase != :ready or is_nil(state.turn) or not state.allow_decisions or
        map_size(state.decisions) >= 32 or options == [] or length(options) != length(choices) or
          IO.iodata_length(JSON.encode_to_iodata!(payload)) > 12_288 ->
        with :ok <- decision(state, id, %{"outcome" => "cancelled"}), do: {:ok, state}

      true ->
        token = make_ref()
        timer = Process.send_after(self(), {:decision_timeout, id, token}, @decision_timeout)
        pending = %{token: token, timer: timer, options: MapSet.new(options)}

        emit(state, payload)

        {:ok, %{state | decisions: Map.put(state.decisions, id, pending)}}
    end
  end

  defp dispatch(%{"method" => "$/cancel_request", "params" => %{"requestId" => id}}, state),
    do: {:ok, forget_decision(state, id)}

  defp dispatch(%{"method" => _, "id" => id}, state) do
    with :ok <-
           wire(state, %{
             "id" => id,
             "error" => %{"code" => -32601, "message" => "Method not supported"}
           }),
         do: {:ok, state}
  end

  defp dispatch(%{"method" => _}, state), do: {:ok, state}

  defp dispatch(%{"id" => id, "result" => response}, %{phase: :initialize, wire_id: id} = state) do
    case response do
      %{"protocolVersion" => 1, "agentCapabilities" => capabilities} when is_map(capabilities) ->
        info = object(response["agentInfo"])
        session = object(capabilities["sessionCapabilities"])
        mcp = object(capabilities["mcpCapabilities"])

        caps = %{
          "prompt" => true,
          "cancel" => true,
          "decide" => state.allow_decisions,
          "load" => capabilities["loadSession"] == true,
          "resume" => is_map(session["resume"]),
          "http_mcp" => mcp["http"] == true
        }

        diagnostic = %{
          "protocol_version" => 1,
          "agent_name" => label(info["name"]),
          "binary_version" => label(info["version"]),
          "login_status" => "unknown",
          "capabilities" => caps,
          "limits" => ["client_filesystem", "client_terminal"]
        }

        begin_session(%{state | diagnostic: diagnostic})

      _ ->
        {:error, :unsupported_handshake}
    end
  end

  defp dispatch(%{"id" => id, "result" => result}, %{phase: phase, wire_id: id} = state)
       when phase in [:new, :load, :resume] and is_map(result) do
    sid = Map.get(result, "sessionId", state.native_id)

    options = Map.get(result, "configOptions", [])

    cond do
      not is_binary(sid) or sid == "" or byte_size(sid) > 1024 or
          (phase != :new and sid != state.native_id) ->
        {:error, :invalid_session_id}

      not valid_options?(options) ->
        {:error, :invalid_config_options}

      true ->
        ready(%{state | native_id: sid}, %{
          "native_id" => sid,
          "config_options" => options,
          "recovery_mode" => Atom.to_string(phase)
        })
    end
  end

  defp dispatch(%{"id" => id, "result" => %{"stopReason" => reason}}, %{turn: id} = state)
       when is_integer(id) and is_binary(reason) do
    with {:ok, state} <- cancel_decisions(state) do
      emit(state, %{"type" => "turn_end", "stop_reason" => reason})
      {:ok, %{state | phase: :ready, turn: nil, chunk: nil}}
    end
  end

  defp dispatch(%{"id" => id, "error" => %{"code" => code}}, %{wire_id: id} = _state) do
    {:error, if(code == -32000, do: :authentication_required, else: :rpc_error)}
  end

  defp dispatch(%{"id" => id}, %{wire_id: id}), do: {:error, :invalid_response}
  defp dispatch(_, state), do: {:ok, state}

  defp begin_session(
         %{probe: true, diagnostic: %{"binary_version" => nil}, version_command: {path, opts}} =
           state
       ) do
    ready(state, %{"binary_version" => grok_version(path, opts)})
  end

  defp begin_session(%{probe: true} = state), do: ready(state, %{})

  defp begin_session(state) do
    capabilities = state.diagnostic["capabilities"]

    cond do
      state.servers != [] and not capabilities["http_mcp"] -> {:error, :http_mcp_unavailable}
      is_nil(state.native_id) -> start_session(:new, state)
      capabilities["load"] -> start_session(:load, state)
      capabilities["resume"] and state.trusted_snapshot -> start_session(:resume, state)
      true -> {:error, :history_unavailable}
    end
  end

  defp start_session(phase, state) do
    params = %{"cwd" => state.cwd, "mcpServers" => state.servers}
    params = if phase == :new, do: params, else: Map.put(params, "sessionId", state.native_id)
    id = state.wire_id + 1

    with :ok <- request(state, id, "session/" <> Atom.to_string(phase), params) do
      if phase == :load, do: emit(state, %{"type" => "history_start"})
      {:ok, %{state | wire_id: id, phase: phase}}
    end
  end

  defp ready(state, metadata) do
    Process.cancel_timer(state.timer)
    emit(state, state.diagnostic |> Map.merge(metadata) |> Map.put("type", "ready"))
    {:ok, %{state | phase: :ready, chunk: nil}}
  end

  defp cancel_decisions(state) do
    Enum.reduce_while(Map.keys(state.decisions), {:ok, state}, fn id, {:ok, acc} ->
      case decision(acc, id, %{"outcome" => "cancelled"}) do
        :ok -> {:cont, {:ok, forget_decision(acc, id)}}
        error -> {:halt, error}
      end
    end)
  end

  defp forget_decision(state, id) do
    case Map.pop(state.decisions, id) do
      {nil, _} ->
        state

      {%{timer: timer}, pending} ->
        Process.cancel_timer(timer)
        emit(state, %{"type" => "permission_closed", "request_id" => id})
        %{state | decisions: pending}
    end
  end

  defp decision(state, id, outcome),
    do: wire(state, %{"id" => id, "result" => %{"outcome" => outcome}})

  defp request(state, id, method, params),
    do: wire(state, %{"id" => id, "method" => method, "params" => params})

  defp wire(state, body) do
    json = JSON.encode!(Map.put(body, "jsonrpc", "2.0"))

    if byte_size(json) <= @max_frame do
      case :exec.send(state.process, json <> "\n") do
        :ok -> :ok
        _ -> {:error, :write_failed}
      end
    else
      {:error, :frame_too_large}
    end
  catch
    :exit, _ -> {:error, :write_failed}
  end

  # Unified Grok omits agentInfo. Only explicit probes launch the documented
  # --version command. Bound both wait and output, and retain the version only.
  defp grok_version(path, opts) do
    case :exec.run_link([path, "--version"], opts) do
      {:ok, pid, os_pid} ->
        try do
          read_version(pid, os_pid, "", System.monotonic_time(:millisecond) + 2_000)
        after
          if Process.alive?(pid), do: :exec.stop(pid)
        end

      _ ->
        nil
    end
  end

  defp read_version(pid, os_pid, output, deadline) do
    receive do
      {:stdout, ^os_pid, bytes} when byte_size(bytes) + byte_size(output) <= 1024 ->
        read_version(pid, os_pid, output <> bytes, deadline)

      {:stdout, ^os_pid, _} ->
        nil

      {:EXIT, ^pid, :normal} ->
        case Regex.run(~r/\Agrok (\d+\.\d+\.\d+(?:[-+][a-zA-Z0-9.-]+)?)(?:\s|$)/, output) do
          [_, version] -> version
          _ -> nil
        end

      {:EXIT, ^pid, _} ->
        nil
    after
      max(0, deadline - System.monotonic_time(:millisecond)) -> nil
    end
  end

  defp object(value) when is_map(value), do: value
  defp object(_), do: %{}

  defp label(value) when is_binary(value) and byte_size(value) <= 256, do: value
  defp label(_), do: nil

  defp valid_options?(options),
    do: is_list(options) and IO.iodata_length(JSON.encode_to_iodata!(options)) <= 131_072

  defp overloaded?(pid, limit) do
    case Process.info(pid, :message_queue_len) do
      {:message_queue_len, count} -> count > limit
      nil -> true
    end
  end

  defp emit(state, event), do: send(state.owner, {:acp, self(), event})

  defp stop_with(reason, state) do
    emit(state, %{"type" => "error", "error" => to_string(reason)})
    {:stop, :normal, state}
  end

  defp stop_call(reason, state) do
    emit(state, %{"type" => "error", "error" => to_string(reason)})
    {:stop, :normal, {:error, reason}, state}
  end
end
