defmodule SamgitaCliHost.JournalLock do
  @moduledoc false
  use GenServer

  def start_link(dir), do: GenServer.start_link(__MODULE__, dir)

  @impl true
  def init(dir), do: {:ok, acquire_journal!(dir)}

  # flock also excludes a second release configured with a different socket and
  # the same journal. The kernel releases it when the supervisor or BEAM exits.
  defp acquire_journal!(dir) do
    script = Application.app_dir(:samgita_cli_host, "priv/hold_journal.py")
    python = System.find_executable("python3") || raise "python3 required for journal locking"

    port =
      Port.open({:spawn_executable, python}, [
        :binary,
        :exit_status,
        {:line, 32},
        args: [script, dir]
      ])

    receive do
      {^port, {:data, {:eol, "ready"}}} -> port
      {^port, {:exit_status, _}} -> raise "journal locked or unavailable"
    after
      5000 ->
        Port.close(port)
        raise "journal lock timeout"
    end
  end

  @impl true
  def handle_info({port, {:exit_status, _}}, port), do: {:stop, :journal_lock_lost, port}
  def handle_info(_, state), do: {:noreply, state}
end
