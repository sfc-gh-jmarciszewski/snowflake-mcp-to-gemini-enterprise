"""Minimal Streamable HTTP JSON-RPC client for Snowflake-managed MCP servers.

Mirrors what Gemini Enterprise sends: one POST endpoint, Bearer token,
Accept: application/json, text/event-stream. tools/call replies are SSE
(keep-alive comments, then the JSON-RPC response as the last data event).
"""
from __future__ import annotations

import json
import itertools

import httpx

PROTOCOL_VERSION = "2025-11-25"


def server_url(host: str, server: str, db: str = "NEBULA_DEMO", schema: str = "MCP") -> str:
    if "_" in host:
        raise ValueError(f"Use hyphens, not underscores, in the account host: {host}")
    return f"https://{host}/api/v2/databases/{db}/schemas/{schema}/mcp-servers/{server}"


def _parse(resp: httpx.Response) -> dict:
    ctype = resp.headers.get("content-type", "")
    if "text/event-stream" not in ctype:
        return resp.json()
    last = None
    for line in resp.text.splitlines():
        if line.startswith("data:"):
            last = line[5:].strip()
    if last is None:
        raise RuntimeError(f"SSE response had no data event: {resp.text[:300]}")
    return json.loads(last)


class McpClient:
    def __init__(self, url: str, token: str, token_type: str | None = "PROGRAMMATIC_ACCESS_TOKEN",
                 timeout: float = 120):
        headers = {
            "Authorization": f"Bearer {token}",
            "Content-Type": "application/json",
            "Accept": "application/json, text/event-stream",
        }
        if token_type:
            headers["X-Snowflake-Authorization-Token-Type"] = token_type
        self.url = url
        self.http = httpx.Client(headers=headers, timeout=timeout)
        self._ids = itertools.count(1)
        self.session_id: str | None = None

    def rpc(self, method: str, params: dict | None = None) -> dict:
        headers = {"Mcp-Session-Id": self.session_id} if self.session_id else {}
        body = {"jsonrpc": "2.0", "id": next(self._ids), "method": method, "params": params or {}}
        resp = self.http.post(self.url, json=body, headers=headers)
        if resp.status_code >= 400:
            raise RuntimeError(f"{method} -> HTTP {resp.status_code}: {resp.text[:500]}")
        self.session_id = resp.headers.get("mcp-session-id", self.session_id)
        msg = _parse(resp)
        if "error" in msg:
            raise RuntimeError(f"{method} -> {msg['error']}")
        return msg["result"]

    def initialize(self) -> dict:
        return self.rpc("initialize", {
            "protocolVersion": PROTOCOL_VERSION,
            "capabilities": {},
            "clientInfo": {"name": "nebula-smoke", "version": "0.1.0"},
        })

    def list_tools(self) -> list[dict]:
        return self.rpc("tools/list")["tools"]

    def call(self, name: str, arguments: dict) -> dict:
        return self.rpc("tools/call", {"name": name, "arguments": arguments})


def result_text(result: dict) -> str:
    return "\n".join(c.get("text", "") for c in result.get("content", []) if c.get("type") == "text")
