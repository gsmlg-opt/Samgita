defmodule SamgitaWeb.ProviderLive.Hosts do
  @moduledoc false
  use SamgitaWeb, :live_component
  alias Samgita.{CLIProviders, CodexHosts, Principal}
  alias SamgitaWeb.ProviderLive.Forms

  @profiles ~w(antigravity grok-build claude-code)
  @capabilities ~w(prompt cancel decide recover)

  @impl true
  def mount(socket) do
    {:ok, assign(socket, host_form: host_form(), instance_form: instance_form(), error: nil)}
  end

  @impl true
  def update(assigns, socket), do: {:ok, socket |> assign(assigns) |> load()}

  defp load(socket) do
    {:ok, codex} = CodexHosts.list(Principal.operator())

    assign(socket,
      hosts: CLIProviders.list_hosts(),
      instances: CLIProviders.list_instances(),
      codex: codex
    )
  end

  defp host_form(params \\ %{"transport" => "unix", "proxy_path" => "samgita-cli-proxy"}),
    do: to_form(params, as: :host)

  defp instance_form(params \\ %{"allowed_capabilities" => @capabilities}),
    do: to_form(params, as: :instance)

  @impl true
  def handle_event("host-change", %{"host" => values}, socket),
    do: {:noreply, assign(socket, host_form: host_form(values))}

  def handle_event("instance-change", %{"instance" => values}, socket),
    do: {:noreply, assign(socket, instance_form: instance_form(values))}

  def handle_event("host-create", %{"host" => values}, socket) do
    case CLIProviders.create_host(values) do
      {:ok, _host} ->
        {:noreply, socket |> assign(host_form: host_form(), error: nil) |> load()}

      {:error, error} ->
        {:noreply, assign(socket, host_form: host_form(values), error: Forms.error(error))}
    end
  end

  def handle_event("instance-create", %{"instance" => values}, socket) do
    values = if values["id"] == "", do: Map.delete(values, "id"), else: values
    values = Map.put_new(values, "allowed_capabilities", [])

    case CLIProviders.create_instance(values) do
      {:ok, _instance} ->
        {:noreply, socket |> assign(instance_form: instance_form(), error: nil) |> load()}

      {:error, error} ->
        {:noreply,
         assign(socket, instance_form: instance_form(values), error: Forms.error(error))}
    end
  end

  def handle_event("probe", %{"id" => id}, socket), do: result(socket, CLIProviders.probe(id))

  def handle_event("set-enabled", %{"id" => id, "enabled" => value}, socket),
    do: result(socket, CLIProviders.set_enabled(id, value == "true"))

  defp result(socket, {:error, error}),
    do: {:noreply, socket |> assign(error: Forms.error(error)) |> load()}

  defp result(socket, _success), do: {:noreply, socket |> assign(error: nil) |> load()}

  defp diagnostics(nil), do: []

  defp diagnostics(info) do
    for {label, key} <- [
          {"Binary version", "binary_version"},
          {"Agent version", "agent_version"},
          {"Protocol", "protocol_version"},
          {"Login", "login_status"},
          {"Last handshake", "last_handshake"},
          {"Error", "error"}
        ],
        value = info[key],
        is_binary(value) or is_number(value),
        do: {label, value}
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, profiles: @profiles, capabilities: @capabilities)

    ~H"""
    <section id="section-hosts" class="space-y-5">
      <p :if={@error} role="alert" class="text-error">{@error}</p>
      <.dm_card>
        <:title>Provider hosts</:title>
        <p :if={@hosts == []}>No CLI hosts registered.</p>
        <div :for={host <- @hosts} class="border-b border-outline-variant py-3">
          <h3 class="font-semibold">{host.name}</h3>
          <code class="break-all">{host.ssh_host || "Local"} · {host.socket_path}</code>
          <ul>
            <li :for={instance <- Enum.filter(@instances, &(&1.host_id == host.id))} class="my-3">
              <p class="font-medium">
                {instance.name} · {instance.profile} · {if instance.enabled,
                  do: "Enabled",
                  else: "Disabled"}
              </p>
              <code class="break-all">{instance.id}</code>
              <p>Account configuration {instance.account_version}</p>
              <dl class="flex flex-wrap gap-3">
                <div :for={{label, value} <- diagnostics(instance.diagnostics)}>
                  <dt class="text-sm text-on-surface-variant">{label}</dt><dd>{value}</dd>
                </div>
              </dl>
              <p :if={is_map(instance.diagnostics["capabilities"])}>
                Observed capabilities: {for({k, true} <- instance.diagnostics["capabilities"], do: k)
                |> Enum.join(", ")}
              </p>
              <p :if={is_list(instance.diagnostics["limits"]) && instance.diagnostics["limits"] != []}>
                Unavailable callbacks: {Enum.join(instance.diagnostics["limits"], ", ")}
              </p>
              <div class="mt-2 flex gap-2">
                <.dm_btn
                  phx-click="probe"
                  phx-value-id={instance.id}
                  phx-target={@myself}
                  phx-disable-with="Probing…"
                >
                  Probe instance
                </.dm_btn>
                <.dm_btn
                  phx-click="set-enabled"
                  phx-value-id={instance.id}
                  phx-value-enabled={to_string(!instance.enabled)}
                  phx-target={@myself}
                >
                  {if instance.enabled, do: "Disable", else: "Enable"}
                </.dm_btn>
              </div>
            </li>
          </ul>
        </div>
        <details id="register-provider-host" class="mt-4" phx-mounted={JS.ignore_attributes("open")}>
          <summary>Register host</summary>
          <.form
            for={@host_form}
            id="provider-host-form"
            phx-target={@myself}
            phx-change="host-change"
            phx-submit="host-create"
            class="mt-3 grid gap-3"
          >
            <.dm_input field={@host_form[:name]} label="Host name" required />
            <.dm_select
              field={@host_form[:transport]}
              label="Connection"
              options={[{"unix", "Local Unix socket"}, {"ssh", "SSH proxy"}]}
            />
            <.dm_input
              :if={@host_form[:transport].value == "ssh"}
              field={@host_form[:ssh_host]}
              label="SSH host alias"
              required
            />
            <.dm_input
              :if={@host_form[:transport].value == "ssh"}
              field={@host_form[:proxy_path]}
              label="Remote proxy executable"
              required
            />
            <.dm_input field={@host_form[:socket_path]} label="Private socket path" required />
            <.dm_btn native_submit>Register host</.dm_btn>
          </.form>
        </details>
        <details
          :if={@hosts != []}
          id="register-provider-instance"
          class="mt-4"
          phx-mounted={JS.ignore_attributes("open")}
        >
          <summary>Register instance</summary>
          <.form
            for={@instance_form}
            id="provider-instance-form"
            phx-target={@myself}
            phx-change="instance-change"
            phx-submit="instance-create"
            class="mt-3 grid gap-3"
          >
            <.dm_select field={@instance_form[:host_id]} label="Host" options={Forms.options(@hosts)} />
            <.dm_select
              field={@instance_form[:profile]}
              label="Profile"
              options={Enum.map(@profiles, &{&1, &1})}
            />
            <.dm_input field={@instance_form[:name]} label="Instance name" required />
            <.dm_input
              field={@instance_form[:id]}
              label="Host preset UUID"
              helper="Leave blank to generate a new instance UUID for the host preset."
            />
            <.dm_input
              field={@instance_form[:account_version]}
              label="Host account configuration version"
              required
            />
            <.dm_select
              field={@instance_form[:allowed_capabilities]}
              label="Allowed operations"
              multiple
              options={Enum.map(@capabilities, &{&1, &1})}
            />
            <.dm_btn native_submit>Register instance</.dm_btn>
          </.form>
        </details>
      </.dm_card>
      <.dm_card :if={@codex != []}>
        <:title>Codex hosts</:title>
        <ul>
          <li :for={host <- @codex}>
            {host["machine_name"] || host["agent_name"]} · {get_in(host, ["status", "state"])} ·
            <.dm_link navigate={~p"/agents/#{host["agent_id"]}"}>Manage agent</.dm_link>
          </li>
        </ul>
      </.dm_card>
    </section>
    """
  end
end
