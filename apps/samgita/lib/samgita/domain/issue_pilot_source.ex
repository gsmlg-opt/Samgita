defmodule Samgita.Domain.IssuePilotSource do
  @moduledoc "One immutable GitHub issue snapshot, with a separate stop reason for source drift."
  use Samgita.Schema

  schema "issue_pilot_sources" do
    field(:project_id, :binary_id)
    field(:mapping_id, :binary_id)
    field(:receipt_id, :binary_id)
    field(:host, :string)
    field(:repository_id, :string)
    field(:issue_id, :string)
    field(:label_id, :string)
    field(:sender_id, :string)
    field(:pilot, :map)
    field(:content_digest, :string)
    field(:issue_updated_at, :utc_datetime_usec)
    field(:hold_reason, :string)
    timestamps()
  end
end
