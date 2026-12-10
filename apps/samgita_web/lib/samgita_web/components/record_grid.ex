defmodule SamgitaWeb.RecordGrid do
  @moduledoc "Enhances a LiveView table with the DuskMoon DataGrid and retains its server pager."
  use SamgitaWeb, :html

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :paged, :boolean, default: false
  attr :empty_message, :string, required: true
  slot :inner_block, required: true
  slot :footer

  def grid(assigns) do
    ~H"""
    <div
      id={@id}
      phx-hook="RecordGrid"
      class="record-grid min-w-0 max-w-full"
      data-label={@label}
      data-paged={to_string(@paged)}
      data-search-label={if @paged, do: gettext("Search this page"), else: gettext("Search")}
      data-empty-message={@empty_message}
    >
      <div data-grid-source class="overflow-x-auto">{render_slot(@inner_block)}</div>
      <div id={@id <> "-display"} data-grid-display phx-update="ignore" hidden></div>
      <div
        :if={@footer != []}
        class="record-grid-footer data-grid-pagination table-compact table-font-13"
      >
        {render_slot(@footer)}
      </div>
    </div>
    """
  end
end
