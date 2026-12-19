defmodule SamgitaWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use SamgitaWeb, :html

  # Embed all files in layouts/* within this module.
  # The default root.html.heex file contains the HTML
  # skeleton of your application, namely HTML headers
  # and other static content.
  embed_templates "layouts/*"

  defp version_badge(assigns) do
    version = to_string(Application.spec(:samgita, :vsn))
    environment = to_string(Application.fetch_env!(:samgita_web, :env))
    build = Application.get_env(:samgita_web, :build_info, [])

    details = [
      {gettext("Version"), version},
      {gettext("Environment"), environment},
      {gettext("Git ref"), build[:git_ref]},
      {gettext("Commit"), build[:commit]},
      {gettext("Build time"), build[:built_at]}
    ]

    lines = for {label, value} <- details, value not in [nil, ""], do: "#{label}: #{value}"
    label = if environment == "dev", do: "v#{version}-dev", else: "v#{version}"
    assigns = assign(assigns, label: label, details: Enum.join(lines, "\n"))

    ~H"""
    <.dm_tooltip
      :let={trigger_attrs}
      id="appbar-version"
      content={@details}
      color="secondary"
      position="bottom"
      class="max-w-[calc(100vw-2rem)] text-left whitespace-pre-line [overflow-wrap:anywhere]"
    >
      <button
        type="button"
        class="shrink-0 cursor-help rounded-full"
        aria-label={gettext("Version details for %{version}", version: @label)}
        popovertarget="appbar-version-tooltip"
        {Map.delete(trigger_attrs, "title")}
      >
        <.dm_badge variant="secondary" size="lg" pill>{@label}</.dm_badge>
      </button>
    </.dm_tooltip>
    """
  end

  @doc """
  Shows the flash group using DuskmoonPhoenix's dm_flash_group.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    # Accessibility limitation tracked in duskmoon-dev/phoenix-duskmoon-ui#162:
    # the connected toast remains in the accessibility tree.
    ~H"""
    <.dm_flash_group flash={@flash} />
    """
  end
end
