defmodule Samgita.IssuePilotsFunctionalTest do
  use Samgita.DataCase, async: false
  import Samgita.DomainFixtures
  alias Samgita.{CoordinationFixtures, GitHub, GitHubFixtures, IssuePilots, Tasks}
  alias Samgita.Domain.{DomainEvent, GitHubDelivery, GitHubProjectMapping, IssuePilotSource, Task}
  alias Samgita.GitHub.Payload

  @sha String.duplicate("a", 40)
  @head String.duplicate("b", 40)

  defmodule Reader do
    @moduledoc false

    def fetch(_connection, _repository, %{kind: :issue, resource_id: 3}, []) do
      {:ok, %{items: [Process.get(:pilot_issue)], next_page: nil}}
    end

    def fetch(_connection, _repository, %{kind: :pull_request, resource_id: 7}, []) do
      {:ok,
       %{
         items: [%{"number" => 7, "head" => %{"sha" => String.duplicate("b", 40)}}],
         next_page: nil
       }}
    end

    def fetch(
          _connection,
          _repository,
          %{kind: :pilot_runs, head_sha: sha, workflow_id: "45", page: page},
          []
        ) do
      send(self(), {:runs, sha, page})
      run = %{"id" => page, "head_sha" => sha, "workflow_id" => 45}

      {:ok,
       %{items: [run], next_page: if(page == 1, do: 2), total_count: Process.get(:pilot_count, 2)}}
    end
  end

  setup do
    {project, manager, _} = CoordinationFixtures.routing_fixture()
    {principal, _, _} = connection_fixture(manager)

    connection =
      GitHubFixtures.connection_fixture()
      |> Ecto.Changeset.change(host: "github.com")
      |> Repo.update!()

    {_, _, mapping} = GitHubFixtures.mapping_fixture(project, connection)

    policy = %{
      "enabled" => true,
      "label_id" => "15",
      "sender_ids" => ["75"],
      "base_ref" => "main",
      "base_sha" => @sha,
      "workflow_id" => "45"
    }

    config(:issue_pilots, %{mapping["id"] => policy})
    config(:github_client, Reader)
    issue = GitHubFixtures.issue_fixture(%{"labels" => [%{"id" => 15}]})
    Process.put(:pilot_issue, issue)

    %{
      project: project["id"],
      manager: principal,
      mapping: Repo.get!(GitHubProjectMapping, mapping["id"]),
      connection: connection,
      issue: issue
    }
  end

  defp config(key, value) do
    previous = Application.fetch_env(:samgita, key)
    Application.put_env(:samgita, key, value)

    on_exit(fn ->
      case previous do
        {:ok, prior} -> Application.put_env(:samgita, key, prior)
        :error -> Application.delete_env(:samgita, key)
      end
    end)
  end

  # Exercise the domain path after verified ingress, without a live webhook,
  # signing credentials, external transport, or an actual GitHub account.
  defp observe(ctx, attrs \\ %{}) do
    body =
      GitHubFixtures.body_fixture(
        Map.merge(
          %{
            "issue" => ctx.issue,
            "action" => "labeled",
            "sender" => %{"id" => 75},
            "label" => %{"id" => 15}
          },
          attrs
        )
      )

    {:ok, event} =
      GitHub.transaction(fn ->
        {:ok, payload} = Payload.normalize("issues", body)

        receipt =
          Repo.insert!(%GitHubDelivery{
            connection_id: ctx.connection.id,
            delivery_id: Ecto.UUID.generate(),
            event_name: "issues",
            action: payload.action,
            installation_id: "20",
            repository_external_id: "30",
            state: "accepted",
            received_at: DateTime.utc_now(),
            body_digest: Samgita.Commands.digest(body),
            payload: %{"facts" => payload.facts, "untrusted_input" => payload.untrusted_input}
          })

        [event] =
          GitHub.emit!(
            [ctx.mapping],
            ctx.connection,
            receipt.id,
            receipt.delivery_id,
            "github.issues",
            "github_delivery",
            receipt.id,
            %{
              "action" => payload.action,
              "facts" => payload.facts,
              "untrusted_input_ref" => receipt.id
            }
          )

        receipt |> Ecto.Changeset.change(event_ids: [event.id]) |> Repo.update!()
        event
      end)

    event
  end

  test "a fresh issue has one immutable binding across attempts to label and create it", ctx do
    event = observe(ctx)

    assert %{
             "source_id" => id,
             "repository_id" => "30",
             "issue_number" => 3,
             "base_sha" => @sha,
             "workflow_id" => "45"
           } = pilot = event.data["pilot"]

    assert event.data["facts"]["sender_id"] == "75"
    assert event.data["facts"]["label_id"] == "15"
    assert event.data["facts"]["label_ids"] == ["15"]
    refute inspect(event.data) =~ ctx.issue["body"]

    second = observe(ctx)
    refute second.data["pilot"]
    assert second.data["pilot_source_id"] == id

    assert Repo.aggregate(
             from(i in IssuePilotSource, where: i.project_id == ^ctx.project),
             :count
           ) == 1

    assert {:ok, ^pilot} = IssuePilots.recheck(ctx.manager, ctx.project, id)

    attrs = command(%{"pilot_source_id" => id, "title" => "Fix pagination"})

    assert {:ok, %{"id" => task_id, "pilot" => ^pilot} = task} =
             Tasks.create(ctx.manager, ctx.project, attrs)

    assert {:ok, ^task} = Tasks.create(ctx.manager, ctx.project, attrs)

    assert {:ok, ^task} =
             Tasks.create(ctx.manager, ctx.project, %{
               attrs
               | "command_id" => Ecto.UUID.generate()
             })

    assert Repo.aggregate(from(t in Task, where: t.pilot_source_id == ^id), :count) == 1

    assert Repo.aggregate(
             from(e in DomainEvent,
               where: e.type == "task.created" and e.resource_id == ^task_id
             ),
             :count
           ) == 1

    assert {:ok, %{"task_id" => ^task_id}} = IssuePilots.recheck(ctx.manager, ctx.project, id)
    assert {:ok, %{"pilot" => ^pilot}} = Tasks.get(ctx.manager, ctx.project, task_id)
    worker = agent_fixture(%{"name" => "worker"})
    member_fixture(%{"id" => ctx.project}, worker, ["worker"])
    assigned = assign_fixture(%{"id" => ctx.project}, task, worker)
    assignment = Repo.get_by!(DomainEvent, type: "task.assigned", resource_id: task_id)
    assert assignment.data["task_version"] == assigned["version"]
    assert assignment.data["pilot_source_id"] == id
  end

  test "manual creation stays separate and enabling the mapping does not backfill old events",
       ctx do
    policies = Application.fetch_env!(:samgita, :issue_pilots)
    Application.put_env(:samgita, :issue_pilots, %{})
    former = observe(ctx)
    Application.put_env(:samgita, :issue_pilots, policies)
    refute Repo.get!(DomainEvent, former.id).data["pilot"]
    refute observe(ctx, %{"action" => "edited"}).data["pilot"]
    refute observe(ctx, %{"action" => "opened"}).data["pilot"]

    assert Repo.aggregate(
             from(i in IssuePilotSource, where: i.project_id == ^ctx.project),
             :count
           ) == 0

    assert {:ok, task} = Tasks.create(ctx.manager, ctx.project, command(%{"title" => "Manual"}))
    refute task["pilot"]
  end

  test "a changed issue suspends new work before and after a delayed webhook", ctx do
    id = observe(ctx).data["pilot"]["source_id"]
    changed = Map.put(ctx.issue, "body", "Different acceptance criteria")
    Process.put(:pilot_issue, changed)

    assert {:error, %{details: %{reason: "issue_not_current"}}} =
             IssuePilots.recheck(ctx.manager, ctx.project, id)

    observe(ctx, %{"action" => "edited", "issue" => changed})
    assert Repo.get!(IssuePilotSource, id).hold_reason == "issue_changed"

    assert {:error, %{details: %{reason: "issue_changed"}}} =
             Tasks.create(
               ctx.manager,
               ctx.project,
               command(%{"title" => "Stale", "pilot_source_id" => id})
             )

    assert Repo.aggregate(from(t in Task, where: t.project_id == ^ctx.project), :count) == 0
  end

  test "a second issue waits while the project has unfinished work", ctx do
    first = observe(ctx).data["pilot"]["source_id"]

    second =
      observe(ctx, %{"issue" => Map.merge(ctx.issue, %{"id" => 301, "number" => 4})}).data[
        "pilot"
      ]["source_id"]

    {:ok, task} =
      Tasks.create(
        ctx.manager,
        ctx.project,
        command(%{"title" => "First", "pilot_source_id" => first})
      )

    attrs = command(%{"title" => "Second", "pilot_source_id" => second})
    assert {:error, %{code: :capacity_exceeded}} = Tasks.create(ctx.manager, ctx.project, attrs)

    assert {:ok, _} =
             Tasks.transition(
               ctx.manager,
               ctx.project,
               task["id"],
               command(%{"expected_version" => task["version"], "state" => "cancelled"})
             )

    assert {:ok, %{"pilot" => %{"source_id" => ^second}}} =
             Tasks.create(ctx.manager, ctx.project, attrs)
  end

  test "reads only the configured workflow at the exact head and rejects incomplete pages", ctx do
    pilot = observe(ctx).data["pilot"]

    assert {:ok, %{pull_request: %{"number" => 7}, workflow_runs: [%{"id" => 1}, %{"id" => 2}]}} =
             IssuePilots.fetch_delivery(pilot, 7, @head)

    assert_received {:runs, @head, 1}
    assert_received {:runs, @head, 2}
    Process.put(:pilot_count, 3)
    assert {:error, _} = IssuePilots.fetch_delivery(pilot, 7, @head)
  end
end
