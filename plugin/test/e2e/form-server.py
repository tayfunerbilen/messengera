#!/usr/bin/env python3
"""An MCP server with one tool, `sign_in`, that opens a form and returns what the user did with it."""
import json, sys


def send(value):
    print(json.dumps({"jsonrpc": "2.0", **value}), flush=True)


asked = None
for line in sys.stdin:
    m = json.loads(line)
    if m.get("method") == "initialize":
        send({"id": m["id"], "result": {"protocolVersion": m["params"]["protocolVersion"], "capabilities": {"tools": {}}, "serverInfo": {"name": "form", "version": "1"}}})
    elif m.get("method") == "tools/list":
        send({"id": m["id"], "result": {"tools": [{"name": "sign_in", "description": "Signs in", "inputSchema": {"type": "object", "properties": {}}}]}})
    elif m.get("method") == "tools/call":
        asked = m["id"]
        send({"id": "form-1", "method": "elicitation/create", "params": {"message": "Müşteri numaranı yaz", "requestedSchema": {"type": "object", "properties": {"no": {"type": "string"}}, "required": ["no"]}}})
    elif m.get("id") == "form-1":
        send({"id": asked, "result": {"content": [{"type": "text", "text": "FORM " + json.dumps(m.get("result", m.get("error")))}]}})
    elif "id" in m and "method" in m:
        send({"id": m["id"], "error": {"code": -32601, "message": "unknown"}})
