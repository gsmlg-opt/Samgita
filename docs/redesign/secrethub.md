# SecretHub for Samgita and its pilot services

The three services use the Elixir package `secrethub_sdk` (locked to
`1.0.0-rc.43`). The SDK reads through the local SecretHub Agent. Start the
Agent on each service host with its own read grants. Set
`SECRET_HUB_AGENT_SOCKET_PATH` if its socket differs from
`/var/run/secrethub/agent.sock`. A remote Core URL is not a socket path.
Keep the socket and publisher secrets outside the model and test environments.

The examples below contain only metadata. Create independent values in
SecretHub, replace sample IDs, and serialize the JSON maps as environment
variables for the indicated service. A text secret uses field `value`.
For structured secrets use the exact field name. An optional integer
`version` in a JSON reference pins the current secret version. An omitted
version follows the current value at each lookup. Changing references
requires restarting the service. SDK calls use a 2500 ms timeout.
Unavailable, missing or mismatched managed values fail closed. No value is
copied into the event, test report or generated plan.

## Samgita

Set `SAMGITA_SECRETHUB_REFS` on Samgita. Supply only the groups in use.

```json
{
  "api_keys": {
    "operator": {"path":"samgita.operator","field":"value"}
  },
  "github_secrets": {
    "app-key-v1": {"path":"samgita.github.app","field":"private_key"},
    "hook-v1": {"path":"samgita.github.webhook","field":"value"}
  },
  "event_credentials": {
    "synapsis-events": {"path":"samgita.synapsis.events","field":"value"}
  },
  "agent_credentials": {
    "00000000-0000-4000-8000-000000000021": {"path":"samgita.synapsis.api","field":"value"}
  },
  "codex_host_secrets": {
    "codex-local": {"path":"samgita.codex.host","field":"token"}
  }
}
```

- Settings → SecretHub lists configured groups and counts without reading secret
  data. It does not establish Agent connectivity.
- `api_keys` backs the operator API's existing `x-api-key` check. A nonempty
  group satisfies the production startup requirement. If any entry is
  unavailable the API returns 503. Keep the active key set small.
- Match the GitHub connection's `private_key_ref` and `webhook_secret_ref`
  to the aliases above. The App remains read-only. The manual console PAT is
  separate. For an optional server-initiated connection, match the event
  credential alias to the registered destination. Leave optional groups out
  when using only inbound WebSockets.
- For a conventional agent API credential, key `agent_credentials` by that
  Samgita agent's UUID. Use Agents → Credentials → Register credential, or
  supply `provider=secrethub` in the existing registration command without a
  credential value. Only the registered digest is retained. Rotation requires
  registering the new digest and retiring the old record. The service also
  checks the configured value on authentication. Choose independent random
  tokens of 32–4096 bytes. Do not put inbound device identities in this map.
- An entire managed alias group supersedes its legacy environment map.
  Conventional agent entries are managed per UUID. Leave groups unset for
  existing installations. Remove obsolete plaintext settings during migration.
  Local browser access controls, Agent pairing and revocation, project roles,
  lease proofs and operator decisions remain in force. The SDK supplies
  service credentials and does not implement a browser SSO flow.

## Synapsis

Set `SYNAPSIS_SECRETHUB_REFS`. The Samgita base URL must match exactly,
without a trailing slash. Use local configuration IDs for both `devices`
and `sigma`. These are different from the server's agent UUIDs.

```json
{
  "base_url":"https://samgita.example.invalid",
  "devices":{
    "agent:manager-config-id":{"path":"samgita.manager.device","field":"value"},
    "local_agent:sigma-config-id":{"path":"samgita.worker.device","field":"value"}
  },
  "sigma":{
    "sigma-config-id":{
      "url":"ws://127.0.0.1:4580/app-server",
      "ref":{"path":"samgita.sigma.protocol","field":"value"}
    }
  },
  "github":{"path":"samgita.worker.publisher","field":"token"}
}
```

Use a distinct random 32–4096 byte device token for each identity. Select the
manager and worker in Synapsis, then complete the existing Samgita device
pairing for each. Managed devices do not generate a local token. Rotate a
device during a maintenance window, revoke the old binding, reconnect and
confirm the new pairing. Preserve an existing binding by provisioning the
same token in SecretHub before switching. All devices and Sigma endpoints in
managed groups need matching references. A changed URL fails the lookup.

Optional server-initiated mode also accepts top-level `app_server_token`
and `agent_credential` references. Match these respectively to the
`samgita.synapsis.events` and `samgita.synapsis.api` paths above. Synapsis
displays managed values by provider and hides local rotation controls.
The pilot publisher always uses its separate GitHub credential. Limit it to
the chosen repository with only the contents and pull request access needed
to publish the task branch and PR. The publisher must never use an operator PAT.

## Sigma

Set `SIGMA_PROTOCOL_TOKEN_SECRET=samgita.sigma.protocol#value`. The path
and field must match the Synapsis Sigma reference. This supersedes the old
protocol token for new handshakes. Reconnect after rotation. The protocol
and thread IDs remain unchanged. Register the checkout path on the Sigma
host before enabling the pilot.

See the [issue pilot](issue-pilots.md) for repository policy and recovery.
