// If you want to use Phoenix channels, run `mix help phx.gen.channel`
// to get started and then uncomment the line below.
// import "./user_socket.js"

// Include phoenix_html to handle method=PUT/DELETE in forms and buttons.
import "phoenix_html"
// Establish Phoenix Socket and LiveView configuration.
import { Socket } from "phoenix"
import { LiveSocket } from "phoenix_live_view"
import topbar from "topbar"

// DuskMoon native theme and popover hooks.
import { ThemeSwitcher, DuskmoonPopover } from "duskmoon_phoenix/hooks"
// DuskMoon React chat for Codex sessions (`dm_react_chat hook="SessionChat"`).
import { SessionChat } from "./session_chat.js"
import { GitHubPAT } from "./github_pat"
import { GitHubClipboard } from "./github_clipboard"
import { GitHubMergeDialog } from "./github_merge_dialog"
import { RecordGrid } from "./record_grid.js"

// Extend Window interface for custom properties
declare global {
  interface Window {
    liveSocket: LiveSocket
    liveReloader?: LiveReloader
  }
}

interface LiveReloader {
  enableServerLogs(): void
  disableServerLogs(): void
  openEditorAtCaller(target: EventTarget | null): void
  openEditorAtDef(target: EventTarget | null): void
}

interface LiveReloadAttachedEvent extends CustomEvent {
  detail: LiveReloader
}

const csrfToken = document
  .querySelector<HTMLMetaElement>("meta[name='csrf-token']")
  ?.getAttribute("content")

if (!csrfToken) {
  throw new Error("CSRF token not found in meta tags")
}

const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  params: { _csrf_token: csrfToken },
  hooks: { ThemeSwitcher, DuskmoonPopover, SessionChat, GitHubPAT, GitHubClipboard, GitHubMergeDialog, RecordGrid },
})

// Show progress bar on live navigation and form submits
topbar.config({ barColors: { 0: "#29d" }, shadowColor: "rgba(0, 0, 0, .3)" })
window.addEventListener("phx:page-loading-start", () => topbar.show(300))
window.addEventListener("phx:page-loading-stop", () => topbar.hide())

// connect if there are any LiveViews on the page
liveSocket.connect()

// expose liveSocket on window for web console debug logs and latency simulation:
// >> liveSocket.enableDebug()
// >> liveSocket.enableLatencySim(1000)  // enabled for duration of browser session
// >> liveSocket.disableLatencySim()
window.liveSocket = liveSocket

// The lines below enable quality of life phoenix_live_reload
// development features:
//
//     1. stream server logs to the browser console
//     2. click on elements to jump to their definitions in your code editor
//
if (process.env.NODE_ENV === "development") {
  window.addEventListener("phx:live_reload:attached", ((event: LiveReloadAttachedEvent) => {
    const reloader = event.detail

    // Enable server log streaming to client.
    // Disable with reloader.disableServerLogs()
    reloader.enableServerLogs()

    // Open configured PLUG_EDITOR at file:line of the clicked element's HEEx component
    //
    //   * click with "c" key pressed to open at caller location
    //   * click with "d" key pressed to open at function component definition location
    let keyDown: string | null = null

    window.addEventListener("keydown", (e: KeyboardEvent) => {
      keyDown = e.key
    })

    window.addEventListener("keyup", () => {
      keyDown = null
    })

    window.addEventListener(
      "click",
      (e: MouseEvent) => {
        if (keyDown === "c") {
          e.preventDefault()
          e.stopImmediatePropagation()
          reloader.openEditorAtCaller(e.target)
        } else if (keyDown === "d") {
          e.preventDefault()
          e.stopImmediatePropagation()
          reloader.openEditorAtDef(e.target)
        }
      },
      true
    )

    window.liveReloader = reloader
  }) as EventListener)
}
