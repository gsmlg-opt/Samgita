This pre-1.0 release is experimental and intended for testing. All first-party
apps, the four reusable Hex packages, the platform and CLI host archives, and the Docker image
share one release version. Package versions are independent of the Codex
app-server release and of the neutral wire schema version.

Samgita 0.6.5 uses DuskMoon Web 2.8.0 throughout the operator UI. Goal now
shows a target and Plan mode a lightbulb, both in the Add menu and above
the composer. Jump to latest and Stick to bottom use the same DuskMoon
icon set. The platform and standalone WebSocket transport also use Gaoxy
0.16.9.

Samgita 0.6.4 adds a version badge with build details in the app bar. The
Agents list and GitHub repository overview now support paging and in-place
refresh. LiveView and the chat composer switched to DuskMoon Web 2.7.3 icons.

Samgita 0.6.4 also updates Plug to 1.21.0, DuskMoon Bundler to 10.1.18 and the CLI
host's erlexec dependency to 2.7.0. Markdown rendering uses MDEx 0.16 with
its native parser.

Samgita 0.6.1 fixes CLI host startup under service managers that omit `SHELL`.
The host launcher supplies `/bin/sh` for erlexec in that environment. Before
publication the Release workflow starts the built Linux host with `SHELL` unset,
interrupts a fixture turn, then verifies proxy reconnection, native history
recovery and command receipt reconciliation after restart.

Samgita 0.6.0 adds interactive provider sessions. Register an instance in
Settings → Hosts, bind a repository checkout on its host in the project page,
and open the session by its platform UUID. The separately installed
`samgita_cli_host` release owns the CLI process and command receipts. Existing
Codex session links continue to use the native app-server driver.

Initialize-only probes on Linux negotiated ACP v1 with Antigravity 1.5.28,
Grok Build 2.0.15 and Claude Agent ACP 0.115.0 (bundled Claude Code 2.1.333).
Model-backed turns, real account and approval flows, vendor file edits, live
SSH interruption and macOS startup remain unqualified. Functional coverage
uses an account-free ACP process and disposable checkouts. See the host
installation and per-provider evidence in
[`docs/cli-providers`](https://github.com/gsmlg-opt/Samgita/tree/v0.6.0/docs/cli-providers).
For rollback, finish or reconcile active turns, set
`SAMGITA_CLI_PROVIDERS_ENABLED=false` and restart the platform. Retain the new
tables, host journal and native account directories.

Samgita 0.5.2 fixes two ways a Codex host could fail to show its projects.
Compatible sessions now accept projects that omit the former `position` field.
SSH hosts get up to 30 seconds to finish their login shell and proxy handshake,
so a slow login can complete and return the host's project list.

Samgita 0.5.1 adds a GitHub console. In Settings → GitHub, save one
encrypted personal access token (PAT) and select individual repositories or
whole organizations. The console lists open Issue and PR counts by repository.
Pages read from PostgreSQL. Styx syncs open items every 15 minutes and when
an operator clicks Sync. It clears closed and merged items from the cache
every 15 days. The repository directory has its own refresh control.

The cross-repository and repository tables share GitHub label colors and
action icons. Closing an Issue or PR requires confirmation. Issues can be
reopened. PRs have a separate review action and one Merge button that prompts
the operator to choose a merge commit or rebase against the displayed revision.
Each repository shows its 20 most recent workflow runs, refreshes every 10
seconds while active runs are visible, and offers manual refresh at any time.

Samgita 0.5.0 upgrades the operator UI to Duskmoon Web 2.0.0-rc.3. The
`duskmoon_phoenix` Hex and npm packages use the same version as Duskmoon Core
CSS and the React Chat components. Focused checks covered the Dashboard,
Appearance settings and synthetic Codex session controls. In Chrome, Moonlight
persisted across a reload after selecting it in Appearance.

Samgita 0.4.5 distinguished recoverable inbound WebSocket closure from device
rejection. A client can reconnect with its saved token after an ingress restart
(`1012`) or connection expiry (`1013`). A superseded socket receives `4001`
so it can stop retrying while the newer connection stays active. Policy
rejection retains `1008`. See `docs/redesign/integrations/synapsis.md` for the
client contract. Reconnect leaves any uncertain event delivery to status
reconciliation. The focused loopback checks exercised restart, expiration,
replacement and event timeout over a real WebSocket.

Agent-initiated WebSockets at `/app-server` were introduced in 0.4.4. A new device
waits for operator confirmation in Samgita, then uses its automatically saved
token to restore the same Agent identity after reconnect or restart. Samgita
stores only the digest. Native event delivery and status queries share that
socket; reconnect does not replay execution or transfer an Attempt. Each Agent
uses its own connection. Actual Synapsis client adaptation remains separate.

The reusable protocol includes optional `sessions.list.v1` with read-only
`thread/list`, pagination and metadata filtering. Existing `sessions.v1` hosts
retain their method set. The WebSocket client adds configurable Ping keepalive
(20 seconds by default), owner disconnect notifications, and bounded cleanup
that acknowledges queued deliveries before confirming transport termination.

The 0.4.4 reviewed functional checks passed for thread listing, lifecycle,
fragmented control traffic, ordinary outbound event delivery and the inbound
delivery/read-only UI. The generated schema and outside-consumer checks passed.
Device confirmation, authentication, authorization and approval tests remain
unrun under the verification restriction; those gates are not qualified.

The runtime image retains the OpenSSH client. Deployments provide SSH
configuration, identity and known-hosts records externally; credentials are not
bundled in the image. The local transport still sees the container filesystem.

The release builds every archive, compiles the extracted Hex packages in an
outside consumer, runs the reviewed release-helper functional tests, and builds
the application and container before publication. The separate host restart
check uses a disposable Unix socket, journal and account-free ACP peer.

Known limits remain open:

- Codex is not pinned. The Codex adapter follows the latest Codex release through
  a refreshed schema snapshot, so there is no full-compatibility target. The
  retired `rust-v0.163.0` compatibility records are historical evidence only.
  Live Codex, Sigma and Synapsis conformance is not established.
- Functional checks of the operator PAT console used simulated GitHub responses.
  Live GitHub App conformance, release observation and App permission changes
  remain open. The GitHub App integration continues to operate read-only.
- A11, the confidentiality of the platform's raw telemetry, is unresolved. The
  last minimum runtime Dialyzer check reported ten diagnostics. This prerelease
  does not claim aggregate acceptance passes.
- Security and permission tests, audits and mixed broad suites have not been
  run, because of the current verification restriction. Deployment inventory,
  exclusion of legacy writers, a full memory and backup rehearsal, and
  production cutover remain open. This release does not establish production
  readiness, a production migration or a deployment.

The complete evidence ledger and the open blockers remain in the source
repository under `docs/redesign/` and `docs/codex-app-server/`. Stable releases
(1.0 and above) keep the full publication gates.
