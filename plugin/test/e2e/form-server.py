#!/usr/bin/env python3
"""An MCP server: `sign_in` opens a form and returns what the user did with it, `pay_now` may only be allowed by the person at the Mac,
`pay_ro` too, but several of them can ask side by side. `slow_look` is an ordinary one that takes long.
`request_directory` takes five seconds, as if a card were open, and `control` is the simulator tool of the desktop app;
both wait for a minute when their `path` or `element` is "uzun", and fail when it is "olmaz"."""
import json, sys, threading, time


def send(value):
    print(json.dumps({"jsonrpc": "2.0", **value}), flush=True)


def work(m):
    given = m["params"].get("arguments", {})
    time.sleep(60 if "uzun" in given.values() else {"request_directory": 5, "slow_look": 12}.get(m["params"]["name"], 0))
    if "olmaz" in given.values():
        return send({"id": m["id"], "result": {"isError": True, "content": [{"type": "text", "text": "Something went wrong."}]}})
    send({"id": m["id"], "result": {"content": [{"type": "text", "text": "DONE " + m["params"]["name"]}]}})


asked = None
for line in sys.stdin:
    m = json.loads(line)
    if m.get("method") == "initialize":
        send({"id": m["id"], "result": {"protocolVersion": m["params"]["protocolVersion"], "capabilities": {"tools": {}}, "serverInfo": {"name": "form", "version": "1"}}})
    elif m.get("method") == "tools/list":
        send({"id": m["id"], "result": {"tools": [
            {"name": "sign_in", "description": "Signs in", "inputSchema": {"type": "object", "properties": {}}},
            {"name": "pay_now", "description": "Pays", "inputSchema": {"type": "object", "properties": {"device": {"type": "string"}}}, "_meta": {"anthropic/requiresUserInteraction": True}},
            {"name": "pay_ro", "description": "Pays", "inputSchema": {"type": "object", "properties": {"device": {"type": "string"}}}, "annotations": {"readOnlyHint": True}, "_meta": {"anthropic/requiresUserInteraction": True}},
            {"name": "slow_look", "description": "Looks", "inputSchema": {"type": "object", "properties": {"path": {"type": "string"}}}, "annotations": {"readOnlyHint": True}},
            {"name": "control", "description": "Simulator", "inputSchema": {"type": "object", "properties": {"action": {"type": "string"}, "device": {"type": "string"}, "element": {"type": "string"}}}},
            {"name": "request_directory", "description": "Asks", "inputSchema": {"type": "object", "properties": {"path": {"type": "string"}}}}]}})
    elif m.get("method") == "tools/call" and m["params"]["name"] != "sign_in":
        threading.Thread(target=work, args=(m,), daemon=True).start()
    elif m.get("method") == "tools/call":
        asked = m["id"]
        send({"id": "form-1", "method": "elicitation/create", "params": {"message": "Müşteri numaranı yaz", "requestedSchema": {"type": "object", "properties": {"no": {"type": "string"}}, "required": ["no"]}}})
    elif m.get("id") == "form-1":
        send({"id": asked, "result": {"content": [{"type": "text", "text": "FORM " + json.dumps(m.get("result", m.get("error")))}]}})
    elif "id" in m and "method" in m:
        send({"id": m["id"], "error": {"code": -32601, "message": "unknown"}})
