defmodule Samgita.PilotEvidenceTest do
  use ExUnit.Case, async: true
  alias Samgita.PilotEvidence

  @head String.duplicate("a", 40)
  @base String.duplicate("b", 40)
  @repo %{"id" => 123}
  @pilot %{
    "source_id" => "fixture",
    "repository" => "example/pagination",
    "repository_id" => "123",
    "workflow_id" => "45",
    "base_ref" => "main",
    "base_sha" => @base
  }
  @report %{
    "summary" => "Fixed pagination",
    "reference" => "https://github.com/example/pagination/pull/42",
    "pilot" => %{
      "pr_number" => 42,
      "head_sha" => @head,
      "branch" => "agent/task",
      "base_sha" => @base,
      "tests" => %{
        "command" => "suite",
        "exit_code" => 0,
        "summary" => "5 passed",
        "tree_sha" => String.duplicate("c", 40),
        "baseline" => %{"exit_code" => 1, "log_sha256" => String.duplicate("1", 64)},
        "regression" => %{"exit_code" => 0, "log_sha256" => String.duplicate("2", 64)},
        "suite" => %{"exit_code" => 0, "log_sha256" => String.duplicate("3", 64)}
      }
    }
  }
  @pr %{
    "number" => 42,
    "state" => "open",
    "head" => %{"repo" => @repo, "ref" => "agent/task", "sha" => @head},
    "base" => %{"repo" => @repo, "ref" => "main", "sha" => @base}
  }
  @run %{
    "id" => 99,
    "workflow_id" => 45,
    "head_sha" => @head,
    "head_branch" => "agent/task",
    "repository" => @repo,
    "head_repository" => @repo,
    "event" => "push",
    "status" => "completed",
    "conclusion" => "success",
    "run_number" => 10,
    "run_attempt" => 1
  }

  defp verify(runs, pr \\ @pr) do
    {:ok, change} = PilotEvidence.submission("task", @pilot, @report)
    PilotEvidence.verify(@pilot, change, %{pull_request: pr, workflow_runs: runs})
  end

  test "E1 binds the current PR to the configured workflow and exact revision" do
    assert {:ok, %{"head_sha" => @head, "run_id" => 99, "run_attempt" => 1}} = verify([@run])
  end

  test "E5 a turn summary, failed tests and missing PR evidence do not describe a submission" do
    for result <- [
          %{"summary" => "PR opened"},
          Map.delete(@report, "reference"),
          put_in(@report, ["pilot", "tests", "baseline", "exit_code"], 0),
          put_in(@report, ["pilot", "tests", "suite"], nil),
          put_in(@report, ["pilot", "tests", "regression", "log_sha256"], ""),
          put_in(@report, ["pilot", "tests", "exit_code"], 1),
          put_in(@report, ["pilot", "head_sha"], @base)
        ] do
      assert {:error, :invalid_submission} = PilotEvidence.submission("task", @pilot, result)
    end
  end

  test "E6 head movement, closed PR, another workflow and a different repository cannot supply evidence" do
    assert {:error, :head_changed} = verify([@run], put_in(@pr, ["head", "sha"], @base))
    assert {:error, :pr_not_ready} = verify([@run], %{@pr | "state" => "closed"})
    assert {:error, :ci_missing} = verify([%{@run | "workflow_id" => 46}])
    assert {:error, :ci_incomplete} = verify([put_in(@run, ["head_repository", "id"], 999)])
    assert {:error, :ci_missing} = verify([%{@run | "head_sha" => @base}])
    assert {:error, :ci_missing} = verify([])
  end

  test "E6 an unsuccessful observation carries a linkable run without granting a pass" do
    {:ok, change} = PilotEvidence.submission("task", @pilot, @report)
    rerun = %{@run | "run_attempt" => 2, "conclusion" => "failure"}

    assert {:error, :ci_unsuccessful, %{"run_id" => 99, "run_attempt" => 2}} =
             PilotEvidence.inspect_run(@pilot, change, %{
               pull_request: @pr,
               workflow_runs: [@run, rerun]
             })
  end

  test "E6 stale green does not mask reruns, regardless of arrival order" do
    for conclusion <- ~w(failure skipped cancelled timed_out) do
      rerun = %{@run | "run_attempt" => 2, "conclusion" => conclusion}
      assert {:error, :ci_unsuccessful} = verify([rerun, @run])
      assert {:error, :ci_unsuccessful} = verify([@run, rerun])
    end

    assert {:error, :ci_pending} =
             verify([@run, %{@run | "run_number" => 11, "id" => 100, "status" => "queued"}])

    assert {:ok, %{"run_attempt" => 2}} = verify([%{@run | "run_attempt" => 2}, @run])
  end
end
