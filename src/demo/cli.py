"""demo: generate | deploy | create-pat | oauth-info | oauth-smoke | smoke | teardown"""
from __future__ import annotations

import json
import os
import re
import secrets
import webbrowser
from datetime import timedelta
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlencode, urlparse

import httpx
import typer
from snowflake.connector.pandas_tools import write_pandas

from demo import generate as gen
from demo.mcp_client import McpClient, result_text, server_url
from demo.sf import ROOT, connect, run_sql_file, scalar

app = typer.Typer(add_completion=False, no_args_is_help=True)
SERVERS = ["TOOLS_MCP", "ANALYST_MCP", "AGENT_MCP"]
SCOPE = "session:role:MCP_CLIENT_ROLE refresh_token"
LOCAL_REDIRECT = "http://localhost:8765/callback"
PATCH_DATE = str(gen.FIRST_DAY + timedelta(days=gen.PATCH_DAY))  # Starlane Racers patch 2.3

SMOKE_CALLS = {
    "TOOLS_MCP": [
        ("game-kpis", {"game_title": "Dungeon Bakery", "days": 14}),
        ("top-store-items", {"game_title": "Starlane Racers", "days": 30, "top_n": 5}),
        ("retention-by-platform", {"game_title": "Starlane Racers", "signup_after": PATCH_DATE}),
        ("retention-by-platform", {"game_title": "Orbit Gardens", "signup_after": "2026-06-01"}),
    ],
    "ANALYST_MCP": [
        ("liveops-analyst", {"message": "Write the SQL for revenue by acquisition channel over the last 30 days."}),
    ],
    "AGENT_MCP": [
        ("live-ops-copilot", {"text": "Which game should we prioritize for a live-ops fix this week, and why?"}),
    ],
}


def _host() -> str:
    host = os.environ.get("SNOWFLAKE_HOST", "")
    if not host:
        raise SystemExit("Set SNOWFLAKE_HOST in .env (hyphens, not underscores)")
    return host


@app.command()
def generate(out: Path = ROOT / "data" / "out"):
    """Write the seeded synthetic CSVs locally."""
    for name, df in gen.write(out).items():
        typer.echo(f"{name}: {len(df):,} rows -> {out / (name + '.csv')}")


@app.command()
def deploy():
    """Create every Snowflake object and load the data (idempotent)."""
    frames = gen.generate()
    conn = connect()
    try:
        ip = scalar(conn, "SELECT CURRENT_IP_ADDRESS()")
        steps = [
            ("01_setup.sql", {}), ("02_load.sql", {}), ("load", None), ("03_aggregate.sql", {}),
            ("04_tools.sql", {}),
            ("05_semantic_view.sql", {"SEMANTIC_YAML": (ROOT / "semantic" / "liveops.yaml").read_text()}),
            ("06_agent.sql", {}), ("07_mcp_servers.sql", {}), ("08_oauth.sql", {"LOCAL_IP": ip}),
        ]
        for name, subs in steps:
            typer.echo(f"-> {name}")
            if name == "load":
                for table, df in frames.items():
                    df = df.copy()
                    df.columns = [c.upper() for c in df.columns]
                    write_pandas(conn, df, table.upper(), database="NEBULA_DEMO", schema="GAMEDATA",
                                 overwrite=False, quote_identifiers=False)
                continue
            run_sql_file(conn, name, subs)
        typer.echo(f"Done. Local test IP allowed for MCP_SMOKE_USER: {ip}")
    finally:
        conn.close()


@app.command("create-pat")
def create_pat(days: int = 7):
    """Create a PAT for MCP_SMOKE_USER (role-restricted) and save it to .env without printing it."""
    conn = connect()
    try:
        with conn.cursor() as cur:
            cur.execute("ALTER USER MCP_SMOKE_USER REMOVE PROGRAMMATIC ACCESS TOKEN IF EXISTS NEBULA_SMOKE_PAT")
            cur.execute("ALTER USER MCP_SMOKE_USER ADD PROGRAMMATIC ACCESS TOKEN NEBULA_SMOKE_PAT "
                        f"ROLE_RESTRICTION = 'MCP_CLIENT_ROLE' DAYS_TO_EXPIRY = {int(days)}")
            row = dict(zip([d[0].lower() for d in cur.description], cur.fetchone()))
    finally:
        conn.close()
    env = ROOT / ".env"
    text = env.read_text() if env.exists() else ""
    text = re.sub(r"(?m)^MCP_PAT=.*$\n?", "", text).rstrip("\n") + f"\nMCP_PAT={row['token_secret']}\n"
    env.write_text(text)
    typer.echo(f"Saved MCP_PAT to {env} (expires in {days} days).")


def _oauth_client(conn) -> dict:
    return json.loads(scalar(conn, "SELECT SYSTEM$SHOW_OAUTH_CLIENT_SECRETS('GEMINI_OAUTH')"))


@app.command("oauth-info")
def oauth_info(show_secret: bool = typer.Option(False, help="Print the client secret too")):
    """Print the values to paste into the Gemini Enterprise custom MCP data store form."""
    host = _host()
    conn = connect()
    try:
        c = _oauth_client(conn)
    finally:
        conn.close()
    secret = c["OAUTH_CLIENT_SECRET"] if show_secret else "******** (re-run with --show-secret)"
    for s in SERVERS:
        typer.echo(f"MCP server URL ({s}): {server_url(host, s)}")
    typer.echo(f"Authorization URL:  https://{host}/oauth/authorize")
    typer.echo(f"Token URL:          https://{host}/oauth/token-request")
    typer.echo(f"Client ID:          {c['OAUTH_CLIENT_ID']}")
    typer.echo(f"Client secret:      {secret}")
    typer.echo(f"Scopes:             {SCOPE}")


@app.command()
def smoke(server: str = typer.Option("ALL", help="TOOLS_MCP | ANALYST_MCP | AGENT_MCP | ALL")):
    """initialize -> tools/list -> tools/call against each MCP server using MCP_PAT."""
    token = os.environ.get("MCP_PAT")
    if not token:
        raise SystemExit("MCP_PAT not set. Run `uv run demo create-pat` first.")
    for s in SERVERS if server == "ALL" else [server]:
        c = McpClient(server_url(_host(), s), token)
        info = c.initialize()
        tools = c.list_tools()
        typer.secho(f"\n== {s}  ({info.get('serverInfo', {}).get('name', '?')}) "
                    f"tools: {[t['name'] for t in tools]}", bold=True)
        for name, args in SMOKE_CALLS[s]:
            typer.echo(f"-- {name}({args})")
            typer.echo(result_text(c.call(name, args))[:1500])


@app.command("gemini-calls")
def gemini_calls(user: str = typer.Option("GEMINI_MCP_USER", help="Snowflake user whose queries to list"),
                 limit: int = typer.Option(20, help="Most recent N queries")):
    """List recent queries run as the Gemini user: server-side proof that Gemini called the tools."""
    if not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_$]*", user):
        raise SystemExit(f"Not a valid Snowflake user name: {user}")
    conn = connect()
    try:
        with conn.cursor() as cur:
            cur.execute("USE WAREHOUSE NEBULA_WH")
            cur.execute(
                "SELECT TO_CHAR(start_time, 'YYYY-MM-DD HH24:MI:SS TZH:TZM'), execution_status, "
                "       total_elapsed_time, role_name, REGEXP_REPLACE(query_text, '\\\\s+', ' ') "
                "FROM TABLE(NEBULA_DEMO.INFORMATION_SCHEMA.QUERY_HISTORY_BY_USER("
                "       USER_NAME => %s, RESULT_LIMIT => %s)) "
                "ORDER BY start_time DESC", (user.upper(), int(limit)))
            rows = cur.fetchall()
    finally:
        conn.close()
    if not rows:
        typer.echo(f"No queries by {user.upper()} in the last 7 days.")
        return
    typer.echo(f"{'start':<26} {'status':<8} {'ms':>6}  {'role':<15} query")
    for start, status, ms, role, text in rows:
        typer.echo(f"{start:<26} {status:<8} {ms:>6}  {role or '':<15} {text[:110]}")


class _CallbackHandler(BaseHTTPRequestHandler):
    params: dict = {}

    def do_GET(self):
        _CallbackHandler.params = parse_qs(urlparse(self.path).query)
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b"Done. You can close this tab.")

    def log_message(self, *a):
        pass


@app.command("oauth-smoke")
def oauth_smoke():
    """Run the same OAuth authorization-code flow Gemini uses, from localhost, then call tools/list.

    Temporarily adds a localhost redirect URI to GEMINI_OAUTH and removes it afterwards.
    Snowflake only accepts a non-TLS (http://) redirect URI while OAUTH_ALLOW_NON_TLS_REDIRECT_URI
    is TRUE, so that is switched on for the run too, then back off.
    Sign in as GEMINI_MCP_USER when the browser opens.
    """
    host = _host()
    conn = connect()
    try:
        cur = conn.cursor()
        cur.execute("ALTER SECURITY INTEGRATION GEMINI_OAUTH SET OAUTH_ALLOW_NON_TLS_REDIRECT_URI = TRUE")
        cur.execute("ALTER SECURITY INTEGRATION GEMINI_OAUTH SET "
                    f"OAUTH_ALTERNATE_REDIRECT_URIS = ('{LOCAL_REDIRECT}')")
        c = _oauth_client(conn)
        state = secrets.token_urlsafe(16)
        url = f"https://{host}/oauth/authorize?" + urlencode({
            "response_type": "code", "client_id": c["OAUTH_CLIENT_ID"],
            "redirect_uri": LOCAL_REDIRECT, "scope": SCOPE, "state": state})
        typer.echo("Opening browser. Sign in as GEMINI_MCP_USER, not your admin user: only it has MCP_CLIENT_ROLE.")
        typer.echo(f"If the browser fills in another login, open this URL in a private window instead:\n  {url}")
        typer.echo("Waiting for the callback on localhost:8765 (Ctrl-C to cancel; the integration is restored either way) ...")
        webbrowser.open(url)
        srv = HTTPServer(("localhost", 8765), _CallbackHandler)
        srv.handle_request()
        p = _CallbackHandler.params
        if p.get("state", [""])[0] != state or "code" not in p:
            raise SystemExit(f"OAuth failed: {p}")
        tok = httpx.post(f"https://{host}/oauth/token-request",
                         auth=(c["OAUTH_CLIENT_ID"], c["OAUTH_CLIENT_SECRET"]),
                         data={"grant_type": "authorization_code", "code": p["code"][0],
                               "redirect_uri": LOCAL_REDIRECT}).json()
        if "access_token" not in tok:
            raise SystemExit(f"Token exchange failed: {tok}")
        typer.echo(f"Got access token (role scope: {tok.get('scope')}); "
                   f"refresh token: {'yes' if tok.get('refresh_token') else 'no'}")
        mc = McpClient(server_url(host, "TOOLS_MCP"), tok["access_token"], token_type="OAUTH")
        mc.initialize()
        typer.echo(f"tools/list over OAuth: {[t['name'] for t in mc.list_tools()]}")
    finally:
        _restore_oauth_integration(conn)
        conn.close()


def _restore_oauth_integration(conn) -> None:
    """Remove the localhost redirect and re-require TLS. Warn instead of hiding the original error."""
    for stmt in ("ALTER SECURITY INTEGRATION GEMINI_OAUTH UNSET OAUTH_ALTERNATE_REDIRECT_URIS",
                 "ALTER SECURITY INTEGRATION GEMINI_OAUTH SET OAUTH_ALLOW_NON_TLS_REDIRECT_URI = FALSE"):
        try:
            conn.cursor().execute(stmt)
        except Exception as exc:  # noqa: BLE001
            typer.secho(f"WARNING: cleanup failed, run it as ACCOUNTADMIN: {stmt};  ({exc})", fg="yellow", err=True)


@app.command()
def teardown(yes: bool = typer.Option(False, "--yes", help="Skip the confirmation prompt")):
    """Drop every Snowflake object the demo created."""
    if not yes:
        typer.confirm("Drop NEBULA_DEMO, its warehouse, role, users and OAuth integration?", abort=True)
    conn = connect()
    try:
        run_sql_file(conn, "09_teardown.sql")
    finally:
        conn.close()
    typer.echo("Snowflake objects removed. For the Google Cloud side, see Cleanup in README.md.")


if __name__ == "__main__":
    app()
