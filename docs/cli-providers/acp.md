# ACP v1 driver and provider qualification

The workspace host runs one native CLI process for each live session. Its ACP client sends and receives LF-delimited JSON-RPC 2.0 objects on stdio. The server advertises the client's implemented core permission callback through the v1 contract. Client filesystem and terminal extensions are absent from initialize capabilities. Tools which require either extension are unavailable. HTTP MCP descriptors come from the host's configured servers and require the agent's `mcpCapabilities.http`.

## Library decision

A standalone experiment used ExMCP.ACP.Client 1.8.2 with the same Python peer used for driver tests. With the listener held until a prompt ended, 96 contiguous updates produced 32 updates and a coalesced notice for the 64 dropped updates. The original prompt returned `end_turn`. Child stderr appeared on the calling process's stderr. The library can report listener loss, but the client would have to reconstruct the missing diffs and tool items. The release also unconditionally depends on Mint, Mint WebSocket, Plug and Cowboy. Samgita reserves Mint for its independent test oracle. The other reviewed client, `agent_client_protocol` 0.1.0, reads each complete line with `IO.read(device, :line)` before handing it to its connection process, with no inbound frame bound.

The host therefore uses OTP's JSON codec and [`erlexec`](../../apps/samgita_cli_host/mix.lock) for a small ACP v1 adapter. The operating-system child receives an argv list, a cleared environment plus the preset's selected variables, a private process group, and a separate discarded stderr. Unknown reverse methods receive a JSON-RPC method error. A blocked or long-running prompt leaves the driver free to handle cancellation and reverse requests. Prompt completion comes from its correlated terminal response. The original CLI continues to run while a socket subscriber is absent.

Frames are limited to 1 MiB. Local mailbox pressure between CLI and host causes an explicit interruption eligible for history recovery. The host separately bounds its retained items and replay window for disconnected browsers. A loaded native history starts a new projection. Resume-only recovery needs a trusted checkpoint and retains its history. Display item IDs include the driver generation, and tool/diff IDs also include the turn.

Run the candidate experiment with the repository path supplied from outside a Mix project. The fixture has no account, network or model dependencies. Installing the candidate requires Hex network access the first time.

```sh
elixir /path/to/Samgita/apps/samgita_cli_host/test/fixtures/ex_mcp_queue.exs
cd /path/to/Samgita/apps/samgita_cli_host
mix deps.get
mix test --no-start test/acp_functional_test.exs
```

## Linux x86_64 native probes, 2026-12-11

Each probe used a scratch workspace, an empty HOME and a vendor binary outside the platform image. The driver requested protocol version 1 and did not call a model. Each handshake advertised load, resume and HTTP MCP. Prompt/cancel are ACP v1 base operations; permission prompts depend on native policy and actual tool use. The probes did not establish login state.

| Profile | Executable and result | Operator configuration |
| --- | --- | --- |
| Antigravity | `agy --version` and the initialize response both returned `1.5.28`. `agy acp` reported `Antigravity ACP Server`. | The binary came from the Google installer manifest for Linux amd64. Select `agy acp --process-per-session` when passing HTTP MCP descriptors. |
| Grok Build | Stable unified `grok --version` returned `2.0.15 (f5c6f2a85b5a, public 1.0.106)`. Both `grok agent stdio` and `grok acp` completed initialize. Neither supplied agentInfo. The diagnostic probe obtained `2.0.15` through the bounded `--version` query. | Save the tested entrypoint in the preset. The default is `agent stdio`. A running or uncertain command always stays on its original instance. |
| Claude Code | The pinned `@agentclientprotocol/claude-agent-acp@0.115.0` npm adapter reported version `0.115.0` over ACP. Its bundled SDK executable reported Claude Code `2.1.333`. A separately installed `claude` reported `2.1.327`. | Use the pinned adapter with the bundled binary and `CLAUDE_AGENT_ACP_PROTOCOL=v1`. Operators supplying `CLAUDE_CODE_EXECUTABLE` need at least `2.1.328` for this adapter's MCP/settings behavior. The older external binary was excluded from the probe. |

Vendor installation references are [Google's bootstrapper](https://antigravity.google/cli/install.sh), [xAI's unified installer](https://grok.com/product/build/install.sh) and the [Claude adapter release](https://github.com/agentclientprotocol/claude-agent-acp/tree/v0.115.0).

The local fixture exercises split/coalesced frames, multiple turns, text/tool/diff projection, terminal cancellation with a trailing event, replayed history, resume-only recovery, unknown methods, bounded overload, malformed and oversized output, and OS process exit. Live signed-in turns, diffs, model/option behavior, cancellation and recovery for all three CLIs await dedicated test accounts and quota. Permission decisions, login, credential isolation and security checks have separate unrun qualification gates.
