defmodule SamgitaWeb.ProviderLive.Project do
  @moduledoc false
  use SamgitaWeb, :live_component
  alias Samgita.CLIProviders
  alias SamgitaWeb.ProviderLive.Forms

  @impl true
  def mount(socket), do: {:ok, assign(socket, selection: %{}, binding: %{}, error: nil)}

  @impl true
  def update(assigns, socket), do: {:ok, socket |> assign(assigns) |> load()}

  defp load(socket) do
    catalog = CLIProviders.project_catalog(socket.assigns.project_id)

    socket
    |> assign(
      required_policies: catalog.required_policies,
      repositories: catalog.repositories,
      workspaces: catalog.workspaces,
      sessions: catalog.sessions,
      hosts: CLIProviders.list_hosts(),
      instances: CLIProviders.list_instances()
    )
    |> assign(
      :policy_form,
      policy_form(
        socket.assigns[:policy_form],
        catalog.required_policies,
        to_string(catalog.project_version)
      )
    )
    |> select(socket.assigns.selection)
    |> bind_form(socket.assigns.binding)
  end

  defp policy_form(%{params: %{"version" => version}} = form, _ids, version), do: form

  defp policy_form(_, ids, version) do
    to_form(
      %{
        "ids" => Enum.join(ids, ", "),
        "version" => version,
        "command_id" => Ecto.UUID.generate()
      },
      as: :policies
    )
  end

  defp select(socket, params) do
    a = socket.assigns

    repo = Forms.select(a.repositories, params["repository_id"])
    workspaces = Enum.filter(a.workspaces, &(&1.repository_id == repo))

    workspace_options =
      for ws <- workspaces, do: {ws.id, "#{name(a.hosts, ws.host_id)} · #{ws.path}"}

    workspace_id = Forms.select(workspace_options, params["workspace_id"])
    ws = Enum.find(workspaces, &(&1.id == workspace_id))

    instances =
      if ws, do: Enum.filter(a.instances, &(&1.enabled && &1.id in ws.instance_ids)), else: []

    eligible =
      Enum.filter(instances, fn instance ->
        verified = instance.diagnostics["verified_policies"] || []
        Enum.all?(a.required_policies, &(&1 in verified))
      end)

    instance_options = Forms.options(eligible)

    instance_id =
      Forms.select(instance_options, params["instance_id"], ws && ws.default_instance_id)

    values = %{
      "repository_id" => repo,
      "workspace_id" => workspace_id,
      "instance_id" => instance_id
    }

    assign(socket,
      repo_options: a.repositories,
      workspace_options: workspace_options,
      instance_options: instance_options,
      excluded_instances: length(instances) - length(eligible),
      selection: values,
      new_session: to_form(values, as: :session)
    )
  end

  defp bind_form(socket, params) do
    hosts = Forms.options(socket.assigns.hosts)
    host = Forms.select(hosts, params["host_id"])
    instances = socket.assigns.instances |> Enum.filter(&(&1.host_id == host)) |> Forms.options()
    ids = Enum.filter(params["instance_ids"] || [], &List.keymember?(instances, &1, 0))
    defaults = Enum.filter(instances, &(elem(&1, 0) in ids))
    default = params["default_instance_id"]

    values =
      params
      |> Map.put("host_id", host)
      |> Map.put("instance_ids", ids)
      |> Map.put("default_instance_id", if(List.keymember?(defaults, default, 0), do: default))

    assign(socket,
      binding: values,
      workspace_form: to_form(values, as: :workspace),
      host_options: hosts,
      binding_options: instances,
      default_options: defaults
    )
  end

  defp name(rows, id) do
    case Enum.find(rows, &(&1.id == id)) do
      nil -> id
      row -> row.name
    end
  end

  @impl true
  def handle_event("choose-session", %{"session" => params}, socket),
    do: {:noreply, select(socket, params)}

  def handle_event("new-session", %{"session" => params}, socket) do
    a = socket.assigns

    with true <-
           Enum.any?(
             a.workspaces,
             &(&1.id == params["workspace_id"] && &1.repository_id == params["repository_id"])
           ),
         {:ok, session} <-
           CLIProviders.open(a.project_id, params["workspace_id"], params["instance_id"]) do
      {:noreply, push_navigate(socket, to: ~p"/sessions/#{session.id}")}
    else
      {:error, {:open_failed, session_id, reason}} ->
        {:noreply,
         socket
         |> put_flash(
           :error,
           "Session opening was not confirmed (#{Forms.error(reason)}). Reconnecting to the recorded session."
         )
         |> push_navigate(to: ~p"/sessions/#{session_id}")}

      false ->
        {:noreply, socket |> assign(error: "Choose a registered workspace.") |> load()}

      {:error, error} ->
        {:noreply, socket |> assign(error: Forms.error(error)) |> load()}
    end
  end

  def handle_event("save-policies", %{"policies" => values}, socket) do
    ids = Forms.csv(values["ids"] || "")

    with {version, ""} <- Integer.parse(values["version"] || ""),
         {:ok, _} <-
           CLIProviders.set_required_policies(
             socket.assigns.project_id,
             version,
             ids,
             values["command_id"]
           ) do
      {:noreply, socket |> assign(error: nil, policy_form: nil) |> load()}
    else
      {:error, error} ->
        {:noreply,
         assign(socket, error: Forms.error(error), policy_form: to_form(values, as: :policies))}

      _ ->
        {:noreply,
         assign(socket, error: "Refresh this project before editing the required policies.")}
    end
  end

  def handle_event("edit-workspace", %{"workspace" => params}, socket),
    do: {:noreply, bind_form(socket, params)}

  def handle_event("bind-workspace", %{"workspace" => params}, socket) do
    attrs = Map.update(params, "mcp_servers", [], &Forms.csv/1)

    case CLIProviders.create_workspace(socket.assigns.project_id, attrs) do
      {:ok, ws} ->
        selected = %{"repository_id" => ws.repository_id, "workspace_id" => ws.id}
        {:noreply, socket |> assign(error: nil, binding: %{}, selection: selected) |> load()}

      {:error, error} ->
        {:noreply, assign(socket, error: Forms.error(error))}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section id="project-cli-sessions" aria-label="Interactive CLI sessions">
      <.dm_card>
        <:title>Interactive sessions</:title>
        <p :if={@error} role="alert" class="text-error">{@error}</p>
        <.form
          for={@new_session}
          id="new-cli-session"
          phx-change="choose-session"
          phx-submit="new-session"
          phx-target={@myself}
          class="grid items-end gap-3 sm:grid-cols-2 lg:grid-cols-4"
        >
          <.dm_select
            field={@new_session[:repository_id]}
            label="Repository"
            options={@repo_options}
            disabled={@repo_options == []}
          />
          <.dm_select
            field={@new_session[:workspace_id]}
            label="Workspace"
            options={@workspace_options}
            disabled={@workspace_options == []}
          />
          <.dm_select
            field={@new_session[:instance_id]}
            label="Provider instance"
            options={@instance_options}
            disabled={@instance_options == []}
          />
          <.dm_btn
            native_submit
            variant="primary"
            disabled={@instance_options == []}
            phx-disable-with="Opening…"
          >
            New session
          </.dm_btn>
        </.form>
        <p :if={@workspace_options == []} class="mt-3">
          Bind a workspace to this repository to start a session.
        </p>
        <p :if={@excluded_instances > 0} class="mt-3">
          {ngettext(
            "One instance lacks verification for the required policies.",
            "%{count} instances lack verification for the required policies.",
            @excluded_instances
          )}
          {Enum.join(@required_policies, ", ")}
        </p>
        <p :if={@workspace_options != [] && @instance_options == [] && @excluded_instances == 0}>
          This workspace has no enabled instances.
        </p>
        <ul :if={@sessions != []} class="mt-4 divide-y divide-outline-variant">
          <li :for={s <- @sessions} class="flex flex-wrap items-center gap-3 py-2">
            <.dm_link navigate={~p"/sessions/#{s.id}"}>{name(@instances, s.instance_id)} · {s.native_id ||
              s.id}</.dm_link>
            <span>{s.status}</span>
          </li>
        </ul>
        <details id="cli-project-policies" class="mt-4" phx-mounted={JS.ignore_attributes("open")}>
          <summary>Required provider policies</summary>
          <.form
            for={@policy_form}
            id="cli-provider-policies"
            phx-submit="save-policies"
            phx-target={@myself}
            class="mt-3 grid gap-3"
          >
            <input
              type="hidden"
              name={@policy_form[:version].name}
              value={@policy_form[:version].value}
            />
            <input
              type="hidden"
              name={@policy_form[:command_id].name}
              value={@policy_form[:command_id].value}
            />
            <.dm_input
              field={@policy_form[:ids]}
              label="Required verified policy IDs"
              helper="Comma-separated. Leave empty to allow any bound instance."
            />
            <.dm_btn native_submit phx-disable-with="Saving…">Save required policies</.dm_btn>
          </.form>
        </details>
        <details id="bind-provider-workspace" class="mt-4" phx-mounted={JS.ignore_attributes("open")}>
          <summary>Bind workspace</summary>
          <p :if={@hosts == []} class="py-2">
            <.dm_link navigate={~p"/settings?section=hosts"}>Register a provider host and instance</.dm_link>
          </p>
          <p :if={@repo_options == []}>Associate a repository with this project first.</p>
          <.form
            :if={@hosts != [] && @repo_options != []}
            for={@workspace_form}
            id="bind-cli-workspace"
            phx-change="edit-workspace"
            phx-submit="bind-workspace"
            phx-target={@myself}
            class="mt-3 grid gap-3 sm:grid-cols-2"
          >
            <.dm_select
              field={@workspace_form[:repository_id]}
              label="Repository"
              options={@repo_options}
            />
            <.dm_select field={@workspace_form[:host_id]} label="Host" options={@host_options} />
            <.dm_input
              field={@workspace_form[:path]}
              label="Absolute checkout or worktree path"
              required
            />
            <.dm_select
              field={@workspace_form[:instance_ids]}
              label="Available instances"
              multiple
              options={@binding_options}
            />
            <.dm_select
              field={@workspace_form[:default_instance_id]}
              label="Default instance"
              prompt="No default"
              options={@default_options}
            />
            <.dm_input
              field={@workspace_form[:mcp_servers]}
              label="HTTP MCP preset IDs"
              helper="Optional, comma-separated names configured on this host."
            />
            <.dm_btn native_submit disabled={@binding_options == []}>Bind workspace</.dm_btn>
          </.form>
        </details>
      </.dm_card>
    </section>
    """
  end
end
