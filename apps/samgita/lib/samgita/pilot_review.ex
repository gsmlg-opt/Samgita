defmodule Samgita.PilotReview do
  @moduledoc """
  Pull-request verification for pilot tasks. Perform external reads between
  transactions and compare the snapshot again under the normal decision lock.
  No external response, report, or green check makes a decision on its own.
  """
  import Ecto.Query
  alias Samgita.{Commands, Error, IssuePilots, PilotEvidence, Repo}
  alias Samgita.Domain.{Task, TaskAttempt, ArtifactReference, IssuePilotSource}

  def validate_submission!(%Task{pilot_source_id: nil}, _, _), do: :ok

  def validate_submission!(
        task,
        attempt,
        %{"outcome" => "succeeded", "effects_resolved" => true} = attrs
      ) do
    with %{} = pilot <- IssuePilots.for_task(task),
         {:ok, change} <- PilotEvidence.submission(task.id, pilot, attrs["result"]),
         true <- artifact?(task, attempt, change, attrs["result"]) do
      :ok
    else
      _ -> Commands.fail!(:invalid, %{reason: "pilot_submission_incomplete"})
    end
  end

  def validate_submission!(_, _, _), do: :ok

  defp artifact?(task, attempt, change, result) do
    with {:ok, id} <- Ecto.UUID.cast(result["artifact_id"]) do
      url = change["url"]
      head = change["head_sha"]
      metadata = result["pilot"]

      Repo.exists?(
        from(a in ArtifactReference,
          where:
            a.id == ^id and a.task_id == ^task.id and
              a.attempt_id == ^attempt.id and a.project_id == ^task.project_id and
              a.created_by_agent_id == ^attempt.agent_id and a.locator == ^url and
              a.kind == "github_pull_request" and a.digest == ^head and a.metadata == ^metadata
        )
      )
    else
      _ -> false
    end
  end

  def prepare(_, _, _, %{"verdict" => "reject"}), do: {:ok, nil}

  def prepare(principal, project_id, id, attrs) do
    with {:ok, snapshot} <-
           Commands.read(principal, project_id, ["reviewer"], fn _ ->
             task =
               Repo.get_by(Task, project_id: project_id, id: id) || Commands.fail!(:not_found)

             if task.pilot_source_id do
               Commands.operator!(principal)
               Commands.expect!(task, attrs)

               if task.state != "awaiting_review" or task.execution_hold,
                 do: Commands.fail!(:invalid_transition)

               {task, latest(id)}
             end
           end) do
      case snapshot do
        nil ->
          {:ok, nil}

        {task, attempt} ->
          case observe(task, attempt) do
            {:ok, data} ->
              {:ok, data}

            {:error, reason, run} ->
              {:error,
               Error.new(:invalid_transition, %{reason: Atom.to_string(reason), run: run})}

            {:error, reason} ->
              {:error, Error.new(:invalid_transition, %{reason: reason})}
          end
      end
    end
  end

  defp latest(id) do
    Repo.one(
      from(a in TaskAttempt, where: a.task_id == ^id, order_by: [desc: a.number], limit: 1)
    )
  end

  defp observe(task, attempt) do
    pilot = IssuePilots.for_task(task)

    with %TaskAttempt{state: "succeeded", effects_resolved: true} <- attempt,
         {:ok, change} <- PilotEvidence.submission(task.id, pilot, attempt.outcome["result"]),
         true <- artifact?(task, attempt, change, attempt.outcome["result"]),
         {:ok, remote} <-
           IssuePilots.fetch_delivery(pilot, change["pr_number"], change["head_sha"]),
         {:ok, evidence} <- PilotEvidence.inspect_run(pilot, change, remote) do
      {:ok,
       %{
         "revision" => Map.put(evidence, "attempt_id", attempt.id),
         "checked_at" => DateTime.to_iso8601(DateTime.utc_now()),
         "version" => task.version
       }}
    else
      {:error, _, _} = error -> error
      {:error, reason} when is_atom(reason) -> {:error, Atom.to_string(reason)}
      _ -> {:error, "pilot_evidence_unavailable"}
    end
  end

  def decision!(_ctx, %Task{pilot_source_id: nil}, _, _, _), do: nil
  def decision!(_ctx, _task, _, "reject", _), do: nil

  def decision!(ctx, task, attempt, "approve", evidence) do
    Commands.operator!(ctx.principal)
    IssuePilots.require_active!(ctx, task)
    revision = evidence && evidence["revision"]
    source = Repo.get!(IssuePilotSource, task.pilot_source_id)

    unless revision && evidence["version"] == task.version && revision["attempt_id"] == attempt.id &&
             revision["source_id"] == source.id && is_nil(source.hold_reason) &&
             ctx.project.state == "active" do
      Commands.fail!(:invalid_transition, %{reason: "pilot_evidence_stale"})
    end

    evidence
  end

  @doc "Read-only projection for the operator task page. No remote I/O."
  def summary(%Task{pilot_source_id: nil}), do: nil

  def summary(task) do
    source = Repo.get!(IssuePilotSource, task.pilot_source_id)
    pilot = source.pilot
    attempt = latest(task.id)

    delivery =
      with %TaskAttempt{state: "succeeded", effects_resolved: true} <- attempt,
           {:ok, change} <- PilotEvidence.submission(task.id, pilot, attempt.outcome["result"]) do
        change
      else
        _ -> nil
      end

    %{
      "issue" => pilot,
      "issue_version" => source.issue_updated_at,
      "hold" => source.hold_reason,
      "delivery" => delivery,
      "attempt" => attempt && attempt.id
    }
  end
end
