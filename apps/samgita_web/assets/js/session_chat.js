// Codex session chat: the DuskMoon React chat with the public composition API
// (duskmoon_phoenix guides/react-chat.md). The default hook composer is a
// single-line input; Chat.Composer is the multi-line composer of the DuskMoon
// chat demo (Enter sends, Shift+Enter inserts a newline, Stop while working).
import React, { useEffect, useState } from "react"
import { Chat, ComposerSettings } from "@duskmoon-dev/components/chat"
import { Markdown } from "@duskmoon-dev/components/markdown"
import { DmIcon } from "@duskmoon-dev/components/icon"
import addIcon from "@duskmoon-dev/icons/ui/add"
import attachmentIcon from "@duskmoon-dev/icons/ui/attachment"
import bookIcon from "@duskmoon-dev/icons/ui/book-open"
import upIcon from "@duskmoon-dev/icons/ui/chevron-up"
import closeIcon from "@duskmoon-dev/icons/ui/close"
import fileIcon from "@duskmoon-dev/icons/ui/file"
import folderIcon from "@duskmoon-dev/icons/ui/folder"
import globeIcon from "@duskmoon-dev/icons/ui/globe"
import laptopIcon from "@duskmoon-dev/icons/ui/laptop"
import plugIcon from "@duskmoon-dev/icons/ui/plug"
import shieldIcon from "@duskmoon-dev/icons/ui/shield"
// TODO(upstream): duskmoon-dev/duskmoon-web#18 Publish the originals from duskmoon-dev/design#7.
// WORKAROUND(upstream): duskmoon-dev/duskmoon-web#18 Replace these when target and lightbulb ship.
import goalIcon from "@duskmoon-dev/icons/ui/pin"
import planIcon from "@duskmoon-dev/icons/ui/list-check"
import { createDuskmoonReactChat, useChatSubmission } from "duskmoon_phoenix/react-chat"

const h = React.createElement
const renderIcon = (icon, size = 18) => h(DmIcon, { icon, size })

// Where this session runs, as in the Codex app: project, local or remote, and
// the host with its connection status; it is attached above the composer.
function Context({ metadata, bridge }) {
  const { project, location, host, connected, recovering, goal, plan } = metadata
  return h(
    Chat.ComposerContext,
    { "data-session-context": true },
    project && h(Chat.ComposerContextItem, { icon: renderIcon(folderIcon, 16) }, project),
    location && h(Chat.ComposerContextItem, { icon: renderIcon(location === "Local" ? laptopIcon : globeIcon, 16) }, location),
    plan &&
      h(
        Chat.ComposerContextItem,
        { icon: renderIcon(planIcon), className: "text-primary", "data-session-plan": true },
        "Plan mode",
      ),
    goal &&
      h(
        Chat.ComposerContextItem,
        {
          icon: renderIcon(goalIcon),
          title: goal.objective,
          "data-session-goal": true,
          action: {
            label: "Clear goal",
            onClick: () => bridge.send("goal_clear", {}).catch(() => {}),
            children: renderIcon(closeIcon),
          },
        },
        goal.objective,
      ),
    host &&
      h(
        Chat.ComposerContextEnd,
        null,
        h(Chat.ComposerContextItem, null, host),
        h(Chat.ComposerConnection, {
          state: connected ? "connected" : "disconnected",
          label: recovering ? "Restoring session" : connected ? "Connected" : "Not connected",
        }),
      ),
  )
}

// Access, model and reasoning effort for the next message, as DuskMoon's
// composer settings menus. The server checks each choice (`chat.setting`),
// counts the change in `settings_revision` and pushes the new values in
// `metadata`; they apply to the next turn.
const SETTING_GROUPS = [
  { id: "access", label: "Access", settingIds: ["access"], appearance: "access", icon: renderIcon(shieldIcon) },
  { id: "model", label: "Model settings", settingIds: ["model", "effort"], nestedSettingIds: ["model"], appearance: "model" },
]

function Settings({ metadata, bridge, conversationId }) {
  const settings = (metadata.settings || []).filter((setting) => setting.id !== "mode")
  if (settings.length === 0) return null

  // A rejection keeps the shown value; transport failures surface as errors.
  async function onRequest(request) {
    const { requestId, scopeKey, settingId, value } = request
    try {
      const reply = await bridge.send("setting", { settingId, value })
      return { requestId, scopeKey, settingId, revision: reply.revision, outcome: "accepted", value: reply.value }
    } catch (error) {
      if (!error.response) throw error
      return { requestId, scopeKey, settingId, revision: request.expectedRevision, outcome: "rejected", message: error.message }
    }
  }

  return h(
    React.Fragment,
    null,
    h(ComposerSettings, {
      variant: "menu",
      groups: SETTING_GROUPS,
      scopeKey: conversationId,
      revision: metadata.settings_revision || 0,
      settings,
      onRequest,
      // The server pushes the acknowledged values in `metadata`.
      onAcknowledged: () => {},
    }),
    metadata.pending &&
      h("span", { "data-session-pending": true, className: "chat-composer-description" }, "Applies to your next message"),
  )
}

// The "+" Add menu of the Codex app: files and folders (inserted as paths, as
// the Codex TUI does), a session goal, plan mode, and plugins that are attached
// to the next message. Plugins come from the server (`chat.catalog`), which
// only accepts attachments from that list.
function AddMenu({ metadata, bridge, conversationId, onInsertPath, onAttach }) {
  const [catalog, setCatalog] = useState({ plugins: [] })
  const [notice, setNotice] = useState("")
  const base = `session-${conversationId}`.replace(/[^A-Za-z0-9_-]/g, "")
  const ids = { add: `${base}-add`, files: `${base}-files`, goal: `${base}-goal` }
  const anchor = `--${base}-add`

  async function refresh() {
    try {
      const reply = await bridge.send("catalog", {})
      setCatalog({ plugins: reply.plugins || [] })
    } catch (error) {
      setNotice(error.message)
    }
  }

  async function togglePlan(event) {
    event.currentTarget.closest("[popover]")?.hidePopover()
    try {
      await bridge.send("setting", { settingId: "mode", value: metadata.plan ? "default" : "plan" })
    } catch (error) {
      setNotice(error.message)
    }
  }

  const item = (key, icon, label, description, props) =>
    h(
      "button",
      { key, type: "button", className: "popover-menu-item", ...props },
      h("span", { className: "popover-menu-item-icon" }, renderIcon(icon)),
      h(
        "span",
        { className: "chat-composer-label" },
        label,
        description && h("span", { className: "chat-composer-description" }, description),
      ),
    )

  const attach = (event, attachment) => {
    event.currentTarget.closest("[popover]")?.hidePopover()
    onAttach(attachment)
  }

  return h(
    React.Fragment,
    null,
    h(
      "button",
      {
        type: "button",
        className: "btn btn-ghost btn-sm btn-circle",
        "aria-label": "Add files and more",
        title: "Add files and more",
        "data-session-add": true,
        popoverTarget: ids.add,
        style: { anchorName: anchor },
      },
      renderIcon(addIcon),
    ),
    h(
      "div",
      {
        id: ids.add,
        popover: "auto",
        role: "group",
        "aria-label": "Add files and more",
        className: "popover popover-menu chat-composer-menu session-add-menu",
        style: { positionAnchor: anchor },
        onToggle: (event) => event.newState === "open" && refresh(),
      },
      h("div", { className: "chat-composer-group" }, "Add"),
      item("files", attachmentIcon, "Files and folders", null, { popoverTarget: ids.files }),
      item("goal", goalIcon, "Goal", metadata.goal ? "Change the goal" : "Set a goal to keep pursuing", {
        popoverTarget: ids.goal,
      }),
      item("plan", planIcon, "Plan mode", metadata.plan ? "Turn plan mode off" : "Turn plan mode on", {
        "aria-pressed": !!metadata.plan,
        onClick: togglePlan,
      }),
      catalog.plugins.length > 0 && h("div", { className: "chat-composer-group" }, "Plugins"),
      ...catalog.plugins.map((plugin) =>
        item(plugin.path, plugIcon, plugin.name, plugin.description, {
          onClick: (event) => attach(event, { type: "mention", name: plugin.name, path: plugin.path }),
        }),
      ),
      notice && h("p", { role: "status", className: "chat-composer-menu-field text-error" }, notice),
    ),
    h(FilesPanel, { id: ids.files, anchor, bridge, onInsertPath }),
    h(GoalPanel, { id: ids.goal, anchor, bridge, goal: metadata.goal }),
  )
}

// Browse the Codex machine from the project folder; a file, or a folder's
// "Add", inserts its path into the message.
function FilesPanel({ id, anchor, bridge, onInsertPath }) {
  const [listing, setListing] = useState(null)
  const [notice, setNotice] = useState("")

  async function open(path) {
    setNotice("")
    try {
      setListing(await bridge.send("files", path ? { path } : {}))
    } catch (error) {
      setNotice(error.message)
    }
  }

  function insert(event, path) {
    event.currentTarget.closest("[popover]")?.hidePopover()
    onInsertPath(path)
  }

  return h(
    "div",
    {
      id,
      popover: "auto",
      role: "group",
      "aria-label": "Files and folders",
      className: "popover popover-menu chat-composer-menu session-files",
      style: { positionAnchor: anchor },
      onToggle: (event) => event.newState === "open" && open(listing?.path),
    },
    h(
      "div",
      { className: "chat-composer-menu-row" },
      h("span", { className: "chat-composer-description truncate", title: listing?.path }, listing?.path || "Loading…"),
      listing?.parent &&
        h(
          "button",
          {
            type: "button",
            className: "btn btn-ghost btn-xs btn-circle",
            "aria-label": "Parent folder",
            title: "Parent folder",
            onClick: () => open(listing.parent),
          },
          renderIcon(upIcon),
        ),
    ),
    ...(listing?.entries || []).map((entry) =>
      h(
        "div",
        { key: entry.path, className: "session-file-row" },
        h(
          "button",
          {
            type: "button",
            className: "popover-menu-item",
            title: entry.path,
            onClick: (event) => (entry.dir ? open(entry.path) : insert(event, entry.path)),
          },
          h("span", { className: "popover-menu-item-icon" }, renderIcon(entry.dir ? folderIcon : fileIcon)),
          h("span", { className: "chat-composer-label truncate" }, entry.name),
        ),
        entry.dir &&
          h(
            "button",
            {
              type: "button",
              className: "btn btn-ghost btn-xs",
              "aria-label": `Add ${entry.name}`,
              onClick: (event) => insert(event, entry.path),
            },
            "Add",
          ),
      ),
    ),
    listing && listing.entries.length === 0 && h("p", { className: "chat-composer-description chat-composer-menu-field" }, "Empty folder"),
    notice && h("p", { role: "status", className: "chat-composer-menu-field text-error" }, notice),
  )
}

// The goal Codex keeps pursuing in this session.
function GoalPanel({ id, anchor, bridge, goal }) {
  const [objective, setObjective] = useState(goal?.objective || "")
  const [notice, setNotice] = useState("")

  async function save(event) {
    event.preventDefault()
    const form = event.currentTarget
    setNotice("")
    try {
      await bridge.send("goal", { objective })
      form.closest("[popover]")?.hidePopover()
    } catch (error) {
      setNotice(error.message)
    }
  }

  return h(
    "div",
    {
      id,
      popover: "auto",
      role: "group",
      "aria-label": "Goal",
      className: "popover popover-menu chat-composer-menu session-goal",
      style: { positionAnchor: anchor },
      onToggle: (event) => event.newState === "open" && setObjective(goal?.objective || ""),
    },
    h("div", { className: "chat-composer-group" }, "Goal"),
    h(
      "form",
      { className: "chat-composer-menu-field flex flex-col gap-2", onSubmit: save },
      h("textarea", {
        className: "textarea textarea-sm w-full",
        rows: 3,
        value: objective,
        "aria-label": "Goal for Codex",
        placeholder: "What should Codex keep working towards?",
        onChange: (event) => setObjective(event.target.value),
      }),
      h(
        "div",
        { className: "flex justify-end gap-2" },
        h("button", { type: "submit", className: "btn btn-primary btn-sm", disabled: !objective.trim() }, "Set goal"),
      ),
    ),
    notice && h("p", { role: "status", className: "chat-composer-menu-field text-error" }, notice),
  )
}

// Plugins and skills attached to the next message.
function Attachments({ items, onRemove }) {
  if (items.length === 0) return null
  return h(
    "div",
    { className: "mx-4 flex flex-wrap gap-2 px-1 py-2", "data-session-attachments": true },
    ...items.map((item) =>
      h(
        "span",
        { key: item.path, className: "badge badge-outline gap-1" },
        renderIcon(item.type === "skill" ? bookIcon : plugIcon),
        item.name,
        h(
          "button",
          {
            type: "button",
            className: "btn btn-ghost btn-xs btn-circle",
            "aria-label": `Remove ${item.name}`,
            onClick: () => onRemove(item),
          },
          renderIcon(closeIcon),
        ),
      ),
    ),
  )
}

// Drafts survive a remount of the same conversation (for example a reconnect).
const drafts = new Map()

// Keep only the opaque receipt token across LiveView/SSH reconnects and reloads.
// An unanswered operation always retries with the same ID.
const receiptIds = new Map()
function receiptId(key) {
  if (receiptIds.has(key)) return receiptIds.get(key)
  let id
  try { id = sessionStorage.getItem(key) } catch {}
  if (!id) {
    const bytes = crypto.getRandomValues(new Uint8Array(16))
    bytes[6] = (bytes[6] & 0x0f) | 0x40
    bytes[8] = (bytes[8] & 0x3f) | 0x80
    const hex = Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("")
    id = [hex.slice(0,8), hex.slice(8,12), hex.slice(12,16), hex.slice(16,20), hex.slice(20)].join("-")
    try { sessionStorage.setItem(key, id) } catch {}
  }
  receiptIds.set(key, id)
  return id
}

async function promptReceiptKey(id, text) {
  const scope = `samgita:prompt:${id}`
  // On plain HTTP keep the opaque per-session token. A confirmed payload
  // conflict releases it for a fresh manual submission on those browsers.
  if (!crypto.subtle) return scope
  const bytes = new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text)))
  return `${scope}:${Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("")}`
}

function acknowledged(key) {
  receiptIds.delete(key)
  try { sessionStorage.removeItem(key) } catch {}
}

function Composer(props) {
  const id = props.state.conversationId
  const metadata = props.metadata || {}
  const [value, setValue] = useState(() => drafts.get(id) || "")
  const [attachments, setAttachments] = useState([])
  const [skills, setSkills] = useState(null)
  const [error, setError] = useState()
  const { submit, busy, notice } = useChatSubmission(props)

  function update(next) {
    drafts.set(id, next)
    setValue(next)
  }

  // As in the Codex TUI: a path with whitespace is quoted.
  function insertPath(path) {
    const text = /\s/.test(path) && !path.includes('"') ? `"${path}"` : path
    update(value && !/\s$/.test(value) ? `${value} ${text} ` : `${value}${text} `)
  }

  const attach = (item) =>
    setAttachments((current) => (current.some((a) => a.path === item.path) ? current : [...current, item]))

  // Skills are triggered as in Codex: `$` or `/` starts a word that names a
  // skill. They are loaded from the server once, on the first trigger.
  const trigger = /(^|\s)([/$])([^\s/$]*)$/.exec(value)
  const triggered = trigger !== null
  useEffect(() => {
    if (metadata.acp || !triggered || skills !== null) return
    setSkills([])
    props.bridge
      .send("catalog", {})
      .then((reply) => setSkills(reply.skills || []))
      .catch(() => setSkills([]))
  }, [triggered, skills, metadata.acp])
  const query = trigger ? trigger[3].toLowerCase() : null
  const completion = {
    label: "Skills",
    items:
      query === null
        ? []
        : (skills || [])
            .filter((skill) => skill.name.toLowerCase().includes(query))
            .slice(0, 8)
            .map((skill) => ({
              id: skill.path,
              label: skill.name,
              description: skill.description,
              group: "Skills",
            })),
    onSelect: (item, context) => {
      const skill = (skills || []).find((s) => s.path === item.id)
      if (!skill) return
      // Remove the typed `$name` / `/name` before the caret.
      const before = context.value.slice(0, context.selectionStart).replace(/[/$][^\s/$]*$/, "")
      update(before + context.value.slice(context.selectionEnd))
      attach({ type: "skill", name: skill.name, path: skill.path })
    },
  }

  return h(
    "div",
    { className: "flex flex-col" },
    h(Attachments, { items: attachments, onRemove: (item) => setAttachments((c) => c.filter((a) => a !== item)) }),
    h(
      Chat.Composer,
      {
        // The demo's look: borderless input, icon actions (one send/stop).
        compact: true,
        className: "chat-composer-ghost rounded-3xl",
        context: h(Context, { metadata, bridge: props.bridge }),
        value,
        onValueChange: update,
        completion: metadata.acp ? undefined : completion,
        // While Codex works the message joins the running turn (server: turn/steer).
        generating: props.active && (!metadata.acp || metadata.can_stop),
        canSubmit: props.canSubmit,
        busy,
        error: error || notice || undefined,
        minRows: 2,
        maxRows: 12,
        sendLabel: "Send",
        stopLabel: "Stop",
        textareaProps: {
          "aria-label": `Message to ${metadata.provider || "Codex"}`,
          placeholder: props.active ? (metadata.acp ? "Draft your next message" : "Add to what Codex is doing") : "Do anything",
        },
        onStop: async () => {
          const key = `samgita:stop:${id}:${metadata.generation}:${metadata.turn_id}`
          try {
            await props.bridge.send("stop", metadata.acp ? { generation: metadata.generation, turn_id: metadata.turn_id, command_id: receiptId(key) } : {})
            if (metadata.acp) acknowledged(key)
          } catch (e) { setError(e.message) }
        },
        onSubmit: async ({ value }) => {
          setError(undefined)
          let key
          try {
            if (metadata.acp) {
              key = await promptReceiptKey(id, value)
              await submit({ text: value, command_id: receiptId(key), generation: metadata.generation })
              acknowledged(key)
            } else {
              await submit({ text: value, attachments: attachments.map(({ type, path }) => ({ type, path })) })
            }
            drafts.delete(id)
            setAttachments([])
            return true
          } catch (error) {
            if (key && error.response?.code === "command_conflict") {
              acknowledged(key)
              setError("The host already recorded a different message with this ID. Review the transcript before sending this draft.")
            }
            // An ambiguous response retains the token and draft.
            return false
          }
        },
      },
      !metadata.acp && h(AddMenu, { metadata, bridge: props.bridge, conversationId: id, onInsertPath: insertPath, onAttach: attach }),
      h(Settings, { metadata, bridge: props.bridge, conversationId: id }),
    ),
  )
}

function ToolBody({ tool }) {
  const result = tool.result
  if (tool.kind === "diff")
    return h(Chat.ToolResult, null,
      h("code", { className: "block break-all" }, tool.path),
      h("pre", { className: "max-h-80 overflow-auto whitespace-pre-wrap", "aria-label": "File changes" },
        tool.old_text != null && h("del", { className: "block text-error" }, tool.old_text),
        tool.new_text != null && h("ins", { className: "block text-success" }, tool.new_text)))
  if (tool.kind === "tool" && tool.text)
    return h(Chat.ToolResult, null, h("pre", { className: "max-h-80 overflow-auto whitespace-pre-wrap" }, tool.text))
  if (tool.kind === "command")
    return h(
      Chat.ToolResult,
      null,
      result?.exit_code != null && h("p", null, `exit ${result.exit_code}`),
      result?.output && h("pre", { className: "max-h-80 overflow-auto whitespace-pre-wrap" }, result.output),
    )
  if (tool.kind === "file_change")
    return h(
      Chat.ToolResult,
      null,
      ...(tool.paths || []).map((path) => h("code", { key: path, className: "block break-all" }, path)),
    )
  return null
}

function Work({ tools }) {
  return h(
    Chat.Work,
    null,
    h(Chat.WorkSummary, null, tools.length === 1 ? "Worked · 1 step" : `Worked · ${tools.length} steps`),
    h(
      Chat.WorkBody,
      null,
      ...tools.map((tool) =>
        tool.kind === "reasoning" || tool.kind === "plan"
          ? h(
              Chat.Reasoning,
              { key: tool.id },
              h("summary", null, tool.name),
              h(Markdown, { markdown: tool.text || "" }),
            )
          : h(
              Chat.Tool,
              { key: tool.id, status: tool.status },
              h(Chat.ToolHeader, null, tool.name, h(Chat.ToolStatus, null, tool.status)),
              h(ToolBody, { tool }),
            ),
      ),
    ),
  )
}

// Codex asks before running a command or changing files. The decision is the
// server's (`chat.decide`); the request stays until Codex closes it.
const DECISIONS = [
  { id: "accept", label: "Approve", tone: "primary" },
  { id: "acceptForSession", label: "Approve for this session" },
  { id: "decline", label: "Decline", tone: "danger" },
]

function Request({ request, bridge }) {
  const [pending, setPending] = useState(false)
  const [notice, setNotice] = useState("")

  async function decide(decision) {
    setPending(true)
    setNotice("")
    try {
      if (request.options) {
        const key = `samgita:decision:${request.key}`
        await bridge.send("decide", { request_id: request.request_id, decision_id: request.decision_id, decision, generation: request.generation, command_id: receiptId(key) })
        acknowledged(key)
      } else {
        await bridge.send("decide", { key: request.key, decision })
      }
    } catch (error) {
      setNotice(error.message)
      setPending(false)
    }
  }

  return h(
    Chat.Request,
    {
      id: `request-${request.key}`,
      title: request.title,
      state: request.answerable ? "pending" : "answer-elsewhere",
      pending,
      actions: request.answerable
        ? (request.options || DECISIONS).map((decision) => ({ ...decision, onSelect: () => decide(decision.id) }))
        : [],
      explanation: request.answerable
        ? notice && h("p", { role: "alert", className: "text-error" }, notice)
        : h("p", null, request.options ? "Decisions are unavailable for this instance." : "Answer this request in a Codex app; Samgita cannot answer it yet."),
    },
    request.command && h("code", { className: "block whitespace-pre-wrap break-all" }, request.command),
    request.reason && h("p", null, request.reason),
    !request.answerable && h("p", null, request.method),
  )
}

function Message({ message, targetId, timeline, bridge }) {
  const streaming = message.status === "streaming"

  if (message.role !== "assistant")
    return h(
      Chat,
      { id: targetId, role: "article", placement: "end", "data-message-id": message.id },
      h(Chat.Header, null, message.author || "You"),
      h(
        Chat.Bubble,
        { collapsible: true },
        h(Markdown, { markdown: message.content || "", className: "chat-bubble-content" }),
      ),
    )

  const tools = message.tools || []
  return h(
    Chat.Agent,
    { id: targetId, timeline, role: "article", "data-message-id": message.id },
    h(Chat.Header, null, message.author || "Codex"),
    tools.length > 0 && h(Work, { tools }),
    ...(message.requests || []).map((request) => h(Request, { key: request.key, request, bridge })),
    message.content
      ? h(Chat.Content, { streaming }, h(Markdown, { markdown: message.content }))
      : streaming && h(Chat.Typing, { "aria-label": `${message.author || "Codex"} is working` }),
  )
}

// TODO(upstream): duskmoon-dev/duskmoon-web#17 Verify the built-in scroll icons after upgrading.
export const SessionChat = createDuskmoonReactChat({ Composer, renderMessage: Message })
