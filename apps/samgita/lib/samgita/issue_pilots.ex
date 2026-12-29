defmodule Samgita.IssuePilots do
  @moduledoc """
  Opt-in, one issue / one executable Task intake. A verified webhook can freeze a
  source but never authorize execution. The first receipt remains authoritative
  through re-delivery, re-labelling and manager changes. Read-only checks fetch
  the current issue outside Project locks, then recheck local authority.
  """
  import Ecto.Query
  alias Samgita.{Commands, Error, Events, GitHub, Params, Repo}

  alias Samgita.Domain.{
    Agent,
    EventSubscription,
    GitHubConnection,
    GitHubDelivery,
    GitHubProjectMapping,
    GitHubRepository,
    IssuePilotSource,
    Project,
    ProjectAgent,
    ProjectRepository,
    Task
  }

  alias Samgita.GitHub.Payload

  # Called under the GitHub integration lock and Project lock. Only the first
  # eligible event gets a pilot payload, so replays of other facts cannot plan.
  def observe!(mapping, %{host: "github.com"} = connection, "github.issues", data) do
    policy = policy(mapping.id)

    if policy do
      repository = Repo.get!(GitHubRepository, mapping.github_repository_id)
      receipt = Repo.get!(GitHubDelivery, data["untrusted_input_ref"])
      facts = data["facts"]

      identity = %{
        project_id: mapping.project_id,
        host: connection.host,
        repository_id: repository.external_id,
        issue_id: facts["external_id"]
      }

      case Repo.get_by(IssuePilotSource, identity) do
        nil ->
          enroll(mapping, repository, receipt, data, policy, identity)

        source ->
          observe_change(source, receipt, data)
      end
    else
      data
    end
  end

  def observe!(_, _, _, data), do: data

  defp enroll(mapping, repository, receipt, %{"action" => "labeled"} = data, policy, identity) do
    facts = data["facts"]
    input = receipt.payload["untrusted_input"]

    with true <- facts["label_id"] == policy["label_id"],
         true <- facts["sender_id"] in policy["sender_ids"],
         true <- valid_issue?(facts, input, policy["label_id"]),
         %Project{state: "active"} <- Repo.get(Project, mapping.project_id),
         manager when not is_nil(manager) <- manager_id(mapping.project_id),
         {:ok, timestamp, _} <- DateTime.from_iso8601(facts["updated_at"]) do
      id = Ecto.UUID.generate()

      pilot = %{
        "source_id" => id,
        "mapping_id" => mapping.id,
        "repository_id" => repository.external_id,
        "repository" => repository.full_name,
        "issue_id" => identity.issue_id,
        "issue_number" => String.to_integer(facts["number"]),
        "base_ref" => policy["base_ref"],
        "base_sha" => policy["base_sha"],
        "workflow_id" => policy["workflow_id"]
      }

      values =
        Map.merge(identity, %{
          id: id,
          mapping_id: mapping.id,
          receipt_id: receipt.id,
          sender_id: facts["sender_id"],
          label_id: facts["label_id"],
          issue_updated_at: Ecto.Type.cast!(:utc_datetime_usec, timestamp),
          content_digest: digest(input),
          pilot: pilot
        })

      Repo.insert!(struct!(IssuePilotSource, values))
      Map.put(data, "pilot", pilot)
    else
      _ -> Map.put(data, "pilot_reason", "issue_not_eligible")
    end
  end

  defp enroll(_, _, _, data, _, _), do: data

  defp observe_change(source, receipt, data) do
    facts = data["facts"]
    input = receipt.payload["untrusted_input"]

    # Older out-of-order notifications must not undo a newer enrollment.
    if is_nil(source.hold_reason) && current_or_newer?(source, facts) &&
         !matching_issue?(source, facts, input) do
      hold!(source)
    end

    data
    |> Map.put("pilot_source_id", source.id)
    |> Map.put("pilot_reason", "already_enrolled")
  end

  defp hold!(source) do
    source
    |> Ecto.Changeset.change(hold_reason: "issue_changed")
    |> Commands.update!()
  end

  defp digest(input), do: Commands.digest({input["title"], input["body"]})

  defp valid_issue?(facts, input, label_id) do
    facts["state"] == "open" && is_binary(facts["updated_at"]) &&
      is_list(facts["label_ids"]) && label_id in facts["label_ids"] &&
      is_binary(input["title"]) && String.trim(input["title"]) != "" &&
      is_binary(input["body"]) && String.trim(input["body"]) != "" &&
      input["truncated"] == %{"title" => false, "body" => false}
  end

  defp matching_issue?(source, facts, input) do
    facts["external_id"] == source.issue_id &&
      facts["number"] == Integer.to_string(source.pilot["issue_number"]) &&
      valid_issue?(facts, input, source.label_id) && digest(input) == source.content_digest
  end

  defp current_or_newer?(source, %{"updated_at" => timestamp}) when is_binary(timestamp) do
    case DateTime.from_iso8601(timestamp) do
      {:ok, dt, _} -> DateTime.compare(dt, source.issue_updated_at) != :lt
      _ -> false
    end
  end

  defp current_or_newer?(_, _), do: false

  defp policy(id) do
    with configs when is_map(configs) <- Application.get_env(:samgita, :issue_pilots, %{}),
         %{
           "enabled" => true,
           "sender_ids" => [_ | _] = senders,
           "base_ref" => ref,
           "base_sha" => sha,
           "label_id" => label,
           "workflow_id" => workflow
         } = config <- configs[id],
         true <- Enum.all?([label, workflow | senders], &numeric?/1),
         true <- is_binary(ref) && byte_size(ref) in 1..255,
         true <- Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9._\/-]*\z/, ref),
         false <-
           String.contains?(ref, ["..", "//", "/."]) ||
             String.ends_with?(ref, [".", "/", ".lock"]),
         true <- is_binary(sha) && Regex.match?(~r/\A[0-9a-f]{40}\z/, sha) do
      config
    else
      _ -> nil
    end
  end

  defp numeric?(id), do: is_binary(id) && Regex.match?(~r/\A[1-9][0-9]{0,18}\z/, id)

  defp manager_id(project_id) do
    result =
      Repo.one(
        from(s in EventSubscription,
          join: a in Agent,
          on: a.id == s.agent_id,
          join: m in ProjectAgent,
          on: m.project_id == s.project_id and m.agent_id == s.agent_id,
          where: s.project_id == ^project_id and s.enabled and s.purpose == "responsible",
          select: {s, a, m}
        )
      )

    with {s, a, m} <- result,
         true <- Events.routable?(s, a, m),
         true <- s.types == [] || "github.issues" in s.types do
      a.id
    else
      _ -> nil
    end
  end

  # Local checks are repeated inside the same transaction as create/assign/claim.
  # No GitHub request runs under Project, Agent, or Task locks.
  defp current(source) do
    with nil <- source.hold_reason,
         %{} = policy <- policy(source.mapping_id),
         true <- source.sender_id in policy["sender_ids"] && source.label_id == policy["label_id"],
         true <-
           Map.take(policy, ~w(base_ref base_sha workflow_id)) ==
             Map.take(source.pilot, ~w(base_ref base_sha workflow_id)),
         %{state: "active"} <- Repo.get(Project, source.project_id),
         %{enabled: true} = mapping <-
           Repo.get_by(GitHubProjectMapping, id: source.mapping_id, project_id: source.project_id),
         %{state: "verified"} = repo <- Repo.get(GitHubRepository, mapping.github_repository_id),
         true <-
           repo.external_id == source.repository_id &&
             repo.full_name == source.pilot["repository"],
         %ProjectRepository{} <-
           Repo.get_by(ProjectRepository,
             id: mapping.project_repository_id,
             project_id: source.project_id,
             repository_id: repo.repository_id
           ),
         %{host: "github.com"} = connection <- Repo.get(GitHubConnection, repo.connection_id),
         true <- connection.version == repo.connection_version,
         :ok <- GitHub.usable(connection) do
      {:ok, connection, repo}
    else
      _ -> {:error, :pilot_unavailable}
    end
  end

  defp source!(ctx, id) do
    if !Params.uuid?(id), do: Commands.fail!(:invalid, %{field: "pilot_source_id"})

    source =
      Repo.get_by(IssuePilotSource, id: id, project_id: ctx.project.id) ||
        Commands.fail!(:not_found)

    case current(source) do
      {:ok, connection, repo} ->
        {source, connection, repo}

      _ ->
        Commands.fail!(:invalid_transition, %{reason: source.hold_reason || "pilot_unavailable"})
    end
  end

  defp require_manager!(ctx) do
    Commands.connection!(ctx)
    if manager_id(ctx.project.id) != ctx.principal.agent_id, do: Commands.fail!(:forbidden)
  end

  defp slot!(project_id) do
    if Repo.exists?(
         from(t in Task,
           where:
             t.project_id == ^project_id and not is_nil(t.pilot_source_id) and
               (t.state not in ["accepted", "cancelled"] or t.execution_hold)
         )
       ),
       do: Commands.fail!(:capacity_exceeded, %{reason: "pilot_busy"})
  end

  defp bound(source),
    do: Repo.get_by(Task, project_id: source.project_id, pilot_source_id: source.id)

  defp check_context!(ctx, id) do
    Commands.require_hub!(ctx)
    {source, connection, repo} = source!(ctx, id)
    task = bound(source)

    unless task && task.assignee_agent_id == ctx.principal.agent_id &&
             task.assignee_agent_id != nil do
      require_manager!(ctx)
    end

    unless task, do: slot!(source.project_id)
    {source, connection, repo, task}
  end

  @doc "A fresh, scoped read before planning, execution and publication."
  def recheck(principal, project_id, id) do
    read = fn f -> Commands.read(principal, project_id, ~w(manager worker), f) end

    with {:ok, {source, connection, repo, _}} <- read.(fn ctx -> check_context!(ctx, id) end),
         :ok <- verify_issue(source, connection, repo) do
      read.(fn ctx ->
        {current, _, _, task} = check_context!(ctx, id)
        if task, do: Map.put(current.pilot, "task_id", task.id), else: current.pilot
      end)
    end
  end

  defp verify_issue(source, connection, repo) do
    request = %{kind: :issue, resource_id: source.pilot["issue_number"]}

    with {:ok, %{items: [item]}} <- GitHub.pilot_fetch(connection, repo, request),
         false <- Map.has_key?(item, "pull_request"),
         {:ok, issue} <- Payload.object("issue", item),
         true <- current_or_newer?(source, issue.facts),
         true <- matching_issue?(source, issue.facts, issue.untrusted_input) do
      :ok
    else
      {:error, %GitHub.Failure{}} = error -> error
      _ -> {:error, Error.new(:invalid_transition, %{reason: "issue_not_current"})}
    end
  end

  def bind!(ctx, attrs) do
    if Map.has_key?(attrs, "pilot"), do: Commands.fail!(:invalid, %{field: "pilot"})

    if Map.has_key?(attrs, "pilot_source_id") do
      Commands.require_hub!(ctx)
      require_manager!(ctx)
      if attrs["parent_task_id"], do: Commands.fail!(:invalid, %{field: "parent_task_id"})
      {source, _, _} = source!(ctx, attrs["pilot_source_id"])
      existing = bound(source)
      unless existing, do: slot!(source.project_id)
      {source.id, existing}
    else
      {nil, nil}
    end
  end

  def require_active!(_, %{pilot_source_id: nil}), do: :ok

  def require_active!(ctx, task) do
    Commands.require_hub!(ctx)
    source!(ctx, task.pilot_source_id)
    :ok
  end

  def require_assignee!(_, %{pilot_source_id: nil}, _), do: :ok

  def require_assignee!(ctx, task, assignee) do
    require_active!(ctx, task)
    if ctx.principal.kind == :agent, do: require_manager!(ctx)

    if assignee == manager_id(task.project_id),
      do: Commands.fail!(:invalid_transition, %{reason: "distinct_worker_required"})
  end

  def for_task(%{pilot_source_id: id}) when is_binary(id),
    do: Repo.get!(IssuePilotSource, id).pilot

  def for_task(%{"pilot" => pilot}), do: pilot
  def for_task(_), do: nil

  @doc """
  Fresh GitHub data for the operator's decision. Only the immutable mapping and
  workflow select remote routes. Raw provider objects are for validation only.
  """
  def fetch_delivery(%{"source_id" => id} = pilot, number, head_sha) do
    with true <- Params.uuid?(id),
         true <- is_binary(head_sha) && Regex.match?(~r/\A[0-9a-f]{40}\z/, head_sha),
         %IssuePilotSource{pilot: ^pilot} = source <- Repo.get(IssuePilotSource, id),
         {:ok, connection, repo} <- current(source),
         :ok <- verify_issue(source, connection, repo),
         {:ok, runs} <- runs(connection, repo, pilot["workflow_id"], head_sha),
         {:ok, %{items: [%{"head" => %{"sha" => ^head_sha}} = pr]}} <-
           GitHub.pilot_fetch(connection, repo, %{kind: :pull_request, resource_id: number}) do
      {:ok, %{pull_request: pr, workflow_runs: runs}}
    else
      {:error, %GitHub.Failure{code: code}} -> {:error, code}
      {:error, %Error{}} -> {:error, :issue_not_current}
      _ -> {:error, :pilot_evidence_unavailable}
    end
  end

  def fetch_delivery(_, _, _), do: {:error, :pilot_evidence_unavailable}

  # The filtered GitHub API is capped at 1,000 results. Refuse partial,
  # shifting or overlapping pages rather than treating a stale run as latest.
  defp runs(connection, repo, workflow, sha) do
    request = %{kind: :pilot_runs, workflow_id: workflow, head_sha: sha, page: 1}
    runs_page(connection, repo, request, nil, [])
  end

  defp runs_page(connection, repo, request, expected, acc) do
    with {:ok, %{items: list, next_page: next, total_count: count}} <-
           GitHub.pilot_fetch(connection, repo, request),
         true <- count in 0..1000 and (is_nil(expected) or count == expected),
         true <-
           Enum.all?(list, fn item ->
             is_map(item) && item["head_sha"] == request.head_sha &&
               item["workflow_id"] in [
                 request.workflow_id,
                 String.to_integer(request.workflow_id)
               ]
           end) do
      all = acc ++ list

      cond do
        is_integer(next) && next == request.page + 1 && next <= 20 ->
          runs_page(connection, repo, %{request | page: next}, count, all)

        is_nil(next) && length(all) == count &&
            length(Enum.uniq_by(all, & &1["id"])) == count ->
          {:ok, all}

        true ->
          {:error, :incomplete_ci}
      end
    else
      {:error, _} = error -> error
      _ -> {:error, :incomplete_ci}
    end
  end
end
