defmodule SamgitaWeb.RecordGrid do
  @moduledoc "Enhances a LiveView table with DuskMoon DataGrid, optionally paging through LiveView."
  use SamgitaWeb, :html

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :paged, :boolean, default: false
  attr :page, :integer, default: nil
  attr :page_size, :integer, default: nil
  attr :page_sizes, :list, default: nil
  attr :row_count, :integer, default: nil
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
      data-page={@page}
      data-page-size={@page_size}
      data-page-sizes={@page_sizes && Jason.encode!(@page_sizes)}
      data-row-count={@row_count}
      data-load-error={@page && gettext("Could not load this page.")}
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
