defmodule Samgita.PilotEvidence do
  @moduledoc """
  Pure, bounded delivery facts. Only a fresh observation of the matching GitHub
  push workflow can qualify a submitted revision. Agent text is never a CI input.
  """

  def submission(task_id, pilot, result) do
    with %{"pilot" => change, "reference" => url, "summary" => summary} <- result,
         %{
           "pr_number" => number,
           "head_sha" => head,
           "branch" => branch,
           "base_sha" => base,
           "tests" => tests
         } <- change,
         true <- is_integer(number) and number > 0,
         true <- url == "https://github.com/#{pilot["repository"]}/pull/#{number}",
         true <- branch == "agent/#{task_id}" and base == pilot["base_sha"],
         true <- is_binary(head) and Regex.match?(~r/\A[0-9a-f]{40}\z/, head) and head != base,
         %{"exit_code" => 0, "command" => command, "summary" => output} <- tests,
         true <- Enum.all?([summary, command, output], &bounded?/1),
         true <-
           is_binary(tests["tree_sha"]) and Regex.match?(~r/\A[0-9a-f]{40}\z/, tests["tree_sha"]),
         true <-
           test?(tests["baseline"], 1) and test?(tests["regression"], 0) and
             test?(tests["suite"], 0) do
      {:ok,
       %{
         "pr_number" => number,
         "head_sha" => head,
         "branch" => branch,
         "base_sha" => base,
         "url" => url,
         "tests" =>
           Map.take(tests, ~w(command exit_code summary tree_sha baseline regression suite))
       }}
    else
      _ -> {:error, :invalid_submission}
    end
  end

  defp test?(%{"exit_code" => code, "log_sha256" => hash}, code) when is_binary(hash),
    do: Regex.match?(~r/\A[0-9a-f]{64}\z/, hash)

  defp test?(_, _), do: false

  defp bounded?(text),
    do:
      is_binary(text) and byte_size(text) in 1..2000 and
        String.valid?(text) and String.trim(text) != ""

  def verify(pilot, change, remote) do
    case inspect_run(pilot, change, remote) do
      {:error, reason, _run} -> {:error, reason}
      outcome -> outcome
    end
  end

  def inspect_run(pilot, change, %{pull_request: pr, workflow_runs: runs}) when is_list(runs) do
    with :ok <- current_pr(pilot, change, pr),
         {:ok, run} <- current_run(pilot, change, runs) do
      revision = %{
        "source_id" => pilot["source_id"],
        "repository_id" => pilot["repository_id"],
        "pr_number" => change["pr_number"],
        "head_sha" => change["head_sha"],
        "base_sha" => change["base_sha"],
        "workflow_id" => pilot["workflow_id"],
        "run_id" => run["id"],
        "run_attempt" => run["run_attempt"],
        "run_number" => run["run_number"]
      }

      case passed(run) do
        :ok -> {:ok, revision}
        {:error, reason} -> {:error, reason, revision}
      end
    end
  end

  def inspect_run(_, _, _), do: {:error, :invalid_observation}

  defp current_pr(
         pilot,
         change,
         %{
           "state" => "open",
           "number" => number,
           "head" => %{"repo" => %{"id" => repo}, "sha" => head, "ref" => branch},
           "base" => %{"repo" => %{"id" => repo}, "sha" => base, "ref" => base_ref}
         } = pr
       ) do
    cond do
      pr["merged"] == true or pr["draft"] == true ->
        {:error, :pr_not_ready}

      !same_id?(repo, pilot["repository_id"]) or number != change["pr_number"] ->
        {:error, :different_pr}

      head != change["head_sha"] or branch != change["branch"] ->
        {:error, :head_changed}

      base != change["base_sha"] or base_ref != pilot["base_ref"] ->
        {:error, :base_changed}

      true ->
        :ok
    end
  end

  defp current_pr(_, _, _), do: {:error, :pr_not_ready}

  defp current_run(pilot, change, runs) do
    relevant =
      Enum.filter(runs, fn
        %{"workflow_id" => id, "head_sha" => sha, "event" => "push", "head_branch" => branch} ->
          same_id?(id, pilot["workflow_id"]) and sha == change["head_sha"] and
            branch == change["branch"]

        _ ->
          false
      end)

    cond do
      relevant == [] ->
        {:error, :ci_missing}

      not Enum.all?(relevant, &valid_run?(&1, pilot["repository_id"])) ->
        {:error, :ci_incomplete}

      true ->
        last = Enum.max_by(relevant, &order/1)
        # A contradictory duplicate must not allow list ordering to decide the result.
        if Enum.any?(relevant, &(order(&1) == order(last) and &1 != last)),
          do: {:error, :ci_inconsistent},
          else: {:ok, last}
    end
  end

  defp valid_run?(
         %{"repository" => %{"id" => repo}, "head_repository" => %{"id" => repo}} = run,
         expected
       ) do
    same_id?(repo, expected) and
      Enum.all?(~w(id run_number run_attempt), fn key ->
        is_integer(run[key]) and run[key] > 0
      end)
  end

  defp valid_run?(_, _), do: false
  defp same_id?(id, expected), do: is_integer(id) and id > 0 and Integer.to_string(id) == expected
  defp order(run), do: {run["run_number"], run["run_attempt"]}
  defp passed(%{"status" => "completed", "conclusion" => "success"}), do: :ok
  defp passed(%{"status" => "completed"}), do: {:error, :ci_unsuccessful}
  defp passed(_), do: {:error, :ci_pending}
end
