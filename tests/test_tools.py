"""UDF and procedure tools called directly in SQL (admin connection)."""
import json
from datetime import timedelta

import pytest

from demo import generate as gen

pytestmark = pytest.mark.snowflake
PATCH_DATE = str(gen.FIRST_DAY + timedelta(days=gen.PATCH_DAY))


def q(conn, sql):
    with conn.cursor() as cur:
        cur.execute(sql)
        return json.loads(cur.fetchone()[0])


def by_platform(r):
    return {p["platform"]: p for p in r["platforms"]}


def test_festival_lift(conn):
    r = q(conn, "SELECT NEBULA_DEMO.TOOLS.GAME_KPIS('Dungeon Bakery', 14)")
    assert r["data_through"] == str(gen.LAST_DAY)
    assert 30 < r["dau_change_pct"] < 50
    assert r["recent"]["revenue_usd"] > r["prior"]["revenue_usd"]


def test_neon_wings_top_item(conn):
    r = q(conn, "SELECT NEBULA_DEMO.TOOLS.TOP_STORE_ITEMS('starlane racers', 30, 5)")
    assert len(r["items"]) == 5
    assert r["items"][0]["item"] == "Neon Wings"


def test_android_retention_drop_after_patch(conn):
    r = by_platform(q(conn, f"CALL NEBULA_DEMO.TOOLS.RETENTION_BY_PLATFORM('Starlane Racers', '{PATCH_DATE}')"))
    assert r["Android"]["d7_cohort"] >= 200
    assert r["Android"]["d7_retention_pct"] < 22
    assert r["iOS"]["d7_retention_pct"] > r["Android"]["d7_retention_pct"] + 4


def test_tiny_cohort_flagged(conn):
    r = by_platform(q(conn, "CALL NEBULA_DEMO.TOOLS.RETENTION_BY_PLATFORM('Orbit Gardens', '2026-01-01')"))
    assert r["Console"]["insufficient_data"] is True
    assert r["Console"]["d7_retention_pct"] is None
    assert r["PC"]["insufficient_data"] is False


def test_unknown_game_lists_titles(conn):
    titles = [g[1] for g in gen.GAMES]
    assert q(conn, "SELECT NEBULA_DEMO.TOOLS.GAME_KPIS('Nope', 14)")["valid_titles"] == titles
    assert q(conn, "SELECT NEBULA_DEMO.TOOLS.TOP_STORE_ITEMS('Nope', 30, 5)")["error"] == "unknown game"
    assert q(conn, "CALL NEBULA_DEMO.TOOLS.RETENTION_BY_PLATFORM('Nope', '2026-01-01')")["error"] == "unknown game"


def test_app_store_feature_best_revenue_per_new_player(conn):
    """Signal 4 is answered through Cortex Analyst; check the aggregate it reads."""
    with conn.cursor() as cur:
        cur.execute("""SELECT ACQUISITION_CHANNEL FROM NEBULA_DEMO.GAMEDATA.DAILY_GAME_METRICS
                       GROUP BY 1 ORDER BY SUM(REVENUE_USD) / NULLIF(SUM(NEW_PLAYER_COUNT), 0) DESC LIMIT 1""")
        assert cur.fetchone()[0] == "app_store_feature"


def test_mcp_role_is_least_privilege(conn):
    """MCP_CLIENT_ROLE can't read player-level tables and has no SQL tool to try."""
    with conn.cursor() as cur:
        cur.execute("SHOW GRANTS TO ROLE MCP_CLIENT_ROLE")
        cols = [d[0] for d in cur.description]
        grants = [dict(zip(cols, r)) for r in cur.fetchall()]
    selects = {g["name"] for g in grants if g["privilege"] == "SELECT"}
    assert selects == {"NEBULA_DEMO.GAMEDATA.DAILY_GAME_METRICS", "NEBULA_DEMO.GAMEDATA.LIVEOPS_SV"}
    assert not any(g["privilege"] in ("OWNERSHIP", "INSERT", "UPDATE", "DELETE") for g in grants)
    with conn.cursor() as cur:
        for server in ("TOOLS_MCP", "ANALYST_MCP", "AGENT_MCP"):
            cur.execute(f"DESCRIBE MCP SERVER NEBULA_DEMO.MCP.{server}")
            assert "SYSTEM_EXECUTE_SQL" not in str(cur.fetchall())
