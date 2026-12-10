defmodule Samgita.Repo.Migrations.AddCliSessions do
  use Ecto.Migration

  def change do
    create table(:cli_hosts, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :name, :text, null: false
      add :transport, :text, null: false
      add :socket_path, :text, null: false
      add :ssh_host, :text
      add :proxy_path, :text, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:cli_hosts, [:name])

    create table(:cli_instances, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :host_id, references(:cli_hosts, type: :uuid), null: false
      add :name, :text, null: false
      add :profile, :text, null: false
      add :account_version, :text, null: false
      add :enabled, :boolean, null: false, default: false
      add :allowed_capabilities, {:array, :text}, null: false
      add :diagnostics, :map, null: false, default: %{}
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:cli_instances, [:host_id, :name])
    create unique_index(:cli_instances, [:id, :host_id])

    create table(:cli_workspaces, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :host_id, references(:cli_hosts, type: :uuid), null: false
      add :project_id, :uuid, null: false

      add :repository_id,
          references(:project_repositories,
            column: :repository_id,
            with: [project_id: :project_id],
            type: :uuid
          ),
          null: false

      add :path, :text, null: false
      add :default_instance_id, references(:cli_instances, type: :uuid, with: [host_id: :host_id])
      add :mcp_servers, {:array, :text}, null: false, default: []
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:cli_workspaces, [:host_id, :project_id, :repository_id, :path])
    create unique_index(:cli_workspaces, [:id, :host_id])
    create unique_index(:cli_workspaces, [:id, :project_id])

    create table(:cli_workspace_instances, primary_key: false) do
      add :host_id, :uuid, null: false

      add :workspace_id, references(:cli_workspaces, type: :uuid, with: [host_id: :host_id]),
        primary_key: true

      add :instance_id, references(:cli_instances, type: :uuid, with: [host_id: :host_id]),
        primary_key: true
    end

    create table(:cli_sessions, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :project_id, :uuid, null: false

      add :workspace_id,
          references(:cli_workspaces, type: :uuid, with: [project_id: :project_id]),
          null: false

      add :instance_id,
          references(:cli_workspace_instances,
            type: :uuid,
            column: :instance_id,
            with: [workspace_id: :workspace_id]
          ),
          null: false

      add :account_version, :text, null: false
      add :status, :text, null: false
      add :generation, :text
      add :native_id, :text
      add :cursor, :bigint, default: 0, null: false
      add :revision, :bigint, default: 0, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create index(:cli_sessions, [:project_id, :inserted_at])
  end
end
