defmodule SamgitaWeb.SessionsLive.Driver do
  @moduledoc """
  Interactive session actions shared by all browser session adapters.
  The socket holds the selected binding and the driver's observed session state.
  Synchronization attaches to existing work and never submits a prompt.
  """
  @type socket :: Phoenix.LiveView.Socket.t()
  @type reply :: {:reply, map(), socket()}
  @callback prompt(map(), socket()) :: reply()
  @callback stop(map(), socket()) :: reply()
  @callback decide(map(), socket()) :: reply()
  @callback sync(map(), socket()) :: reply()
end
