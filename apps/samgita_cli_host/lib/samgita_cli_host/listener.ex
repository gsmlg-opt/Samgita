defmodule SamgitaCliHost.Listener do
  @moduledoc false
  use GenServer
  alias SamgitaCliHost.{ACP, Config, Session}
  @capability "cli_sessions.v1"
  @max_request 1_048_576
  @max_response 2_097_152
  @methods ~w(open sync recover prompt cancel decide reconcile close)

  def start_link(config), do: GenServer.start_link(__MODULE__, config)
  @impl true
  def init(config) do
    path = String.to_charlist(config.socket)
    # A killed BEAM leaves the directory entry; a live listener must keep ownership.
    case File.lstat(config.socket) do
      {:ok, %File.Stat{type: :other}} ->
        case :gen_tcp.connect({:local, path}, 0, [:binary, active: false], 1000) do
          {:error, :econnrefused} ->
            File.rm!(config.socket)

          {:ok, socket} ->
            :gen_tcp.close(socket)
            raise "host socket already in use"

          _ ->
            raise "unable to check host socket"
        end

      {:error, :enoent} ->
        :ok

      _ ->
        raise "invalid host socket path"
    end

    {:ok, listen} =
      :gen_tcp.listen(0, [
        :binary,
        ip: {:local, path},
        active: false,
        packet: :line,
        packet_size: @max_request,
        send_timeout: 10_000,
        send_timeout_close: true,
        backlog: 32
      ])

    File.chmod!(config.socket, 0o600)
    spawn_link(fn -> accept(config, listen) end)
    {:ok, {config.socket, listen}}
  end

  defp accept(config, listener) do
    case :gen_tcp.accept(listener) do
      {:ok, socket} ->
        {:ok, pid} =
          Task.Supervisor.start_child(SamgitaCliHost.Connections, fn ->
            receive do
              :serve -> serve(config, socket)
            after
              5_000 -> :ok
            end
          end)

        case :gen_tcp.controlling_process(socket, pid) do
          :ok -> send(pid, :serve)
          _ -> :gen_tcp.close(socket)
        end

        accept(config, listener)

      {:error, :closed} ->
        :ok

      {:error, reason} ->
        exit({:accept, reason})
    end
  end

  defp serve(config, socket) do
    with {:ok, frame} <- :gen_tcp.recv(socket, 0, 60_000),
         response = decode(config, frame),
         :ok <- :gen_tcp.send(socket, [response, "\n"]) do
      serve(config, socket)
    else
      _ -> :gen_tcp.close(socket)
    end
  end

  defp decode(config, frame) do
    case JSON.decode(frame) do
      {:ok,
       %{
         "id" => id,
         "v" => 1,
         "capability" => @capability,
         "method" => method,
         "params" => params
       }}
      when is_binary(id) and byte_size(id) <= 128 and is_map(params) ->
        envelope(id, safe_dispatch(config, method, params))

      {:ok, %{"id" => id}} when is_binary(id) and byte_size(id) <= 128 ->
        envelope(id, {:error, :unsupported_protocol})

      _ ->
        envelope(nil, {:error, :invalid_request})
    end
  end

  defp safe_dispatch(config, method, params) do
    cond do
      Map.get(params, "required_policies", []) != [] -> {:error, :unverified_policy}
      method == "probe" -> probe(config, params)
      method in @methods -> Session.request(config, method, params)
      true -> {:error, :unknown_method}
    end
  rescue
    _ -> {:error, :host_error}
  catch
    :exit, _ -> {:error, :host_unavailable}
  end

  defp probe(config, %{"instance_id" => id} = params) do
    with {:ok, preset} <- Config.preset(config, id),
         true <-
           params["profile"] == preset["profile"] and
             params["account_version"] == preset["account_version"],
         {:ok, opts} <- Config.options(preset, preset["config_dir"], []),
         {:ok, diagnostics} <-
           ACP.probe(
             Keyword.put(opts, :allow_decisions, Map.get(preset, "allow_decisions", true) == true)
           ) do
      {:ok,
       Map.merge(diagnostics, %{
         "instance_id" => id,
         "profile" => preset["profile"],
         "account_version" => preset["account_version"],
         "verified_policies" => []
       })}
    else
      false -> {:error, :invalid_binding}
      error -> error
    end
  end

  defp probe(_, _), do: {:error, :invalid_request}

  defp envelope(id, result) do
    base = %{"v" => 1, "capability" => @capability, "id" => id}

    reply =
      case result do
        {:ok, value} ->
          Map.put(base, "result", value)

        {:error, code} when is_atom(code) ->
          Map.put(base, "error", %{"code" => Atom.to_string(code)})

        {:error, code} when is_binary(code) and byte_size(code) <= 128 ->
          Map.put(base, "error", %{"code" => code})

        _ ->
          Map.put(base, "error", %{"code" => "host_error"})
      end

    json = JSON.encode_to_iodata!(reply)

    if IO.iodata_length(json) <= @max_response - 1,
      do: json,
      else: JSON.encode_to_iodata!(Map.put(base, "error", %{"code" => "snapshot_too_large"}))
  end

  @impl true
  def terminate(_, {path, listen}) do
    :gen_tcp.close(listen)
    File.rm(path)
    :ok
  end

  @impl true
  def format_status(status), do: Map.put(status, :state, :redacted)
end
