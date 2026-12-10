# Interactive CLI sessions

Open **Settings → Hosts** to register the host's private socket or its SSH
alias and remote proxy. Register an instance with the same UUID, profile and
account configuration version as the host preset. Enable and probe it. The
probe shows the observed protocol, version and capabilities.

Open a persistent project from **Hub Projects**, associate its repository, and
use **Bind workspace** to select the checkout on the host and the instances
available there. Select the repository, workspace and instance in **New
session**. The resulting `/sessions/:id` link reattaches to that session.
Codex workspace browsing at `/projects` and existing Codex session links
continue to use the native app-server driver.

The platform stores the project binding and native session index. The host
supervises one CLI writer for that binding and keeps the command journal.
Refresh and reconnect read the host's bounded snapshot. After a CLI or host
exit, use **Restore native session** when offered. An uncertain command stays
unresolved until an operator inspects its history and workspace and
acknowledges the result. **Release CLI process** frees an idle slot.
Interactive sessions do not create Tasks or Attempts.

Use the [host setup and rollback guide](host.md) for systemd, LaunchAgent,
instance environment, SSH and HTTP MCP configuration. The [ACP driver
qualification](acp.md) records the library decision, vendor executables, their
versions and the limits of each handshake.

## Functional qualification for 0.6.0

Linux Chromium exercised Settings registration, instance probing, checkout and
instance selection, starting a session, two prompts, streamed text and a file
diff against a real standalone host running a scripted ACP process. Refreshing
the browser and restarting the platform while the second turn was running
preserved its session and command. Stop delivered its final in-flight text.
The session page fit a 390-pixel viewport. A separate host release exercise
killed the host, restored the original native session, reconciled the pending
receipt and completed a new turn.

Use an explicitly named disposable PostgreSQL database matching
`samgita_redesign_*_test`. Run the following scoped checks from the root.
Location filters must be run separately from whole test files because the
filters apply to all selected files in an umbrella application.

```sh
mix compile --warnings-as-errors
mix assets.build
mix test apps/samgita/test/samgita/cli_providers_functional_test.exs apps/samgita_web/test/samgita_web/live/cli_sessions_functional_test.exs
mix test apps/samgita/test/samgita/codex_hosts_ssh_test.exs:323
mix test apps/samgita_web/test/samgita_web/live/sessions_live_test.exs:202:265:320:372:419:468:645:720:804 apps/samgita_web/test/samgita_web/live/sessions_items_test.exs:5
SAMGITA_CLI_PROVIDERS_ENABLED=false mix test apps/samgita_web/test/samgita_web/live/sessions_live_test.exs:804
(cd apps/samgita_protocol && mix test test/cli_sessions_test.exs)
(cd apps/samgita_cli_host && mix test --no-start test/acp_functional_test.exs)
(cd apps/samgita_cli_host && mix test test/host_functional_test.exs)
(cd apps/samgita_cli_host && MIX_ENV=prod mix release --overwrite && python3 -B test/host_release_restart.py _build/prod/rel/samgita_cli_host)
python3 -B -m unittest discover -s scripts -p test_release.py
```

The platform's Ubuntu 26.04 release target provides glibc 2.43. Local asset
verification on NixOS with glibc 2.42 used the locked Vize source build with
Rust 1.99.1 (`VIZE_EX_BUILD=true mix deps.compile duskmoon_vize --force`).

All three vendors passed ACP v1 initialization in empty account directories.
Real model turns, vendor edits and authenticated history remain pending a
dedicated test account and quota. The local transport and shipped proxy were
exercised with a fixture. Remote vendor SSH interruptions and macOS service
startup remain pending. Approval, account/permission isolation and security
tests remain unrun under the repository's verification restrictions.

For rollback, finish or reconcile open turns, disable the new entries with
`SAMGITA_CLI_PROVIDERS_ENABLED=false` and restart the platform. Stop the host
service when its work has finished. Retain the additive tables, native account
directories and journal when reverting to the prior platform version.
