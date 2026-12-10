defmodule Samgita.CLIProviders.Host do
  use Samgita.Schema

  schema "cli_hosts" do
    field :name, :string
    field :transport, :string
    field :socket_path, :string
    field :ssh_host, :string
    field :proxy_path, :string, default: "samgita-cli-proxy"
    timestamps()
  end
end

defmodule Samgita.CLIProviders.Instance do
  use Samgita.Schema

  schema "cli_instances" do
    field :host_id, :binary_id
    field :name, :string
    field :profile, :string
    field :account_version, :string
    field :enabled, :boolean, default: false
    field :allowed_capabilities, {:array, :string}, default: ~w(prompt cancel decide recover)
    field :diagnostics, :map, default: %{}
    timestamps()
  end
end

defmodule Samgita.CLIProviders.Workspace do
  use Samgita.Schema

  schema "cli_workspaces" do
    field :host_id, :binary_id
    field :project_id, :binary_id
    field :repository_id, :binary_id
    field :path, :string
    field :default_instance_id, :binary_id
    field :mcp_servers, {:array, :string}, default: []
    field :instance_ids, {:array, :binary_id}, virtual: true, default: []
    timestamps()
  end
end

defmodule Samgita.CLIProviders.Binding do
  use Ecto.Schema
  @primary_key false
  schema "cli_workspace_instances" do
    field :host_id, :binary_id
    field :workspace_id, :binary_id, primary_key: true
    field :instance_id, :binary_id, primary_key: true
  end
end

defmodule Samgita.CLIProviders.Session do
  use Samgita.Schema

  schema "cli_sessions" do
    field :project_id, :binary_id
    field :workspace_id, :binary_id
    field :instance_id, :binary_id
    field :account_version, :string
    field :native_id, :string
    field :generation, :string
    field :cursor, :integer, default: 0
    field :revision, :integer, default: 0
    field :status, :string, default: "opening"
    timestamps()
  end
end
