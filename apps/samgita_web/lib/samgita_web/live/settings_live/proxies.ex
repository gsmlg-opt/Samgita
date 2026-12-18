defmodule SamgitaWeb.SettingsLive.Proxies do
  @moduledoc false
  use SamgitaWeb, :live_component
  alias Samgita.Proxies
  alias Samgita.Proxies.Proxy

  @impl true
  def mount(socket) do
    {:ok, socket |> assign(error: nil, notice: nil) |> edit(%Proxy{})}
  end

  @impl true
  def update(assigns, socket), do: {:ok, socket |> assign(assigns) |> load()}

  defp load(socket) do
    applied = Proxies.github_proxy()

    assign(socket,
      proxies: Proxies.list_proxies(),
      applied: applied,
      github_form: to_form(%{"proxy_id" => if(applied, do: applied.id, else: "")}, as: :github)
    )
  end

  defp edit(socket, proxy) do
    assign(socket, editing: proxy, form: to_form(Proxies.change_proxy(proxy), as: :proxy))
  end

  @impl true
  def handle_event("validate", %{"proxy" => attrs}, socket) do
    changeset = Proxies.change_proxy(socket.assigns.editing, attrs)
    {:noreply, assign(socket, form: to_form(%{changeset | action: :validate}, as: :proxy))}
  end

  def handle_event("save", %{"proxy" => attrs}, socket) do
    case Proxies.save_proxy(socket.assigns.editing, attrs) do
      {:ok, _proxy} ->
        {:noreply,
         socket |> edit(%Proxy{}) |> assign(error: nil, notice: gettext("Proxy saved.")) |> load()}

      {:error, changeset} ->
        {:noreply, assign(socket, form: to_form(changeset, as: :proxy), notice: nil)}
    end
  end

  def handle_event("edit", %{"id" => id}, socket) do
    case Enum.find(socket.assigns.proxies, &(&1.id == id)) do
      nil -> {:noreply, missing_proxy(socket)}
      proxy -> {:noreply, socket |> edit(proxy) |> assign(error: nil, notice: nil)}
    end
  end

  def handle_event("cancel", _params, socket),
    do: {:noreply, socket |> edit(%Proxy{}) |> assign(error: nil, notice: nil)}

  def handle_event("delete", %{"id" => id}, socket) do
    with proxy when not is_nil(proxy) <- Enum.find(socket.assigns.proxies, &(&1.id == id)),
         {:ok, _proxy} <- Proxies.delete_proxy(proxy) do
      socket = if socket.assigns.editing.id == id, do: edit(socket, %Proxy{}), else: socket
      {:noreply, socket |> assign(error: nil, notice: gettext("Proxy deleted.")) |> load()}
    else
      {:error, :in_use} ->
        {:noreply,
         socket
         |> assign(
           error: gettext("Select another proxy or Direct in GitHub settings first."),
           notice: nil
         )
         |> load()}

      _ ->
        {:noreply, missing_proxy(socket)}
    end
  end

  def handle_event("apply", %{"github" => %{"proxy_id" => id}}, socket) do
    case Proxies.set_github_proxy(if(id == "", do: nil, else: id)) do
      :ok ->
        {:noreply, socket |> assign(error: nil, notice: gettext("GitHub proxy saved.")) |> load()}

      {:error, :not_found} ->
        {:noreply, missing_proxy(socket)}
    end
  end

  defp missing_proxy(socket) do
    socket |> assign(error: gettext("Proxy no longer exists."), notice: nil) |> load()
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section id={@id} class="space-y-5">
      <p :if={@error} id={"#{@id}-error"} role="alert" class="text-error">{@error}</p>
      <p :if={@notice} id={"#{@id}-notice"} role="status" class="text-success">{@notice}</p>
      <.dm_card :if={@mode == :github} variant="bordered">
        <:title>{gettext("GitHub proxy")}</:title>
        <p id="github-proxy-applied" class="mb-3 break-words text-sm text-on-surface-variant">
          {if @applied,
            do: gettext("GitHub requests use %{name}.", name: @applied.name),
            else: gettext("Direct connection to GitHub.")}
        </p>
        <.form
          for={@github_form}
          id="github-proxy-form"
          phx-target={@myself}
          phx-submit="apply"
          class="flex flex-wrap items-end gap-3"
        >
          <div class="min-w-0 grow basis-56">
            <.dm_select
              field={@github_form[:proxy_id]}
              label={gettext("Connection")}
              options={[{"", gettext("Direct")}] ++ Enum.map(@proxies, &{&1.id, &1.name})}
            />
          </div>
          <.dm_btn type="submit" variant="primary">{gettext("Save proxy")}</.dm_btn>
          <.link patch={~p"/settings?section=proxies"} class="btn btn-ghost">
            {gettext("Manage proxies")}
          </.link>
        </.form>
      </.dm_card>
      <.dm_card :if={@mode == :manage} variant="bordered">
        <:title>{gettext("Proxies")}</:title>
        <p class="mb-3 text-sm text-on-surface-variant">
          {gettext("After saving a proxy, select it in")}
          <.link patch={~p"/settings?section=github"} class="link">{gettext("GitHub settings")}</.link>.
        </p>
        <p :if={@proxies == []} id="proxies-empty" class="text-on-surface-variant">
          {gettext("No proxies configured.")}
        </p>
        <ul id="proxy-list" class="divide-y divide-outline-variant">
          <li
            :for={proxy <- @proxies}
            id={"proxy-#{proxy.id}"}
            class="flex flex-wrap items-center justify-between gap-3 py-3"
          >
            <div class="min-w-0">
              <p class="break-words font-semibold">{proxy.name}</p>
              <p class="break-all text-sm text-on-surface-variant">{endpoint(proxy)}</p>
              <p :if={@applied && @applied.id == proxy.id} class="text-sm">
                {gettext("Used by GitHub")}
              </p>
            </div>
            <div class="flex gap-2">
              <.dm_btn phx-click="edit" phx-value-id={proxy.id} phx-target={@myself}>
                {gettext("Edit")}
              </.dm_btn>
              <.dm_btn
                phx-click="delete"
                phx-value-id={proxy.id}
                phx-target={@myself}
                disabled={!is_nil(@applied) && @applied.id == proxy.id}
                title={
                  if @applied && @applied.id == proxy.id,
                    do: gettext("Change the GitHub proxy before deleting."),
                    else: gettext("Delete proxy")
                }
              >
                {gettext("Delete")}
              </.dm_btn>
            </div>
          </li>
        </ul>
      </.dm_card>
      <.dm_card :if={@mode == :manage} variant="bordered">
        <:title>{if @editing.id, do: gettext("Edit proxy"), else: gettext("Add proxy")}</:title>
        <.form
          for={@form}
          id="proxy-form"
          phx-target={@myself}
          phx-change="validate"
          phx-submit="save"
          class="grid gap-4 sm:grid-cols-2"
        >
          <.dm_input field={@form[:name]} label={gettext("Name")} required />
          <.dm_select
            id="proxy_scheme"
            name="proxy[scheme]"
            value={to_string(@form[:scheme].value || :http)}
            label={gettext("Protocol")}
            options={[{"http", "HTTP"}, {"https", "HTTPS"}]}
          />
          <.dm_input field={@form[:host]} label={gettext("Host")} required />
          <.dm_input
            field={@form[:port]}
            type="number"
            min="1"
            max="65535"
            label={gettext("Port")}
            required
          />
          <div class="flex flex-wrap gap-2 sm:col-span-2">
            <.dm_btn type="submit" variant="primary">{gettext("Save proxy")}</.dm_btn>
            <.dm_btn :if={@editing.id} type="button" phx-click="cancel" phx-target={@myself}>
              {gettext("Cancel")}
            </.dm_btn>
          </div>
        </.form>
      </.dm_card>
    </section>
    """
  end

  defp endpoint(proxy),
    do: URI.to_string(%URI{scheme: to_string(proxy.scheme), host: proxy.host, port: proxy.port})
end
