# CLI workspace host

`samgita_cli_host` is an experimental OTP release for the machine that owns a checkout. It starts an ACP process per interactive session. Install each selected vendor CLI or adapter on that machine. The platform keeps the project binding and session index. The host keeps the child process, pending requests, bounded display state and durable command receipts. No PostgreSQL or Phoenix service is required on the workspace machine.

## Install on the workspace machine

Use a release built for the host's OS and architecture. To build from source on Linux or macOS with Elixir 1.18+, OTP 28, Hex and rebar3, run the following in `apps/samgita_cli_host`. The host uses erlexec's native helper. A local native build requires its C++ toolchain if a platform binary is unavailable.

```sh
mix deps.get --only prod
MIX_ENV=prod mix release
```

Copy the entire `_build/prod/rel/samgita_cli_host` directory to the installation path. The runtime needs Python 3, `id` and `realpath` on its PATH. The release includes `bin/samgita-cli-proxy` for OpenSSH. Run one service under the workspace owner's ordinary OS user. Its journal lock excludes another daemon using the same data directory, including through another socket path.

Register the Host and its Provider instance in Samgita Settings. Copy the **instance UUID** and account version into the host's JSON configuration. Use absolute paths. Create the configuration home for each account in advance. Create a private parent for the socket and state directory, owned by the service user with mode 0700. The state directory may be created by the host. Supply the configuration through `SAMGITA_CLI_HOST_CONFIG`.

```json
{
  "socket": "/home/dev/.local/state/samgita/host.sock",
  "state_dir": "/home/dev/.local/state/samgita/journal",
  "roots": ["/home/dev/work"],
  "instances": {
    "8fe0d731-73c1-4d2c-927a-61a3fc79d30e": {
      "profile": "antigravity",
      "enabled": true,
      "max_sessions": 2,
      "account_version": "dev-v1",
      "executable": "/home/dev/.local/bin/agy",
      "config_dir": "/home/dev/.local/share/agy-dev",
      "environment": {"PATH": "/home/dev/.local/bin:/usr/bin:/bin"},
      "credential_env": {},
      "mcp_servers": {
        "backplane": {
          "type": "http",
          "url": "https://backplane.example/mcp",
          "headers": [{"name": "Authorization", "value_env": "BACKPLANE_DEV_AUTH_V1"}]
        }
      }
    }
  }
}
```

A workspace can select `backplane` by ID. The host resolves each header from its service environment only when building a native MCP descriptor. Set the complete header value in the referenced variable. Keep secret values out of JSON and unit files. For CLI credentials, `credential_env` maps a CLI variable name to its versioned service environment variable name. Each CLI receives its configured environment plus instance-specific `HOME`, `XDG_CONFIG_HOME` and `CLAUDE_CONFIG_DIR`. For an adapter launched with a Node shebang include the Node executable's directory in the instance PATH. Use distinct canonical config directories for all instances, including two identical profiles. The account version and credential references identify an immutable account configuration. Register a new instance/version on account changes.

The three preset names are `antigravity`, `claude-code` and `grok-build`. The executable for Claude is the pinned `claude-agent-acp` adapter. `environment.CLAUDE_CODE_EXECUTABLE` may select its Claude CLI. For Grok choose `"grok_entrypoint": "agent stdio"` or `"grok_entrypoint": "acp"` during configuration, then probe that entrypoint. For agy the host adds `--process-per-session` when the project selects MCP servers. Set `allow_decisions` to false on a preset to cancel native permission requests without offering approval. A project requiring a sandbox or verified policy can only select a host reporting that policy. This host reports an empty verified-policy list.

The host release starts without Erlang distribution. Its private Unix socket is the only service endpoint. Stop or restart it through the service manager.

## Start the service

Starting with 0.6.1, the release launcher supplies `SHELL=/bin/sh` when the service manager omits `SHELL`. The erlexec process helper needs this variable during startup. A service unit can use the default or set its own shell path.

For a systemd user service, place the following in `~/.config/systemd/user/samgita-cli-host.service`. On NixOS set PATH to the actual user/system tool locations. Optional credential variables can be supplied via a private environment file owned by the service user.

```ini
[Unit]
Description=Samgita CLI workspace host

[Service]
ExecStart=%h/.local/lib/samgita-cli-host/bin/samgita_cli_host start
Environment=SAMGITA_CLI_HOST_CONFIG=%h/.config/samgita/cli-host.json
Environment=PATH=/run/current-system/sw/bin:/usr/bin:/bin
UMask=0077
Restart=on-failure

[Install]
WantedBy=default.target
```

Run `systemctl --user daemon-reload` and `systemctl --user enable --now samgita-cli-host`. Inspect startup with `journalctl --user -u samgita-cli-host -n 30`.

On macOS, use a platform-native release and absolute macOS paths throughout the JSON. Save a LaunchAgent at `~/Library/LaunchAgents/net.gsmlg.samgita-cli-host.plist`, replacing the example home and PATH with the user's locations.

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>net.gsmlg.samgita-cli-host</string>
  <key>ProgramArguments</key><array>
    <string>/Users/dev/.local/lib/samgita-cli-host/bin/samgita_cli_host</string>
    <string>start</string>
  </array>
  <key>EnvironmentVariables</key><dict>
    <key>SAMGITA_CLI_HOST_CONFIG</key><string>/Users/dev/.config/samgita/cli-host.json</string>
    <key>PATH</key><string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin</string>
  </dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
</dict></plist>
```

Load with `launchctl bootstrap "gui/$(id -u)" ~/Library/LaunchAgents/net.gsmlg.samgita-cli-host.plist`. Inspect with `launchctl print "gui/$(id -u)/net.gsmlg.samgita-cli-host"`. The release restart fixture exercises Linux. A macOS launch remains a separate runtime check.

## Connect and diagnose

For a co-located platform, select the local Unix transport and the exact socket path. For SSH configure an OpenSSH alias on the platform host with its identity file and verified known-hosts entry. Register that alias, the socket's absolute path and the remote absolute path to `bin/samgita-cli-proxy`. The platform invokes SSH without a TTY in batch mode with strict host key checking. Ensure Python 3 is available to the remote noninteractive SSH account. Each connection forwards correlated newline-delimited requests and replies. Disconnecting the proxy releases only the socket.

Select Probe in Settings to initialize a disposable CLI without starting a turn. The reported binary version is the ACP peer's own `agentInfo.version`. Login state stays unknown unless established, and a protocol handshake alone leaves model usability unverified. The standalone probe uses the same wire protocol.

```sh
printf '%s\n' '{"v":1,"capability":"cli_sessions.v1","id":"diag","method":"probe","params":{"instance_id":"8fe0d731-73c1-4d2c-927a-61a3fc79d30e","profile":"antigravity","account_version":"dev-v1"}}' |
  /home/dev/.local/lib/samgita-cli-host/bin/samgita-cli-proxy /home/dev/.local/state/samgita/host.sock
```

`instance_at_capacity` means all slots in this instance have live CLI processes. Explicitly close an idle session to free a slot. `invalid_binding` / `binding_changed` indicate a mismatched instance, account version, profile, checkout or changed immutable preset. Keep the original mapping available to recover old sessions. A `history_unavailable` result means the host cannot reconstruct that session with the current instance.

## History, restarts and rollback

The per-session writer syncs a possibly-sent receipt to disk before sending a prompt. The receipt uses the stable command ID and payload digest. Duplicate submissions return the original outcome, and conflicting content is rejected. A terminal receipt is archived after its outcome has been synced with the session's resume checkpoint. Back up the private journal and native CLI account directories together.

A sync returns a complete bounded snapshot, the process generation, cursor and pending requests. A gap reports an obsolete or uncovered cursor or truncation. The host retains up to 256 display items and 384 KiB for the visible history, with long fields clipped to the most recent 32 KiB. The CLI owns longer native history. After a host restart, attach reads the existing record. Explicit Recover first tries native load. For a resume-only peer it reuses a bounded checkpoint saved at a verified turn boundary. A possibly-sent receipt still needs operator reconciliation. Reconcile acknowledges that receipt and does not repeat the prompt. While a receipt is unresolved the user cannot submit more work to that session.

To roll back, stop opening new sessions, finish or reconcile outstanding turns, disable the platform's new entry point and stop the host service. Preserve its journal, native account directories and added platform tables/mappings, including possibly-sent receipts, across rollback. The legacy Codex routes use their existing driver and host configuration.

## Ordinary host checks

Run from `apps/samgita_cli_host` on an isolated development host.

```sh
mix compile --warnings-as-errors
mix test test/host_functional_test.exs
MIX_ENV=prod mix release --overwrite
python3 -B test/host_release_restart.py _build/prod/rel/samgita_cli_host
```

The socket fixture covers a per-request disconnect, a frozen stdio writer killed after recording intent, repeated commands, bounded replay, a final in-flight update on cancel and explicit recovery. Before publication the Release workflow exercises the built Linux host with `SHELL` unset. The release fixture checks exclusive journal ownership, kills a disposable host process during a turn, starts a fresh release against its journal and reattaches through the shipped proxy. It recovers the native history and reconciles the interrupted command before sending the next turn. Both fixtures use an account-free Python ACP peer.
