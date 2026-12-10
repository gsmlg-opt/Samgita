defmodule Samgita.CLIProviders.Client do
  @moduledoc """
  A local request owns one Unix socket. Remote requests share an SSH proxy per
  host. Losing either transport only detaches the platform. A new request may
  reconnect, but a failed exchange is never retransmitted.
  """
  use GenServer, restart: :temporary

  alias SamgitaProtocol.CLISessions
  @limit 2_097_152
  @timeout 30_000

  def request(host, method, params) do
    id = Ecto.UUID.generate()
    line = Jason.encode!(CLISessions.request(method, params, id)) <> "\n"

    with true <- byte_size(line) <= 1_048_576,
         {:ok, reply} <- exchange(host, line),
         {:ok, decoded} <- Jason.decode(reply) do
      CLISessions.response(decoded, id)
    else
      false -> {:error, :request_too_large}
      {:error, %Jason.DecodeError{}} -> {:error, :invalid_host_response}
      error -> error
    end
  catch
    :exit, _ -> {:error, :disconnected}
  end

  defp exchange(%{transport: "unix", socket_path: path}, line) do
    opts = [:binary, active: false, packet: :line, packet_size: @limit, send_timeout: @timeout]

    with {:ok, socket} <- :gen_tcp.connect({:local, to_charlist(path)}, 0, opts, @timeout) do
      try do
        with :ok <- :gen_tcp.send(socket, line), do: :gen_tcp.recv(socket, 0, @timeout)
      after
        :gen_tcp.close(socket)
      end
    end
  end

  defp exchange(%{transport: "ssh"} = host, line) do
    case DynamicSupervisor.start_child(Samgita.CLIConnections, {__MODULE__, host}) do
      {:ok, pid} -> GenServer.call(pid, {:request, line}, :infinity)
      {:error, {:already_started, pid}} -> GenServer.call(pid, {:request, line}, :infinity)
      _ -> {:error, :ssh_unavailable}
    end
  end

  def start_link(host) do
    name = {:via, Registry, {Samgita.CLIRegistry, host.id}}
    GenServer.start_link(__MODULE__, host, name: name)
  end

  @impl true
  def init(host) do
    # Both remote words are restricted to shell-safe path characters by the
    # host changeset. The alias selects an operator-managed SSH config entry.
    args = [
      "-T",
      "-o",
      "BatchMode=yes",
      "-o",
      "StrictHostKeyChecking=yes",
      "-o",
      "ForwardAgent=no",
      "-o",
      "ForwardX11=no",
      "-o",
      "ClearAllForwardings=yes",
      "-o",
      "ConnectTimeout=10",
      "--",
      host.ssh_host,
      host.proxy_path,
      host.socket_path
    ]

    case System.find_executable("ssh") do
      nil ->
        {:stop, :ssh_unavailable}

      ssh ->
        {:ok,
         Port.open({:spawn_executable, ssh}, [:binary, :exit_status, {:line, @limit}, args: args]),
         60_000}
    end
  end

  @impl true
  def handle_call({:request, line}, _, port) do
    if Port.command(port, line) do
      receive do
        {^port, {:data, {:eol, response}}} -> {:reply, {:ok, response}, port, 60_000}
        {^port, _} -> {:stop, :normal, {:error, :disconnected}, port}
      after
        @timeout -> {:stop, :normal, {:error, :timeout}, port}
      end
    else
      {:stop, :normal, {:error, :disconnected}, port}
    end
  rescue
    ArgumentError -> {:stop, :normal, {:error, :disconnected}, port}
  end

  @impl true
  def handle_info(:timeout, port), do: {:stop, :normal, port}
  def handle_info({port, _}, port), do: {:stop, :normal, port}
end
