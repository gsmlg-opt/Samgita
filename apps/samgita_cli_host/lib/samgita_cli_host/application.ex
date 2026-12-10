defmodule SamgitaCliHost.Application do
  use Application

  @impl true
  def start(_type, _args) do
    children = [
      {Registry, keys: :unique, name: SamgitaCliHost.Registry},
      {DynamicSupervisor, strategy: :one_for_one, name: SamgitaCliHost.Sessions},
      {Task.Supervisor, name: SamgitaCliHost.Connections},
      SamgitaCliHost.Capacity
    ]

    children =
      case System.get_env("SAMGITA_CLI_HOST_CONFIG") do
        nil ->
          children

        path ->
          config = SamgitaCliHost.Config.load!(path)

          [{SamgitaCliHost.JournalLock, config.state_dir}] ++
            children ++ [{SamgitaCliHost.Listener, config}]
      end

    Supervisor.start_link(children,
      strategy: :one_for_all,
      name: SamgitaCliHost.Supervisor
    )
  end
end
