defmodule Samgita.CLIProviders do
  @moduledoc """
  Operator catalog for interactive CLI sessions. Checkout and account bindings
  are immutable, and the development host owns CLI history and command receipts.
  """
  import Ecto.Query
  import Ecto.Changeset
  alias Samgita.{Commands, Events, Params, Principal, Repo}
  alias Samgita.CLIProviders.{Host, Instance, Workspace, Binding, Session, Client}
  alias Samgita.Domain.{Project, ProjectRepository, Repository}

  @operations ~w(prompt cancel decide recover)
  @profiles ~w(antigravity claude-code grok-build)
  @safe_word ~r/\A[a-zA-Z0-9_.\/-]+\z/
  def enabled?, do: Application.get_env(:samgita, :cli_providers_enabled, true)
  def list_hosts, do: Repo.all(from h in Host, order_by: [h.name, h.id])
  def list_instances, do: Repo.all(from i in Instance, order_by: [i.name, i.id])
  def get_session(id), do: get(Session, id)

  def create_host(attrs) do
    cs =
      %Host{}
      |> cast(attrs, [:name, :transport, :socket_path, :ssh_host, :proxy_path])
      |> validate_required([:name, :transport, :socket_path, :proxy_path])
      |> validate_inclusion(:transport, ~w(unix ssh))
      |> validate_length(:name, max: 150)
      |> absolute_path(:socket_path)
      |> unique_constraint(:name)

    cs =
      if get_field(cs, :transport) == "ssh" do
        cs
        |> validate_required([:ssh_host])
        |> validate_format(:ssh_host, ~r/\A[a-zA-Z0-9][a-zA-Z0-9_.-]*\z/)
        |> validate_format(:socket_path, @safe_word)
        |> validate_format(:proxy_path, ~r/\A(?:samgita-cli-proxy|\/[a-zA-Z0-9_.\/-]+)\z/)
      else
        cs
      end

    Repo.insert(cs)
  end

  def create_instance(attrs) do
    %Instance{}
    |> cast(attrs, [
      :id,
      :host_id,
      :name,
      :profile,
      :account_version,
      :enabled,
      :allowed_capabilities
    ])
    |> validate_required([:host_id, :name, :profile, :account_version])
    |> validate_inclusion(:profile, @profiles)
    |> validate_subset(:allowed_capabilities, @operations)
    |> validate_length(:name, max: 150)
    |> validate_length(:account_version, max: 200)
    |> foreign_key_constraint(:host_id)
    |> unique_constraint(:id, name: :cli_instances_pkey)
    |> unique_constraint([:host_id, :name])
    |> Repo.insert()
  end

  def set_enabled(id, enabled) when is_boolean(enabled) do
    with %Instance{} = i <- get(Instance, id) || {:error, :not_found} do
      i |> change(enabled: enabled) |> Repo.update()
    end
  end

  def probe(id) do
    with %Instance{} = i <- get(Instance, id) || {:error, :not_found},
         {:ok, info} <- call(i, "probe", identity(i)),
         true <- info["profile"] == i.profile and info["account_version"] == i.account_version do
      diagnostics =
        info
        |> Map.take(
          ~w(profile account_version capabilities protocol_version binary_version agent_version version agent_name login_status verified_policies limits)
        )
        |> Map.put("last_handshake", DateTime.to_iso8601(DateTime.utc_now()))

      i |> change(diagnostics: diagnostics) |> Repo.update()
    else
      false -> {:error, :instance_mismatch}
      error -> error
    end
  end

  def create_workspace(project_id, attrs) do
    cs =
      %Workspace{project_id: project_id}
      |> cast(attrs, [
        :repository_id,
        :host_id,
        :path,
        :default_instance_id,
        :instance_ids,
        :mcp_servers
      ])
      |> validate_required([:project_id, :repository_id, :host_id, :path, :instance_ids])
      |> validate_length(:instance_ids, min: 1, max: 100)
      |> validate_length(:mcp_servers, max: 32)
      |> absolute_path(:path)
      |> foreign_key_constraint(:host_id)
      |> foreign_key_constraint(:repository_id)
      |> foreign_key_constraint(:default_instance_id)
      |> unique_constraint([:host_id, :project_id, :repository_id, :path])

    ids = Enum.uniq(get_field(cs, :instance_ids) || [])
    default = get_field(cs, :default_instance_id)

    cs =
      if default && default not in ids,
        do: add_error(cs, :default_instance_id, "must be an available instance"),
        else: cs

    Repo.transact(fn ->
      with {:ok, workspace} <- Repo.insert(cs) do
        bound =
          Repo.aggregate(
            from(i in Instance, where: i.id in ^ids and i.host_id == ^workspace.host_id),
            :count
          )

        if bound == length(ids) do
          rows =
            Enum.map(
              ids,
              &%{host_id: workspace.host_id, workspace_id: workspace.id, instance_id: &1}
            )

          Repo.insert_all(Binding, rows)
          {:ok, %{workspace | instance_ids: ids}}
        else
          {:error, add_error(cs, :instance_ids, "must belong to this host")}
        end
      end
    end)
  end

  def set_required_policies(project_id, version, policies, command_id) do
    attrs = %{
      "expected_version" => version,
      "required_policies" => policies,
      "command_id" => command_id
    }

    Commands.run(
      Principal.operator(),
      project_id,
      attrs,
      [operation: "project.cli_policies"],
      fn ctx ->
        Commands.expect!(ctx.project, attrs)

        unless is_list(policies) and length(policies) <= 32 and
                 Enum.all?(
                   policies,
                   &(is_binary(&1) and Regex.match?(~r/\A[a-zA-Z0-9][a-zA-Z0-9_.-]{0,79}\z/, &1))
                 ) do
          Commands.fail!(:invalid, %{field: "required_policies"})
        end

        required = Enum.sort(Enum.uniq(policies))

        updated =
          ctx.project
          |> change(
            config: Map.put(ctx.project.config || %{}, "cli_required_policies", required),
            version: ctx.project.version + 1
          )
          |> Commands.update!()

        Events.append!(
          project_id,
          "project.cli_policies_updated",
          ctx,
          "project",
          project_id,
          %{"required_policies" => required},
          previous: ctx.project,
          current: updated
        )

        %{"required_policies" => required, "version" => updated.version}
      end
    )
  end

  def project_catalog(project_id) do
    project = Repo.get!(Project, project_id)

    rows =
      Repo.all(from w in Workspace, where: w.project_id == ^project_id, order_by: [w.path, w.id])

    pairs =
      Repo.all(
        from b in Binding,
          where: b.workspace_id in ^Enum.map(rows, & &1.id),
          select: {b.workspace_id, b.instance_id}
      )

    by_workspace = Enum.group_by(pairs, &elem(&1, 0), &elem(&1, 1))

    repositories =
      Repo.all(
        from a in ProjectRepository,
          join: r in Repository,
          on: r.id == a.repository_id,
          where: a.project_id == ^project_id,
          order_by: [r.display_name, r.id],
          select: {r.id, r.display_name}
      )

    %{
      project_version: project.version,
      required_policies: Map.get(project.config || %{}, "cli_required_policies", []),
      repositories: Enum.map(repositories, fn {id, name} -> {id, name || id} end),
      workspaces: Enum.map(rows, &%{&1 | instance_ids: Map.get(by_workspace, &1.id, [])}),
      sessions:
        Repo.all(
          from s in Session, where: s.project_id == ^project_id, order_by: [desc: s.inserted_at]
        )
    }
  end

  def open(project_id, workspace_id, instance_id) do
    with true <- enabled?(),
         %Workspace{project_id: ^project_id} = w <- get(Workspace, workspace_id),
         %Instance{enabled: true} = i <- get(Instance, instance_id),
         true <- bound?(w, i),
         {:ok, policies} <- policies(project_id, i),
         {:ok, session} <-
           Repo.insert(%Session{
             project_id: project_id,
             workspace_id: w.id,
             instance_id: i.id,
             account_version: i.account_version
           }) do
      params = binding_params(session, w, i, policies) |> Map.put("mcp_servers", w.mcp_servers)

      case request_snapshot(session, i, "open", params) do
        {:ok, _} ->
          {:ok, get_session(session.id)}

        {:error, reason} ->
          # Preserve the UUID on ambiguous delivery: opening another native
          # session from attach would lose the original process identity.
          update_index(session, %{status: "interrupted"})
          {:error, {:open_failed, session.id, reason}}
      end
    else
      {:error, _} = error -> error
      _ -> {:error, :unavailable}
    end
  end

  def attach(id, cursor) do
    with {:ok, {s, w, i, policies}} <- routed(id) do
      position =
        case cursor do
          %{generation: gen, cursor: n} when is_binary(gen) and is_integer(n) and n >= 0 ->
            %{"generation" => gen, "cursor" => n}

          _ ->
            %{}
        end

      request_snapshot(s, i, "sync", Map.merge(binding_params(s, w, i, policies), position))
    end
  end

  def command(id, command_id, op, attrs) when op in ~w(prompt cancel decide) do
    attrs = Params.strings(attrs)

    with true <- Params.uuid?(command_id),
         {:ok, {s, w, i, policies}} <- routed(id),
         true <- op in i.allowed_capabilities,
         gen when is_binary(gen) <- attrs["generation"],
         true <- gen == s.generation do
      params =
        attrs
        |> Map.take(fields(op))
        |> Map.merge(binding_params(s, w, i, policies))
        |> Map.merge(%{"generation" => gen, "command_id" => command_id})

      request_snapshot(s, i, op, params)
    else
      {:error, _} = error -> error
      _ -> {:error, :unavailable}
    end
  end

  def recover(id, generation) do
    with {:ok, {s, w, i, policies}} <- routed(id),
         true <-
           is_binary(generation) and generation == s.generation and
             "recover" in i.allowed_capabilities do
      request_snapshot(
        s,
        i,
        "recover",
        binding_params(s, w, i, policies) |> Map.put("generation", generation)
      )
    else
      false -> {:error, :unavailable}
      error -> error
    end
  end

  def close(id, generation) do
    with {:ok, {s, w, i, policies}} <- routed(id),
         true <- is_binary(generation) and generation == s.generation do
      request_snapshot(
        s,
        i,
        "close",
        Map.put(binding_params(s, w, i, policies), "generation", generation)
      )
    else
      false -> {:error, :unavailable}
      error -> error
    end
  end

  def reconcile(id, generation, command_id) do
    with {:ok, {s, w, i, policies}} <- routed(id),
         true <- is_binary(generation) and generation == s.generation and Params.uuid?(command_id) do
      params =
        Map.merge(binding_params(s, w, i, policies), %{
          "generation" => generation,
          "command_id" => command_id
        })

      request_snapshot(s, i, "reconcile", params)
    else
      false -> {:error, :unavailable}
      error -> error
    end
  end

  defp fields("prompt"), do: ["text"]
  defp fields("cancel"), do: ["turn_id"]
  defp fields("decide"), do: ~w(request_id option_id decision_id)

  defp routed(id) do
    with true <- enabled?(),
         %Session{} = s <- get_session(id),
         %Instance{enabled: true} = i <- get(Instance, s.instance_id),
         true <- s.account_version == i.account_version,
         %Workspace{} = w <- get(Workspace, s.workspace_id),
         true <- w.project_id == s.project_id and bound?(w, i),
         {:ok, policies} <- policies(s.project_id, i) do
      {:ok, {s, w, i, policies}}
    else
      {:error, _} = error -> error
      _ -> {:error, :unavailable}
    end
  end

  defp bound?(w, i),
    do:
      w.host_id == i.host_id and
        Repo.exists?(from b in Binding, where: b.workspace_id == ^w.id and b.instance_id == ^i.id)

  defp policies(id, i) do
    case Repo.get(Project, id) do
      %Project{state: "active", config: config} ->
        required = Map.get(config || %{}, "cli_required_policies", [])
        verified = i.diagnostics["verified_policies"] || []

        if is_list(required) and Enum.all?(required, &(&1 in verified)),
          do: {:ok, required},
          else: {:error, :unsupported_policy}

      _ ->
        {:error, :project_inactive}
    end
  end

  defp binding_params(s, w, i, policies),
    do:
      Map.merge(identity(i), %{
        "session_id" => s.id,
        "workspace" => w.path,
        "allowed_capabilities" => i.allowed_capabilities,
        "required_policies" => policies
      })

  defp identity(i),
    do: %{"instance_id" => i.id, "profile" => i.profile, "account_version" => i.account_version}

  defp request_snapshot(s, i, method, params) do
    with {:ok, snapshot} <- call(i, method, params),
         %{
           "session_id" => sid,
           "instance_id" => iid,
           "generation" => gen,
           "cursor" => cursor,
           "status" => status
         }
         when sid == s.id and iid == i.id and is_binary(gen) and is_integer(cursor) and
                cursor >= 0 and is_binary(status) <- snapshot,
         true <- gen != s.generation or cursor >= s.cursor,
         :ok <-
           update_index(s, %{
             native_id: snapshot["native_id"],
             generation: gen,
             cursor: cursor,
             status: status
           }) do
      capabilities = Map.take(snapshot["capabilities"] || %{}, ["close" | i.allowed_capabilities])
      {:ok, Map.put(snapshot, "capabilities", capabilities)}
    else
      {:error, _} = error -> error
      false -> {:error, :stale_snapshot}
      _ -> {:error, :invalid_host_response}
    end
  end

  defp update_index(s, fields) do
    if Map.take(s, Map.keys(fields)) == fields do
      :ok
    else
      query = from row in Session, where: row.id == ^s.id and row.revision == ^s.revision

      case Repo.update_all(query,
             set: Map.to_list(Map.put(fields, :updated_at, DateTime.utc_now())),
             inc: [revision: 1]
           ) do
        {1, _} -> :ok
        _ -> {:error, :stale_snapshot}
      end
    end
  end

  defp call(i, method, params) do
    client = Application.get_env(:samgita, :cli_host_client, Client)
    client.request(Repo.get!(Host, i.host_id), method, params)
  end

  defp get(schema, id), do: if(Params.uuid?(id), do: Repo.get(schema, id))

  defp absolute_path(cs, field) do
    cs |> validate_length(field, max: 4096) |> validate_format(field, ~r/\A\/[^\x00\r\n]*\z/)
  end
end
