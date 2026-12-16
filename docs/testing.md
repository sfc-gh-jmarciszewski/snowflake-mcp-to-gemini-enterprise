# Test results

End-to-end run of this repo on 2026-12-15 and 2026-12-16, on a Snowflake trial account and a new Google Cloud project, following the [setup guide](../README.md#setup-guide). Project IDs, account names, emails and client IDs are replaced with `<placeholders>`.

| Layer | How it was tested | Result |
| --- | --- | --- |
| Snowflake objects + data | `uv run demo deploy` | Pass |
| MCP over PAT | `uv run demo smoke` | Pass on all 3 servers. `AGENT_MCP` needed a payment method on the trial account first (see [below](#snowflake-demo-smoke)) |
| Test suite | `uv run pytest` | Pass: 18 passed |
| OAuth | Gemini **Verify authentication** as `GEMINI_MCP_USER`, once per data store | Pass. All 3 data stores were created, and every call from Gemini runs as `MCP_CLIENT_ROLE` |
| Google Cloud setup | `src/setup_gcp.sh`, run 3 times | Pass. 5 changes, then 0, then 0 |
| Google Cloud and Gemini state | `src/status_gcp.sh` | Pass. Trial active, app created, 3 MCP connectors `ACTIVE` with actions enabled |
| Teardown (dry run) | `src/teardown_gcp.sh --dry-run` | Pass. Lists, in deletion order, the app, the 3 MCP connector collections and data stores, the org policy override, both IAM grants and the budget |
| Gemini prompts: `TOOLS_MCP` | Gemini Enterprise web app + `demo gemini-calls` | Pass |
| Gemini prompts: `ANALYST_MCP` | Gemini Enterprise web app + `demo gemini-calls` | Pass |
| Gemini prompts: `AGENT_MCP` | Gemini Enterprise web app + `demo gemini-calls` | Pass |

## Snowflake: `demo smoke`

```
== TOOLS_MCP  (TOOLS_MCP) tools: ['game-kpis', 'top-store-items', 'retention-by-platform']
-- game-kpis({'game_title': 'Dungeon Bakery', 'days': 14})
{"data_through":"2026-11-30","dau_change_pct":39.9,...,"prior":{...,"avg_dau":554.4,...},"recent":{...,"avg_dau":775.3,...}}
-- top-store-items({'game_title': 'Starlane Racers', 'days': 30, 'top_n': 5})
{...,"items":[{"item":"Neon Wings","revenue_usd":6653.34,"type":"cosmetic","units":666}, ...]}
-- retention-by-platform({'game_title': 'Starlane Racers', 'signup_after': '2026-10-02'})
{... "platform": "Android", "d7_retention_pct": 19.3 ... "platform": "iOS", "d7_retention_pct": 25.3 ... "platform": "PC", "d7_retention_pct": 31.9 ...}
-- retention-by-platform({'game_title': 'Orbit Gardens', 'signup_after': '2026-06-01'})
{... "platform": "Console", "d7_cohort": 6, "d7_retention_pct": null, "insufficient_data": true ...}

== ANALYST_MCP  (ANALYST_MCP) tools: ['liveops-analyst']
-- liveops-analyst({'message': 'Write the SQL for revenue by acquisition channel over the last 30 days.'})
[{"text":"This is our interpretation of your question: ..."},{"statement":"WITH __daily_game_metrics AS (SELECT acquisition_channel, ... GROUP BY acquisition_channel ..."}]

== AGENT_MCP  (AGENT_MCP) tools: ['live-ops-copilot', 'ASYNC_AGENT_RUN_STATUS', 'AGENT_RUN_RESULT', 'ASYNC_AGENT_RUN_CANCEL']
-- live-ops-copilot({'text': 'Which game should we prioritize for a live-ops fix this week, and why?'})
{"content":[..., {"text":"**Fix Starlane Racers this week, starting with Android retention.** ...
| Starlane Racers | **−2.4%** (584 → 570) | **$3,182 → $2,814 (−11.6%)** | $0.778 → $0.706 | ...
Day-7 retention on Android is only 20%, compared with 28% on iOS, 30% on PC and 36% on Console. ..."}],
 "role":"assistant","status":"completed", ...}
```

Before a payment method was added to the trial account, `live-ops-copilot` returned `Access denied for trial accounts. (code 399504)` while the other two servers worked. After it was added, all three pass and `tests/test_mcp.py::test_agent_server` passes too.

## Google Cloud: `src/setup_gcp.sh`

First run:

```
Project <project-id> (#<project-number>), user <you@example.com>, location global

== 1. Enable APIs
   ok      discoveryengine.googleapis.com
   ok      orgpolicy.googleapis.com
   ok      cloudresourcemanager.googleapis.com
   ok      billingbudgets.googleapis.com
   ok      serviceusage.googleapis.com
   changed cloudbilling.googleapis.com enabled

== 2. IAM for <you@example.com>
   changed roles/discoveryengine.editor granted on project
   changed roles/orgpolicy.policyAdmin granted on organization (the lowest level Google allows)
   waiting 60 s for the IAM change to propagate ...

== 3. Org policy: allow custom MCP data stores in this project
   changed discoveryengine.managed.disableCustomMcpServerConnector: project override set to enforce=false
   skip    discoveryengine.managed.allowedDataSources / discoveryengine.managed.allowedEgressFqdns (not needed; set GE_STRICT_EGRESS=true to lock egress to Snowflake)

== 4. Budget alert (5 USD/month, project only)
   changed budget 'snowflake-mcp-demo' created (alerts at 50/90/100%)

== Done: 5 change(s)
```

Five of the APIs were already on, because they had been enabled by hand to inspect the org policy constraints. An earlier attempt failed before step 1: gcloud's shared client project hit a Cloud Billing rate limit. That led to the `--billing-project` fix described in [troubleshooting](troubleshooting.md).

The second and third runs print only `ok` and `skip` lines and end with `== Done: 0 change(s)`.

## Google Cloud: `src/status_gcp.sh`

Before the console steps, the org policy section shows the override in effect:

```
== Org policy (effective on this project)
   discoveryengine.managed.disableCustomMcpServerConnector    [{"enforce":false}] (project override)
   discoveryengine.managed.allowedDataSources                 [{"enforce":true,"parameters":{"allowedDataSources":[],"enforcedProjects":[]}}] (inherited)
   discoveryengine.managed.allowedEgressFqdns                 [{"enforce":true,"parameters":{"allowedEgressFqdns":[],"enforcedProjects":[]}}] (inherited)
```

`allowedDataSources` and `allowedEgressFqdns` show as enforced, but both have an empty `enforcedProjects`. They only restrict VPC-SC projects, so they don't block this one.

After the console steps, with all three servers connected:

```
== Gemini Enterprise: licenses
   free_trial_gemini: SUBSCRIPTION_TIER_SEARCH_AND_ASSISTANT ACTIVE seats=50 2026-12-15..2027-1-15
   <you@example.com>: ASSIGNED

== Gemini Enterprise: apps
   nebula-liveops  "nebula-liveops"  SOLUTION_TYPE_SEARCH APP_TYPE_INTRANET  data stores: snowflake-tools-mcp_<id>_mcp_data, snowflake-analyst-mcp_<id>_mcp_data, snowflake-agent-mcp_<id>_mcp_data

== Gemini Enterprise: data stores and connectors
   snowflake-agent-mcp_<id>_mcp_data  "mcp_data"  collection="default_collection"
   snowflake-analyst-mcp_<id>_mcp_data  "mcp_data"  collection="default_collection"
   snowflake-tools-mcp_<id>_mcp_data  "mcp_data"  collection="default_collection"
   connector snowflake-agent-mcp_<id>: source=custom_mcp state=ACTIVE
     enabled actions (4): AGENT_RUN_RESULT, ASYNC_AGENT_RUN_CANCEL, ASYNC_AGENT_RUN_STATUS, live-ops-copilot
   connector snowflake-analyst-mcp_<id>: source=custom_mcp state=ACTIVE
     enabled actions (1): liveops-analyst
   connector snowflake-tools-mcp_<id>: source=custom_mcp state=ACTIVE
     enabled actions (3): game-kpis, retention-by-platform, top-store-items
```

Excerpt from the `snowflake-tools` connector JSON (`status_gcp.sh --raw`, which reduces `params` and `actionParams` to key names, so no URLs or secrets are printed):

```json
"dataSource": "custom_mcp",
"state": "ACTIVE",
"connectorType": "THIRD_PARTY_FEDERATED",
"bapConfig": { "enabledActions": ["game-kpis", "retention-by-platform", "top-store-items"] },
"dynamicTools": [
  { "name": "game-kpis",             "enabled": true, "readonly": true },
  { "name": "retention-by-platform", "enabled": true, "readonly": true },
  { "name": "top-store-items",       "enabled": true, "readonly": true }
]
```

`readonly: true` comes from the tools' `readOnlyHint` annotation, so Gemini runs them without asking you to confirm.

## Gemini Enterprise: prompts and answers

| Data store | Prompt | Expected | Observed |
| --- | --- | --- | --- |
| Tools | "How is Dungeon Bakery doing over the last 14 days compared with the 14 days before?" | `game-kpis`, DAU ~554 → ~775 (+40%) | Pass. Avg DAU 554.4 → 775.3 (+39.9%), revenue $4,851.60 → $6,552.24 (+35.1%), ARPDAU $0.625 → $0.604, "Data current through November 30, 2026" |
| Tools | "What are the top 5 store items in Starlane Racers over the last 30 days?" | `top-store-items`, Neon Wings ~$6,650 / 666 units | Pass. Neon Wings $6,653.34 / 666 units, then Season 4 Pass, Turbo Boost Pack, Chrome Decals and Nitro Refill. Same numbers as `demo smoke` |
| Tools | "Did Starlane Racers retention change by platform for players who signed up after patch 2.3?" | `retention-by-platform`, Android D7 ~19% vs iOS ~25%, PC ~32% | The `RETENTION_BY_PLATFORM` calls from Gemini succeed (query history below). The same call through `demo smoke` returns Android 19.3%, iOS 25.3%, PC 31.9% |
| Analyst | "Write the SQL for revenue by acquisition channel over the last 30 days." | `liveops-analyst`, SQL on `acquisition_channel`, not numbers | Pass. Returns a `WITH __daily_game_metrics AS (SELECT acquisition_channel, metric_date, revenue_usd FROM NEBULA_DEMO.GAMEDATA.DAILY_GAME_METRICS ...)` query anchored to `MAX(metric_date)`, and no numbers |
| Agent | "Which game should we prioritize for a live-ops fix this week, and why?" | `live-ops-copilot`, usually Starlane Racers and the Android retention drop | Pass. "You should prioritize Starlane Racers for a live-ops fix this week, specifically focusing on the Android platform." It is the only game with falling DAU (−2.4%) and revenue down 11.6% ($3,182 → $2,814) over the last 7 days. It recommends investigating Android onboarding and Day 2–7 churn |

The Orbit Gardens `insufficient_data` case is covered by `demo smoke` (above) and `tests/test_mcp.py::test_procedure_tool`.

### Screenshots

`game-kpis` (Tools):

![Gemini answer for Dungeon Bakery, last 14 days vs the 14 before](images/gemini/prompt-game-kpis.png)

`top-store-items` (Tools):

![Gemini answer for the top 5 Starlane Racers store items](images/gemini/prompt-top-store-items.png)

`liveops-analyst` (Analyst):

![Gemini answer with the generated SQL for revenue by acquisition channel](images/gemini/prompt-liveops-analyst.png)

`live-ops-copilot` (Agent):

![Gemini answer recommending a live-ops fix for Starlane Racers on Android](images/gemini/prompt-live-ops-copilot.png)

## Snowflake: `demo gemini-calls`

Queries Snowflake received from Gemini (user `GEMINI_MCP_USER`), newest first. This excerpt is from 2026-12-16 and covers the Agent and Analyst prompts:

```
start                      status       ms  role            query
2026-12-16 08:31:14 -08:00 SUCCESS     278  ACCOUNTADMIN    SELECT R FROM ( WITH MX AS ( SELECT MAX(SESSION_DATE) AS MAX_D FROM NEBULA_DEMO.GAMEDATA.SESSIONS ), C AS ( SE
2026-12-16 08:31:14 -08:00 SUCCESS      52  ACCOUNTADMIN    SELECT MAX(g.GAME_ID) FROM NEBULA_DEMO.GAMEDATA.GAMES g WHERE UPPER(g.GAME_TITLE) = UPPER(TRIM(:GAME_TITLE));
2026-12-16 08:31:14 -08:00 SUCCESS     896  MCP_CLIENT_ROLE CALL NEBULA_DEMO.TOOLS.RETENTION_BY_PLATFORM(signup_after => ?, game_title => ?)
2026-12-16 08:31:10 -08:00 SUCCESS    1568  MCP_CLIENT_ROLE SELECT NEBULA_DEMO.TOOLS.GAME_KPIS(game_title => ?, days => ?)
2026-12-16 08:31:10 -08:00 SUCCESS    1592  MCP_CLIENT_ROLE SELECT NEBULA_DEMO.TOOLS.GAME_KPIS(game_title => ?, days => ?)
2026-12-16 08:31:10 -08:00 SUCCESS     765  MCP_CLIENT_ROLE SELECT NEBULA_DEMO.TOOLS.GAME_KPIS(game_title => ?, days => ?)
2026-12-16 08:31:07 -08:00 FAILED_WITH_ERROR    141  MCP_CLIENT_ROLE <redacted>
2026-12-16 08:25:40 -08:00 SUCCESS     158  MCP_CLIENT_ROLE SELECT SYSTEM$VALIDATE_QUERY(?, TRUE);
2026-12-16 08:25:40 -08:00 SUCCESS     104  MCP_CLIENT_ROLE SELECT SYSTEM$VALIDATE_QUERY(?, TRUE);
...
2026-12-16 08:22:38 -08:00 SUCCESS     555  MCP_CLIENT_ROLE SELECT NEBULA_DEMO.TOOLS.TOP_STORE_ITEMS(days => ?, game_title => ?, top_n => ?)
...
2026-12-16 08:22:07 -08:00 SUCCESS     833  MCP_CLIENT_ROLE SELECT NEBULA_DEMO.TOOLS.GAME_KPIS(days => ?, game_title => ?)
```

What this shows:

- **Every call from Gemini runs as `MCP_CLIENT_ROLE`**, including the tools the Cortex Agent calls on Gemini's behalf. The 08:31 block is the Agent prompt: `GAME_KPIS` once per game, then `RETENTION_BY_PLATFORM`, which matches the tables in its answer. One statement at the start of that run failed; Snowflake shows its text as `<redacted>`. The agent run still completed.
- **The `ACCOUNTADMIN` rows** under each `CALL` are the statements inside `RETENTION_BY_PLATFORM`, which runs with owner's rights. That is how the tool reads player-level tables that `MCP_CLIENT_ROLE` can't `SELECT` directly.
- **Cortex Analyst requests** through `ANALYST_MCP` show up as `SYSTEM$VALIDATE_QUERY`: Analyst checks the SQL it generates, and the tool returns that SQL to Gemini without running it.
