# Standalone candidate experiment, invoked explicitly outside the Mix project.
Mix.install([{:ex_mcp, "~> 1.8"}])
Logger.configure(level: :warning)
alias ExMCP.ACP.Client

defmodule QueueObservation do
  def wait do
    receive do
      {:drain, caller} -> drain(caller, 0, 0)
    end
  end

  defp drain(caller, accepted, dropped) do
    receive do
      {:acp_session_update, _, _} -> drain(caller, accepted + 1, dropped)
      {:acp_session_updates_dropped, _, n} -> drain(caller, accepted, dropped + n)
    after
      1_000 -> send(caller, {:observed, accepted, dropped})
    end
  end
end

listener = spawn(&QueueObservation.wait/0)
peer = Path.join(__DIR__, "acp_peer.py")

{:ok, client} =
  Client.start_link(
    command: [System.find_executable("python3"), peer],
    event_listener: listener,
    max_update_queue: 32,
    notify_update_drops: true
  )

try do
  {:ok, %{"sessionId" => sid}} = Client.new_session(client, System.tmp_dir!())
  {:ok, %{"stopReason" => "end_turn"}} = Client.prompt(client, sid, "burst")
  send(listener, {:drain, self()})

  receive do
    {:observed, 32, 64} -> IO.puts("96 updates, 32 received, 64 reported dropped")
    other -> raise "Unexpected queue observation: #{inspect(other)}"
  after
    3_000 -> raise "Timed out waiting for the listener"
  end
after
  Client.disconnect(client)
end
