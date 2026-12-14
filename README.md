# Snowflake-managed MCP → Gemini Enterprise

A minimal, reproducible end-to-end example that connects **Gemini Enterprise** to **Snowflake** through **Snowflake-managed MCP servers**. It covers three patterns:

| MCP server | Tool type | What Gemini gets |
| --- | --- | --- |
| `TOOLS_MCP` | `GENERIC` (2 SQL UDFs + 1 stored procedure) | Fixed, read-only tools that return small JSON results. **Main path.** |
| `ANALYST_MCP` | `CORTEX_ANALYST_MESSAGE` | Text-to-SQL over a semantic view. Returns the **generated SQL, not results**. Use it as a connectivity test. |
| `AGENT_MCP` | `CORTEX_AGENT_RUN` | A Cortex Agent ("Live Ops Copilot") that picks between the tools and Cortex Analyst and answers in prose. |

The story: **Nebula Forge Games**, a fictional indie studio, runs three live-service games (*Starlane Racers*, *Dungeon Bakery*, *Orbit Gardens*) and wants Gemini to answer live-ops questions. The data (about 20k players, 300k sessions and 40k store purchases over 180 days ending 2026-11-30) is generated locally with a fixed seed. A few signals are planted so every answer has a known right result:

1. *Dungeon Bakery* runs a "Winter Festival" event: DAU is up about 40% in the last 14 days.
2. *Starlane Racers* patch 2.3 (2026-10-02) hurt Android D7 retention (about 30% → 19%); iOS and PC are unchanged.
3. The "Neon Wings" cosmetic is the top-grossing item in *Starlane Racers*.
4. Players acquired through `app_store_feature` bring the most revenue per new player.
5. *Orbit Gardens* has fewer than 10 Console players, so that retention cohort is flagged `insufficient_data`.

![Architecture: Gemini Enterprise calls Snowflake-managed MCP servers over OAuth](docs/architecture.png)

Source: [`docs/architecture.excalidraw`](docs/architecture.excalidraw) (open at [excalidraw.com](https://excalidraw.com) to edit).

## Design choices

- **Read-only, fixed tools.** Every tool is annotated `readOnlyHint: true`, so Gemini runs it without asking the user to confirm. No server exposes `SYSTEM_EXECUTE_SQL`.
- **Two tool shapes.** `game-kpis` and `top-store-items` are SQL UDFs that return `VARCHAR` JSON (`config.type: function`). `retention-by-platform` is a stored procedure exposed as a tool (`config.type: procedure`) that `RETURNS VARIANT`. Both reach Gemini as text.
- **Helpful errors.** An unknown game returns `"unknown game"` plus the list of valid titles, so the model can correct itself. Retention cohorts under 10 players are returned with `insufficient_data: true` and no percentage.
- **Anchored to the data.** Every tool, verified query and test uses the last date in the data, never `CURRENT_DATE`, so results don't drift.
- **Least privilege.** MCP clients only ever get `MCP_CLIENT_ROLE`. It has `USAGE` on the servers, functions, procedure and agent, and `SELECT` only on `DAILY_GAME_METRICS` and `LIVEOPS_SV`. The tools run with owner's rights, so the role never reads player-level rows. `tests/test_tools.py::test_mcp_role_is_least_privilege` checks this.
- **Named, scalar arguments** (`VARCHAR` and `NUMBER`), because that is what `GENERIC` tool `input_schema` maps to.
- **Fully qualified names inside the tools.** An MCP call has no current database.
- **OAuth for Gemini, a PAT for local tests.** The two use separate users, both with `DEFAULT_ROLE = MCP_CLIENT_ROLE`. The PAT user is tied to your IP by a network policy; the Gemini user is not.

## Prerequisites

| Tool | Install |
| --- | --- |
| Python 3.11+ and [uv](https://docs.astral.sh/uv/) | `curl -LsSf https://astral.sh/uv/install.sh \| sh` |
| A Snowflake account (a [trial](https://signup.snowflake.com/) is fine) with `ACCOUNTADMIN` | |
| A connection in `~/.snowflake/connections.toml` | `snow connection add`, or edit the file |
| A Google Cloud project with Gemini Enterprise (for the Google half) | see [docs/gemini-setup.md](docs/gemini-setup.md) |

## Quickstart (Snowflake side)

```bash
cp .env.example .env          # set SNOWFLAKE_CONNECTION_NAME and SNOWFLAKE_HOST (hyphens, not underscores)
uv sync
uv run pytest tests/test_data.py   # local only: generator shape, determinism, planted signals

uv run demo deploy            # objects + data load + tools + semantic view + agent + MCP servers + OAuth
uv run demo create-pat        # role-restricted PAT for MCP_SMOKE_USER, written to .env (not printed)
uv run demo smoke             # initialize -> tools/list -> tools/call on all 3 servers
uv run pytest                 # everything: data, tool, grants and MCP tests
```

Expected `demo smoke` excerpt (shortened):

```
== TOOLS_MCP  tools: ['game-kpis', 'top-store-items', 'retention-by-platform']
-- game-kpis({'game_title': 'Dungeon Bakery', 'days': 14})
{"data_through":"2026-11-30","dau_change_pct":39.9,"game":"Dungeon Bakery","prior":{"avg_dau":554.4,...},"recent":{"avg_dau":775.3,...}}
-- top-store-items({'game_title': 'Starlane Racers', 'days': 30, 'top_n': 5})
{"items":[{"item":"Neon Wings","revenue_usd":6653.34,"type":"cosmetic","units":666}, ...]}
-- retention-by-platform({'game_title': 'Starlane Racers', 'signup_after': '2026-10-02'})
{"platforms":[{"platform":"Android","d7_retention_pct":19.3,...},{"platform":"iOS","d7_retention_pct":25.3,...}, ...]}
-- retention-by-platform({'game_title': 'Orbit Gardens', 'signup_after': '2026-06-01'})
{"platforms":[..., {"platform":"Console","insufficient_data":true,"d7_retention_pct":null,...}, ...]}
== ANALYST_MCP  tools: ['liveops-analyst']          -> returns a SQL statement
== AGENT_MCP    tools: ['live-ops-copilot', ...]    -> "Fix Starlane Racers first ..."
```

Then connect Gemini: run `uv run demo oauth-info`, and follow [docs/gemini-setup.md](docs/gemini-setup.md).

To test the OAuth path from your laptop before Google is involved, set a password for `GEMINI_MCP_USER` and run `uv run demo oauth-smoke`. It runs the same authorization-code flow Gemini uses. While it runs, it temporarily adds a `localhost` redirect URI to the integration.

## CLI

| Command | Does |
| --- | --- |
| `demo generate` | Writes the seeded CSVs to `data/out/` (optional; `deploy` generates in memory) |
| `demo deploy` | Runs `sql/01`–`08` in order and loads the data. Safe to re-run |
| `demo create-pat [--days 7]` | Creates a PAT for `MCP_SMOKE_USER`, restricted to `MCP_CLIENT_ROLE`, and saves it to `.env` |
| `demo smoke [--server TOOLS_MCP]` | Calls the MCP servers the way Gemini does |
| `demo oauth-info [--show-secret]` | Prints the values for the Gemini data store form |
| `demo oauth-smoke` | Runs the OAuth authorization-code flow from localhost, then `tools/list` |
| `demo teardown [--yes]` | Drops every Snowflake object the demo created |

## Repo layout

```
sql/01_setup.sql           database, schemas, XSMALL warehouse + 5-credit monitor, MCP_CLIENT_ROLE
sql/02_load.sql            raw tables (player-level)
sql/03_aggregate.sql       DAILY_GAME_METRICS: the only table the MCP role can SELECT
sql/04_tools.sql           2 tool UDFs + 1 tool stored procedure
sql/05_semantic_view.sql   LIVEOPS_SV from semantic/liveops.yaml
sql/06_agent.sql           LIVEOPS_AGENT (tools + Analyst)
sql/07_mcp_servers.sql     TOOLS_MCP, ANALYST_MCP, AGENT_MCP
sql/08_oauth.sql           GEMINI_OAUTH integration, GEMINI_MCP_USER, MCP_SMOKE_USER + network policy
sql/09_teardown.sql
src/demo/                  generator, CLI, minimal Streamable HTTP MCP client
tests/                     pytest suites
docs/                      Gemini setup + troubleshooting
```

## Cost

| Side | What it costs | Controls |
| --- | --- | --- |
| Snowflake | Small. The build, tests and a few dozen agent calls should be well under 2 credits (an estimate; Snowflake lists no MCP-specific charge). Cortex Analyst and Agent calls are billed as Cortex AI usage | XSMALL warehouse, 60 s auto-suspend, resource monitor that suspends at 5 credits/month, SQL (not Python) UDFs and procedure |
| Google Cloud | Gemini Enterprise is licensed per seat; use the free trial with 1 seat | No Cloud Run, VPC or Agent Gateway needed. Set a budget alert. Delete the project when done |

## Cleanup

```bash
uv run demo teardown
```

For the Google side, see the cleanup section of [docs/gemini-setup.md](docs/gemini-setup.md).

## References

- [Snowflake-managed MCP server](https://docs.snowflake.com/en/user-guide/snowflake-cortex/cortex-agents-mcp)
- [BCR-2405: MCP streaming responses for tool calls](https://docs.snowflake.com/en/release-notes/bcr-bundles/un-bundled/bcr-2405)
- [Gemini Enterprise: set up a custom MCP server data store](https://docs.cloud.google.com/gemini/enterprise/docs/connectors/custom-mcp-server/set-up-custom-mcp-server)

## License

MIT
