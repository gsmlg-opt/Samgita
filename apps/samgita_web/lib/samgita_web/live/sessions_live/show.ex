defmodule SamgitaWeb.SessionsLive.Show do
  @moduledoc """
  Session page for both native Codex deep links and registered provider sessions.

  Each adapter owns its wire format, subscriptions, capabilities and recovery.
  Both present the same DuskMoon chat actions and message stream to the browser.
  Opening a permalink only attaches to the existing session.
  """
  use SamgitaWeb, :live_view
  alias SamgitaWeb.SessionsLive.{ACP, Codex}

  @impl true
  def mount(params, session, socket) do
    kind = if socket.assigns.live_action == :provider, do: :acp, else: :codex
    adapters = Application.get_env(:samgita_web, :session_adapters, %{codex: Codex, acp: ACP})
    adapter = Map.fetch!(adapters, kind)
    adapter.mount(params, session, assign(socket, :session_adapter, adapter))
  end

  @impl true
  def handle_params(params, uri, socket),
    do: socket.assigns.session_adapter.handle_params(params, uri, socket)

  @impl true
  def handle_event("chat.send", params, socket),
    do: socket.assigns.session_adapter.prompt(params, socket)

  def handle_event("chat.stop", params, socket),
    do: socket.assigns.session_adapter.stop(params, socket)

  def handle_event("chat.decide", params, socket),
    do: socket.assigns.session_adapter.decide(params, socket)

  def handle_event("chat.sync", params, socket),
    do: socket.assigns.session_adapter.sync(params, socket)

  def handle_event(event, params, socket),
    do: socket.assigns.session_adapter.handle_event(event, params, socket)

  @impl true
  def handle_info(message, socket),
    do: socket.assigns.session_adapter.handle_info(message, socket)

  @impl true
  def handle_async(name, result, socket),
    do: socket.assigns.session_adapter.handle_async(name, result, socket)

  @impl true
  def render(assigns), do: assigns.session_adapter.render(assigns)
end
