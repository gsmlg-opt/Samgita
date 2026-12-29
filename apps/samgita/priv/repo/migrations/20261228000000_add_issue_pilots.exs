defmodule Samgita.Repo.Migrations.AddIssuePilots do
  use Ecto.Migration

  def change do
    create table(:issue_pilot_sources, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :project_id, references(:projects, type: :uuid, on_delete: :restrict), null: false

      add :mapping_id, references(:github_project_mappings, type: :uuid, on_delete: :restrict),
        null: false

      # The immutable receipt contains the original bounded issue content and project event IDs.
      add :receipt_id, references(:github_deliveries, type: :uuid, on_delete: :restrict),
        null: false

      add :host, :string, null: false
      add :repository_id, :string, null: false
      add :issue_id, :string, null: false
      add :label_id, :string, null: false
      add :sender_id, :string, null: false
      add :pilot, :map, null: false
      add :content_digest, :string, null: false
      add :issue_updated_at, :utc_datetime_usec, null: false
      add :hold_reason, :string
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:issue_pilot_sources, [:project_id, :host, :repository_id, :issue_id],
             name: :issue_pilot_sources_identity
           )

    alter table(:tasks) do
      add :pilot_source_id, references(:issue_pilot_sources, type: :uuid, on_delete: :restrict)
    end

    create unique_index(:tasks, [:pilot_source_id], where: "pilot_source_id IS NOT NULL")

    # Reopening a completed pilot must also respect the one-in-flight limit.
    create unique_index(:tasks, [:project_id],
             name: :one_active_issue_pilot_per_project,
             where:
               "pilot_source_id IS NOT NULL AND (state NOT IN ('accepted', 'cancelled') OR execution_hold)"
           )
  end
end
