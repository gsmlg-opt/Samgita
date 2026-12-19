import { createElement, useLayoutEffect, useRef, useState } from "react"
import { flushSync } from "react-dom"
import { createRoot } from "react-dom/client"
import { DataGrid, useDataGridModel } from "@duskmoon-dev/components/data-grid"

function moveContents(from, to) {
  while (from.firstChild) {
    const child = from.firstChild
    if (to.moveBefore && child.isConnected && to.isConnected) {
      to.moveBefore(child, null)
    } else {
      to.appendChild(child)
    }
  }
}

function NativeCell({ cell, mounts }) {
  const ref = useRef(null)
  useLayoutEffect(() => {
    const target = ref.current
    mounts.set(cell, target)
    moveContents(cell, target)
    return () => {
      moveContents(target, cell)
      mounts.delete(cell)
    }
  }, [cell, mounts])

  return createElement("div", { ref, className: `min-w-0 [overflow-wrap:anywhere] ${cell.className}` })
}

function searchableText(cell) {
  const nodes = document.createTreeWalker(cell, NodeFilter.SHOW_TEXT)
  const parts = []
  while (nodes.nextNode()) {
    const node = nodes.currentNode
    if (!node.parentElement.closest("dialog, [popover], [hidden], [aria-hidden=true], .sr-only, button")) {
      parts.push(node.textContent.trim())
    }
  }
  return parts.filter(Boolean).join(" ")
}

const rowId = row => row.id

function ServerGrid({ hook, ...props }) {
  const { page, pageSize, pageSizes, rowCount } = hook.el.dataset
  const [search, setSearch] = useState({ keyword: "", filters: [] })
  const [status, setStatus] = useState("ready")
  const query = { ...search, sorting: [], pageIndex: Number(page) - 1, pageSize: Number(pageSize) }
  const offset = query.pageIndex * query.pageSize
  const range = props.rows.length ? [offset + 1, offset + props.rows.length] : [0, 0]

  // Server mode delegates filtering too. Keep "Search this page" local to the
  // loaded rows and let LiveView supply the page boundaries and overall count.
  const filtered = useDataGridModel({
    columns: props.columns,
    rows: props.rows,
    getRowId: rowId,
    mode: "client",
    pagination: false,
    state: { query, view: { ...props.defaultView, columns: [] }, selection: { rowIds: [] } },
  })

  async function request(event, params) {
    setStatus("loading")
    try {
      await hook.pushEvent(event, { id: props.gridId, ...params })
      setStatus("ready")
    } catch {
      setStatus("error")
    }
  }

  function changeQuery(next) {
    if (next.keyword !== query.keyword || next.filters !== query.filters) {
      setSearch({ keyword: next.keyword, filters: next.filters })
      return
    }
    request("record_grid.page", {
      page: next.pageIndex + 1,
      page_size: next.pageSize,
    })
  }

  const refresh = () => request("record_grid.refresh")

  return createElement(DataGrid, {
    ...props,
    mode: "server",
    query,
    rows: filtered.rows.map(row => row.original),
    rowCount: Number(rowCount),
    showTotal: total => props.showTotal(total, range),
    pagination: true,
    pageSizes: pageSizes ? JSON.parse(pageSizes) : props.pageSizes,
    onQueryChange: changeQuery,
    onRefresh: refresh,
    onRetry: refresh,
    loading: status === "loading",
    error: status === "error" ? hook.el.dataset.loadError : undefined,
  })
}

function cellValue(cell, type) {
  if (type === "number") {
    const raw = cell.dataset.gridValue
    return raw && Number.isFinite(Number(raw)) ? Number(raw) : null
  }
  if (type === "timestamp") {
    const time = Date.parse(cell.querySelector("time")?.dateTime)
    return Number.isFinite(time) ? new Date(time).toISOString() : null
  }
  return searchableText(cell)
}

function renderGrid(hook) {
  const { el, source, display, root, mounts } = hook
  const table = source.querySelector("table")
  const headers = Array.from(table?.tHead?.rows[0]?.cells ?? [])
  const records = Array.from(table?.tBodies ?? []).flatMap(body => Array.from(body.rows))
  const emptyCell = records.length === 1 && records[0].cells.length === 1 &&
    records[0].cells[0].colSpan > 1 ? records[0].cells[0] : null
  const rows = emptyCell ? [] : records
  // An unfamiliar table with spanned cells keeps its native rendering.
  if (!headers.length || rows.some(row => row.cells.length !== headers.length ||
      Array.from(row.cells).some(cell => cell.colSpan !== 1 || cell.rowSpan !== 1))) {
    flushSync(() => root.render(null))
    source.hidden = false
    display.hidden = true
    return
  }

  const paged = el.dataset.paged === "true"
  const columns = headers.map((header, index) => {
    const id = `column-${index}`
    const actions = header.hasAttribute("data-grid-actions") || header.classList.contains("record-grid-actions")
    const valueType = header.dataset.gridType || "text"
    const width = Number(header.dataset.gridWidth) || undefined
    const pinned = header.hasAttribute("data-grid-pin") || header.classList.contains("record-grid-pin")
    const identityWidth = width ?? 160
    return {
      id, field: id, label: header.textContent.trim(), valueType,
      searchable: !actions,
      filter: actions ? undefined : { control: valueType },
      sort: paged || actions ? undefined : {},
      width,
      minWidth: Number(header.dataset.gridMinWidth) || undefined,
      pin: index === 0 && pinned && identityWidth <= 160 && el.clientWidth >= identityWidth * 2 ? "left" : null,
      hideable: !actions,
      align: header.classList.contains("text-right") ? "right" : "left",
      wrap: true,
      renderCell: (_value, row) => createElement(NativeCell, { cell: row.cells[index], mounts }),
    }
  })
  const data = rows.map(row => {
    const key = row.dataset.gridRowId || row.id || row.querySelector("[data-grid-row-id]")?.dataset.gridRowId
    if (!key && !hook.rowKeys.has(row)) hook.rowKeys.set(row, `row-${++hook.sequence}`)
    const record = { id: key || hook.rowKeys.get(row), cells: Array.from(row.cells) }
    columns.forEach((column, index) => { record[column.field] = cellValue(record.cells[index], column.valueType) })
    return record
  })

  display.hidden = false
  const active = document.activeElement
  const focus = source.contains(active) ? active : hook.focus
  const search = el.dataset.searchLabel
  const serverPaged = el.hasAttribute("data-page")
  flushSync(() => root.render(createElement(serverPaged ? ServerGrid : DataGrid, {
    ...(serverPaged && { hook }),
    key: JSON.stringify(columns.map(column => column.label)),
    gridId: el.id,
    role: "region",
    "aria-label": el.dataset.label,
    columns,
    rows: data,
    getRowId: rowId,
    defaultView: { density: "compact", fontSize: 13 },
    defaultQuery: { pageSize: 10 },
    search: { label: search, placeholder: search },
    pagination: !paged && data.length > 0,
    pageSizes: [10, 20, 50],
    showTotal: (total, [start, end]) => `${start}–${end} of ${total ?? "?"}`,
    emptyMessage: data.length ? undefined : emptyCell?.textContent.trim() || el.dataset.emptyMessage,
    selectable: false,
  })))
  // React reuses the cell component when LiveView patches its original children.
  for (const [cell, target] of mounts) moveContents(cell, target)
  source.hidden = true
  if (focus?.isConnected && display.contains(focus) && document.activeElement === document.body) {
    focus.focus({ preventScroll: true })
  }
  hook.focus = null
}

export const RecordGrid = {
  mounted() {
    this.source = this.el.querySelector("[data-grid-source]")
    this.display = this.el.querySelector("[data-grid-display]")
    this.root = createRoot(this.display)
    this.mounts = new Map()
    this.rowKeys = new WeakMap()
    this.sequence = 0
    renderGrid(this)
  },

  beforeUpdate() {
    // Return the actual LiveView-owned DOM (including hooked buttons and dialogs)
    // before morphdom reconciles the table and mounts or destroys its child hooks.
    this.focus = this.display.contains(document.activeElement) ? document.activeElement : null
    this.source.hidden = false
    for (const [cell, target] of this.mounts) moveContents(target, cell)
  },

  updated() { renderGrid(this) },

  destroyed() { this.root.unmount() },
}
