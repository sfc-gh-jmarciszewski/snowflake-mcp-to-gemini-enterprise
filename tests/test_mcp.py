"""End to end over MCP (Streamable HTTP), as MCP_CLIENT_ROLE via MCP_SMOKE_USER's PAT."""
import json
import os
from datetime import timedelta

import pytest

from demo import generate as gen
from demo.mcp_client import McpClient, result_text, server_url

pytestmark = pytest.mark.mcp
PAT, HOST = os.environ.get("MCP_PAT"), os.environ.get("SNOWFLAKE_HOST")
if not (PAT and HOST):
    pytest.skip("MCP_PAT / SNOWFLAKE_HOST not set", allow_module_level=True)
PATCH_DATE = str(gen.FIRST_DAY + timedelta(days=gen.PATCH_DAY))
TITLES = [g[1] for g in gen.GAMES]


def client(server):
    c = McpClient(server_url(HOST, server), PAT)
    c.initialize()
    return c


def test_tools_server():
    c = client("TOOLS_MCP")
    tools = {t["name"]: t for t in c.list_tools()}
    assert set(tools) == {"game-kpis", "top-store-items", "retention-by-platform"}
    assert all(t.get("annotations", {}).get("readOnlyHint") is True for t in tools.values())
    r = json.loads(result_text(c.call("game-kpis", {"game_title": "Dungeon Bakery", "days": 14})))
    assert r["dau_change_pct"] > 30
    r = json.loads(result_text(c.call("top-store-items", {"game_title": "Starlane Racers", "days": 30, "top_n": 5})))
    assert r["items"][0]["item"] == "Neon Wings"


def test_procedure_tool():
    c = client("TOOLS_MCP")
    r = json.loads(result_text(c.call("retention-by-platform",
                                      {"game_title": "Starlane Racers", "signup_after": PATCH_DATE})))
    p = {x["platform"]: x for x in r["platforms"]}
    assert p["Android"]["d7_retention_pct"] < p["iOS"]["d7_retention_pct"]
    r = json.loads(result_text(c.call("retention-by-platform",
                                      {"game_title": "Orbit Gardens", "signup_after": "2026-01-01"})))
    assert {x["platform"]: x for x in r["platforms"]}["Console"]["insufficient_data"] is True


def test_analyst_server_returns_sql():
    c = client("ANALYST_MCP")
    assert [t["name"] for t in c.list_tools()] == ["liveops-analyst"]
    text = result_text(c.call("liveops-analyst",
                              {"message": "Write the SQL for revenue by acquisition channel over the last 30 days."}))
    assert "SELECT" in text.upper() and "acquisition_channel" in text.lower()


def test_agent_server():
    """Agent answers vary run to run: only check it completes with text naming a game."""
    c = client("AGENT_MCP")
    assert [t["name"] for t in c.list_tools()][0] == "live-ops-copilot"
    res = c.call("live-ops-copilot", {"text": "Which game should we prioritize for a live-ops fix this week, and why?"})
    text = json.dumps(res)
    assert any(t in text for t in TITLES)
