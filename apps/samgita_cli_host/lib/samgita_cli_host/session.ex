defmodule SamgitaCliHost.Session do
  @moduledoc false
  use GenServer, restart: :temporary
  alias SamgitaCliHost.{ACP, Capacity, Config, Snapshot, Store}

  @operations ~w(prompt cancel decide recover)

  def request(config, method, params) do
    with {:ok, binding, preset} <- Config.binding(config, params),
         {:ok, pid} <- process(config, binding["session_id"]) do
      GenServer.call(pid, {method, binding, preset, params}, 30_000)
    end
  end

  defp process(config, id) do
    case Registry.lookup(SamgitaCliHost.Registry, id) do
      [{pid, _}] ->
        {:ok, pid}

      [] ->
        case DynamicSupervisor.start_child(SamgitaCliHost.Sessions, {__MODULE__, {config, id}}) do
          {:error, {:already_started, pid}} -> {:ok, pid}
          result -> result
        end
    end
  end

  def start_link({_, id} = arg),
    do:
      GenServer.start_link(__MODULE__, arg, name: {:via, Registry, {SamgitaCliHost.Registry, id}})

  @impl true
  def init({config, id}) do
    Process.flag(:trap_exit, true)

    state = %{
      dir: config.state_dir,
      file: "session-" <> id,
      record: nil,
      driver: nil,
      ring: {:queue.new(), 0},
      snapshot: nil
    }

    case Store.read(state.dir, state.file) do
      :missing ->
        {:ok, state, 60_000}

      {:ok, record} ->
        record = recover_receipt!(state, record)
        status = if record["active"], do: "uncertain", else: "interrupted"
        {:ok, %{state | record: record, snapshot: Snapshot.new(record, status)}, 60_000}

      {:error, reason} ->
        {:stop, reason}
    end
  end

  @impl true
  def handle_call({method, binding, preset, params}, _, state) do
    result =
      cond do
        state.record != nil and Map.take(state.record, Map.keys(binding)) != binding ->
          {:error, :binding_changed}

        method == "open" and state.record == nil ->
          open(binding, preset, params, state)

        state.record == nil ->
          {:error, :session_not_found}

        method in ["sync", "open"] ->
          {:ok, state}

        method in @operations and
            (method not in state.record["allowed_capabilities"] or method not in allowed(params)) ->
          {:error, :operation_unavailable}

        not is_binary(params["generation"]) or
            params["generation"] != state.snapshot["generation"] ->
          {:error, :stale_generation}

        method == "recover" ->
          recover(preset, state)

        true ->
          command(method, params, state)
      end

    case result do
      {:ok, next} ->
        {:reply, {:ok, Snapshot.view(next, params)}, next, idle(next)}

      {:receipt, receipt, next} ->
        {:reply, {:ok, Map.put(Snapshot.view(next, params), "receipt", receipt)}, next,
         idle(next)}

      {:error, reason} ->
        {:reply, {:error, reason}, state, idle(state)}

      {:error, reason, next} ->
        {:reply, {:error, reason}, next, idle(next)}
    end
  end

  defp idle(%{driver: nil}), do: 60_000
  defp idle(_), do: :infinity

  # The atomic session record couples the terminal outcome to its resume
  # checkpoint. Archiving a settled receipt can be repeated after a crash.
  defp recover_receipt!(state, %{"active" => %{"status" => status} = active} = record)
       when status in ["completed", "acknowledged"] do
    Store.write!(state.dir, receipt_name(state, active["id"]), active)
    cleared = Map.put(record, "active", nil)
    Store.write!(state.dir, state.file, cleared)
    cleared
  end

  defp recover_receipt!(_, record), do: record

  defp open(binding, preset, params, state) do
    record =
      Map.merge(binding, %{
        "mcp_servers" => Map.get(params, "mcp_servers", []),
        "allowed_capabilities" => allowed(params),
        "native_id" => nil,
        "active" => nil
      })

    start_driver(record, preset, state)
  end

  defp allowed(params) do
    case Map.get(params, "allowed_capabilities", @operations) do
      list when is_list(list) -> Enum.filter(@operations, &(&1 in list))
      _ -> []
    end
  end

  defp recover(preset, state) do
    cond do
      state.driver != nil -> {:error, :session_live}
      state.record["native_id"] == nil -> {:error, :missing_native_session}
      get_in(state.record, ["capabilities", "recover"]) != true -> {:error, :history_unavailable}
      true -> start_driver(state.record, preset, state)
    end
  end

  defp start_driver(record, preset, state) do
    with {:ok, opts} <- Config.options(preset, record["workspace"], record["mcp_servers"]),
         :ok <- Capacity.claim(record["instance_id"], preset["max_sessions"]) do
      # Persist creation intent before starting a native process. Opening again only reads it.
      Store.write!(state.dir, state.file, record)

      next = %{
        state
        | record: record,
          snapshot: Snapshot.new(record, "opening"),
          ring: {:queue.new(), 0}
      }

      case ACP.start_link(
             [
               owner: self(),
               allow_decisions:
                 Map.get(preset, "allow_decisions", true) == true and
                   "decide" in record["allowed_capabilities"],
               native_id: record["native_id"],
               trusted_snapshot: is_map(record["checkpoint"])
             ] ++ opts
           ) do
        {:ok, pid} ->
          {:ok, %{next | driver: pid}}

        _ ->
          Capacity.release()
          {:error, :driver_start_failed, interrupted(next, :driver_start_failed)}
      end
    end
  end

  defp command("prompt", %{"command_id" => id, "text" => text}, state)
       when is_binary(text) and byte_size(text) in 1..131_072 do
    if Config.valid_id?(id) do
      digest = :crypto.hash(:sha256, text) |> Base.encode16()
      active = state.record["active"]

      receipt =
        if active && active["id"] == id,
          do: {:ok, active},
          else: Store.read(state.dir, receipt_name(state, id))

      case receipt do
        {:ok, %{"digest" => ^digest} = existing} ->
          {:receipt, Map.drop(existing, ["digest"]), state}

        {:ok, _} ->
          {:error, :command_conflict}

        {:error, _} = error ->
          error

        :missing ->
          send_prompt(id, digest, text, state)
      end
    else
      {:error, :invalid_command_id}
    end
  end

  defp command(
         "cancel",
         params,
         %{snapshot: %{"status" => "running"} = s, driver: driver} = state
       )
       when is_pid(driver) do
    with true <- is_binary(params["turn_id"]) and params["turn_id"] == s["command_id"],
         :ok <- ACP.cancel(driver) do
      {:ok, change(state, Map.put(s, "status", "stopping"), %{"type" => "stopping"})}
    else
      false -> {:error, :stale_turn}
      error -> error
    end
  end

  defp command(
         "decide",
         %{"request_id" => id, "option_id" => option, "decision_id" => decision},
         %{driver: driver} = state
       )
       when is_pid(driver) do
    with true <- state.snapshot["status"] == "running",
         true <-
           Enum.any?(
             state.snapshot["pending"],
             &(&1["request_id"] == id and &1["decision_id"] == decision)
           ),
         :ok <- ACP.decide(driver, id, option) do
      {:ok, remove_pending(state, id)}
    else
      false -> {:error, :stale_request}
      error -> error
    end
  end

  defp command("reconcile", %{"command_id" => id}, state) do
    case {state.record["active"], state.snapshot["status"]} do
      {%{"id" => ^id} = active, "uncertain"} ->
        {:ok, finish(state, active, "acknowledged", "acknowledged")}

      _ ->
        {:error, :no_matching_uncertain_command}
    end
  end

  defp command("close", _, %{snapshot: %{"status" => "ready"}, driver: driver} = state)
       when is_pid(driver) do
    GenServer.stop(driver)
    Capacity.release()
    {:ok, interrupted(%{state | driver: nil}, :closed)}
  end

  defp command("close", _, %{driver: nil, snapshot: %{"status" => "interrupted"}} = state),
    do: {:ok, state}

  defp command(_, _, _), do: {:error, :invalid_session_operation}

  defp receipt_name(state, id), do: state.file <> ".command." <> id

  defp send_prompt(
         id,
         digest,
         text,
         %{record: %{"active" => nil}, driver: driver, snapshot: %{"status" => "ready"}} = state
       )
       when is_pid(driver) do
    receipt = %{"id" => id, "digest" => digest, "status" => "possibly_sent"}
    record = Map.put(state.record, "active", receipt)
    Store.write!(state.dir, state.file, record)
    state = %{state | record: record}
    event = %{"kind" => "user", "id" => "operator/" <> id, "text" => text}
    snapshot = state.snapshot |> Snapshot.item(event) |> Map.put("command_id", id)

    case ACP.prompt(driver, text) do
      :ok ->
        {:ok, change(state, Map.put(snapshot, "status", "running"), event)}

      {:error, _} ->
        GenServer.stop(driver)
        Capacity.release()
        {:ok, interrupted(%{state | driver: nil, snapshot: snapshot}, :dispatch_uncertain)}
    end
  end

  defp send_prompt(_, _, _, _), do: {:error, :session_busy}

  defp finish(state, active, status, reason) do
    receipt = Map.merge(active, %{"status" => status, "stop_reason" => reason})
    record = state.record |> Map.put("active", receipt) |> checkpoint(state.snapshot)
    Store.write!(state.dir, state.file, record)
    record = recover_receipt!(state, record)

    snapshot =
      Map.merge(state.snapshot, %{
        "status" => if(state.driver, do: "ready", else: "interrupted"),
        "command_id" => nil,
        "pending" => [],
        "stop_reason" => reason
      })

    change(%{state | record: record}, snapshot, %{"type" => "turn_end"})
  end

  @impl true
  def handle_info({:acp, pid, event}, %{driver: pid} = state) do
    next = event(event, state)
    {:noreply, next, idle(next)}
  end

  def handle_info({:EXIT, pid, _}, %{driver: pid} = state) do
    Capacity.release()
    next = interrupted(%{state | driver: nil}, state.snapshot["error"] || :driver_exit)
    {:noreply, next, idle(next)}
  end

  def handle_info(:timeout, %{driver: nil} = state), do: {:stop, :normal, state}
  def handle_info(_, state), do: {:noreply, state, idle(state)}

  defp event(%{"type" => "ready", "native_id" => native} = event, state) when is_binary(native) do
    capabilities =
      Map.put(
        event["capabilities"],
        "recover",
        event["capabilities"]["load"] == true or event["capabilities"]["resume"] == true
      )

    capabilities =
      Enum.reduce(
        @operations -- state.record["allowed_capabilities"],
        capabilities,
        &Map.put(&2, &1, false)
      )

    record = Map.merge(state.record, %{"native_id" => native, "capabilities" => capabilities})
    record = checkpoint(record, state.snapshot)
    Store.write!(state.dir, state.file, record)

    snapshot =
      Map.merge(state.snapshot, %{
        "native_id" => native,
        "status" => if(record["active"], do: "uncertain", else: "ready"),
        "capabilities" => capabilities,
        "config_options" => event["config_options"] || []
      })

    change(%{state | record: record}, snapshot, %{"type" => "ready"})
  end

  defp event(%{"type" => "history_start"} = e, state),
    do:
      change(state, Map.merge(state.snapshot, %{"items" => [], "history_truncated" => false}), e)

  defp event(%{"type" => "item", "id" => _} = e, state),
    do: change(state, Snapshot.item(state.snapshot, e), e)

  defp event(
         %{"type" => "permission", "request_id" => id} = e,
         %{snapshot: %{"status" => "running"} = s} = state
       ) do
    card =
      e
      |> Map.delete("type")
      |> Map.put("decision_id", Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false))

    pending = Enum.reject(s["pending"], &(&1["request_id"] == id)) ++ [card]
    change(state, Map.put(s, "pending", pending), e)
  end

  defp event(%{"type" => "permission_closed", "request_id" => id}, state),
    do: remove_pending(state, id)

  defp event(%{"type" => "config_options", "config_options" => opts} = e, state),
    do: change(state, Map.put(state.snapshot, "config_options", opts), e)

  defp event(
         %{"type" => "turn_end", "stop_reason" => reason},
         %{record: %{"active" => active}} = state
       )
       when is_map(active) do
    finish(state, active, "completed", reason)
  end

  defp event(%{"type" => "error", "error" => reason}, state), do: interrupted(state, reason)
  defp event(_, state), do: state

  defp remove_pending(state, id) do
    change(
      state,
      Map.update!(state.snapshot, "pending", &Enum.reject(&1, fn p -> p["request_id"] == id end)),
      %{"type" => "permission_closed"}
    )
  end

  defp interrupted(state, reason) do
    status = if state.record["active"], do: "uncertain", else: "interrupted"

    change(
      state,
      Map.merge(state.snapshot, %{
        "status" => status,
        "pending" => [],
        "error" => to_string(reason),
        "history_truncated" =>
          state.snapshot["history_truncated"] or
            to_string(reason) in ["consumer_overrun", "input_overrun"]
      }),
      %{"type" => "interrupted"}
    )
  end

  # resume does not replay history. Keep only the bounded display projection at
  # a known native turn boundary. A pending receipt still requires reconciliation.
  defp checkpoint(%{"capabilities" => %{"load" => false, "resume" => true}} = record, snapshot),
    do: Map.put(record, "checkpoint", Map.take(snapshot, ["items", "history_truncated"]))

  defp checkpoint(record, _), do: Map.delete(record, "checkpoint")

  defp change(state, snapshot, event) do
    snapshot = Snapshot.bump(snapshot)
    %{state | snapshot: snapshot, ring: Snapshot.checkpoint(state.ring, snapshot, event)}
  end

  @impl true
  def format_status(status),
    do: Map.merge(status, %{state: :redacted, message: :redacted, log: [], reason: :redacted})
end
