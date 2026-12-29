defmodule SamgitaWeb.PilotCardTest do
  use ExUnit.Case, async: true
  alias SamgitaWeb.TasksLive.Show

  @sample Path.expand("../../../../../docs/redesign/issue-pilot-sample.json", __DIR__)

  defp render(check) do
    sample = Jason.decode!(File.read!(@sample))
    task = sample["task"]["data"]
    issue = task["pilot"]
    {:ok, delivery} = Samgita.PilotEvidence.submission(task["id"], issue, sample["result"])

    Show.pilot_card(%{
      __changed__: nil,
      task: task,
      pilot_check: check,
      summary: %{
        "issue" => issue,
        "issue_version" => "2026-12-28T10:00:00Z",
        "delivery" => delivery,
        "attempt" => "sample-attempt"
      }
    })
    |> Phoenix.HTML.Safe.to_iodata()
    |> IO.iodata_to_binary()
  end

  test "renders the shared Issue, PR and recorded baseline and candidate results" do
    html = render(nil)
    assert html =~ "pilot-example/pagination/issues/3"
    assert html =~ "pilot-example/pagination/pull/7"
    assert html =~ "baseline · exit 1"
    assert html =~ "regression · exit 0"
    assert html =~ "suite · exit 0"
    assert html =~ "sample-attempt"
  end

  test "shows a failed run and ignores observations of other task versions" do
    task = Jason.decode!(File.read!(@sample))["task"]["data"]

    status = %{
      id: task["id"],
      version: task["version"],
      time: "2026-12-28T10:00:00Z",
      error: "ci_unsuccessful",
      run: %{"run_id" => 123, "run_attempt" => 2}
    }

    html = render(Phoenix.LiveView.AsyncResult.ok(status))
    assert html =~ "ci_unsuccessful"
    assert html =~ "/actions/runs/123/attempts/2"
    refute html =~ "Passed · Run"
    refute render(Phoenix.LiveView.AsyncResult.ok(%{status | version: 0})) =~ "ci_unsuccessful"
  end
end
