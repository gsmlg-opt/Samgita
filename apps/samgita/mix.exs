defmodule Samgita.MixProject do
  use Mix.Project

  def project do
    [
      app: :samgita,
      version: "0.6.5",
      build_path: "../../_build",
      config_path: "../../config/config.exs",
      deps_path: "../../deps",
      lockfile: "../../mix.lock",
      elixir: "~> 1.18",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      deps: deps()
    ]
  end

  def application do
    [mod: {Samgita.Application, []}, extra_applications: [:logger, :runtime_tools]]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:samgita_protocol, path: "../samgita_protocol"},
      {:samgita_protocol_websocket, path: "../samgita_protocol_websocket"},
      {:samgita_codex_driver, path: "../samgita_codex_driver"},
      {:secrethub_sdk, "~> 1.0.0-rc.43"},
      {:ecto_sql, "~> 3.15"},
      {:postgrex, "~> 0.23"},
      {:phoenix_pubsub, "~> 2.4"},
      {:styx, "~> 0.2"},
      {:jason, "~> 1.4"},
      {:tzdata, "~> 1.2"},
      {:http_fetch, "~> 1.0"}
    ]
  end
end
