defmodule SamgitaCliHost.MixProject do
  use Mix.Project

  def project do
    [
      app: :samgita_cli_host,
      version: "0.6.1",
      elixir: "~> 1.18",
      build_path: "_build",
      deps_path: "deps",
      lockfile: "mix.lock",
      config_path: "config/config.exs",
      deps: [{:erlexec, "~> 2.6.8"}],
      releases: [samgita_cli_host: [include_executables_for: [:unix], cookie: "nocookie"]]
    ]
  end

  def application do
    [mod: {SamgitaCliHost.Application, []}, extra_applications: [:crypto, :logger]]
  end
end
