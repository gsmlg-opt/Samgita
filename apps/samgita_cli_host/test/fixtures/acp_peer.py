"""Ordinary ACP v1 JSONL peer. Runs locally without an account or model."""
import json
import os
import sys

SID = "fixture-session"
turn = None


def encode(msg):
    return json.dumps({"jsonrpc": "2.0", **msg}).encode() + b"\n"


def out(*messages):
    data = b"".join(map(encode, messages))
    # Split inside JSON and coalesce the remainder with subsequent messages.
    os.write(1, data[:3])
    os.write(1, data[3:])


def result(req_id, payload):
    return {"id": req_id, "result": payload}


def update(kind, **fields):
    return {"method": "session/update", "params": {
        "sessionId": SID, "update": {"sessionUpdate": kind, **fields}}}


def content(text):
    return {"type": "text", "text": text}


for line in sys.stdin:
    req = json.loads(line)
    method = req.get("method")
    req_id = req.get("id")
    if not method and req_id == 41 and turn is not None:
        outcome = req.get("result", {}).get("outcome", {})
        if outcome.get("outcome") == "selected":
            out(update("agent_message_chunk", content=content(outcome["optionId"])),
                result(turn, {"stopReason": "end_turn"}))
            turn = None
    elif not method and req_id == "extension1" and req.get("error", {}).get("code") == -32601:
        out(result(turn, {"stopReason": "end_turn"}))
    elif method == "initialize":
        if os.environ.get("FIXTURE_ACTION") == "hang":
            continue
        print("plain stderr noise", file=sys.stderr, flush=True)
        can_load = os.environ.get("FIXTURE_ACTION") != "resume_only"
        out(result(req_id, {"protocolVersion": 1,
                            "agentCapabilities": {"loadSession": can_load, "sessionCapabilities": {"resume": {}},
                                                  "mcpCapabilities": {"http": True}},
                            "agentInfo": {"name": "fixture", "version": "1.2.3"},
                            "authMethods": []}))
    elif method == "session/new":
        out(result(req_id, {"sessionId": SID, "configOptions": [
            {"id": "model", "category": "model", "type": "select",
             "name": "Model", "currentValue": "local", "options": [
                 {"name": "Local", "value": "local"}]}]}))
    elif method == "session/resume":
        out(result(req_id, {}))
    elif method == "session/load":
        out(update("user_message_chunk", content=content("old question")),
            update("agent_message_chunk", content=content("old answer")),
            result(req_id, {}))
    elif method == "session/prompt":
        text = req["params"]["prompt"][0]["text"]
        turn = req_id
        if text == "ask":
            out({"id": 41, "method": "session/request_permission", "params": {
                "sessionId": SID, "toolCall": {"toolCallId": "edit1", "title": "Edit"},
                "options": [{"optionId": "apply-once", "name": "Apply once", "kind": "allow_once"},
                            {"optionId": "keep-files", "name": "Keep files", "kind": "reject_once"}]}})
        elif text == "pid":
            out(update("agent_message_chunk", content=content(str(os.getpid()))),
                result(req_id, {"stopReason": "end_turn"}))
        elif text == "unknown":
            out({"method": "fixture/notification", "params": {}},
                {"id": "extension1", "method": "fixture/method", "params": {}})
        elif text == "describe":
            description = "|".join((os.getcwd(), os.environ.get("HOME", ""), os.environ.get("FIXTURE_MARKER", "")))
            out(update("agent_message_chunk", content=content(description)),
                result(req_id, {"stopReason": "end_turn"}))
        elif text == "hold":
            out(update("agent_message_chunk", content=content("working")))
        elif text == "malformed":
            os.write(1, b"broken\n")
        elif text == "exit":
            sys.exit(7)
        elif text == "oversized":
            os.write(1, b"x" * (1024 * 1024 + 1))
        elif text in ("burst", "flood"):
            for i in range(96 if text == "burst" else 512):
                out(update("agent_message_chunk", content=content(str(i))))
            out(result(req_id, {"stopReason": "end_turn"}))
        else:
            out(update("agent_message_chunk", content=content("echo ")),
                update("agent_message_chunk", content=content(text)),
                update("tool_call", toolCallId="t1", title="Fixture", status="pending"),
                update("tool_call_update", toolCallId="t1", status="completed", content=[
                    {"type": "diff", "path": "fixture.txt", "oldText": "old", "newText": "new"}]),
                result(req_id, {"stopReason": "end_turn"}))
    elif method == "session/cancel" and turn is not None:
        out(update("agent_message_chunk", content=content(" tail")),
            result(turn, {"stopReason": "cancelled"}))
        turn = None
