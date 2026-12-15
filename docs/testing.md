# Test results

End-to-end run of this repo on a Snowflake trial account and a new Google Cloud project, on 2026-12-15. Project IDs, account names, emails and client IDs are replaced with `<placeholders>`.

So far only `TOOLS_MCP` is connected to Gemini. `ANALYST_MCP` and `AGENT_MCP` are still to do.

| Layer | How it was tested | Result |
| --- | --- | --- |
| Snowflake objects + data | `uv run demo deploy` | Pass |
| MCP over PAT | `uv run demo smoke` | `TOOLS_MCP` pass, `ANALYST_MCP` pass, `AGENT_MCP` blocked on trial (code 399504, see below) |
| Google Cloud setup | `scripts/gcp/setup.sh`, run twice | Pass. First run: 5 changes. Second run: 0 changes |
| Google Cloud state | `scripts/gcp/status.sh` | Pass, before and after the console steps |
| Teardown plan | `scripts/gcp/teardown.sh --dry-run` | Pass. It lists the app, the MCP connector collection and data store, the override, both IAM grants and the budget. A real teardown hasn't been run yet |
| OAuth | Gemini **Verify authentication** as `GEMINI_MCP_USER` | Pass. The data store was created, and every call runs as `MCP_CLIENT_ROLE` |
| Gemini data store `snowflake-tools` (`TOOLS_MCP`) | Console + `status.sh --raw` | Pass. Connector `ACTIVE`, actions `ACTIVE`, 3 tools enabled and read-only |
| Gemini prompts, `TOOLS_MCP` | Gemini Enterprise web app + `demo gemini-calls` | Pass for `game-kpis` and `top-store-items` (screenshots below). `retention-by-platform` was called (see query history); its answer wasn't captured |
| Gemini prompts, `ANALYST_MCP` / `AGENT_MCP` | | _not connected yet_ |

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
MCP error calling tool live-ops-copilot: Access denied for trial accounts. (code 399504)
```

`AGENT_MCP` lists its tools, but a trial account with no payment method can't run Cortex Agents. Everything below uses `TOOLS_MCP` and `ANALYST_MCP`.

## Google Cloud: `scripts/gcp/setup.sh`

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

In this run, five of the APIs were already on from an earlier attempt that stopped at the budget step. That attempt is what led to the `--billing-project` fix in [troubleshooting](troubleshooting.md).

Second run: every line is `ok` or `skip`, ending with `== Done: 0 change(s)`.

## Google Cloud: `scripts/gcp/status.sh` (before the console steps)

```
== Org policy (effective on this project)
   discoveryengine.managed.disableCustomMcpServerConnector    [{"enforce":false}] (project override)
   discoveryengine.managed.allowedDataSources                 [{"enforce":true,"parameters":{"allowedDataSources":[],"enforcedProjects":[]}}] (inherited)
   discoveryengine.managed.allowedEgressFqdns                 [{"enforce":true,"parameters":{"allowedEgressFqdns":[],"enforcedProjects":[]}}] (inherited)

== Budget
   ok      snowflake-mcp-demo: 5 USD/month, thresholds 50%/90%/100%

== Gemini Enterprise: licenses
   none yet (start the trial in the console)
== Gemini Enterprise: apps
   none yet (create an app in the console)
== Gemini Enterprise: data stores and connectors
   none yet (add a Custom MCP server data store in the console)
```

`allowedDataSources` and `allowedEgressFqdns` show as enforced, but both have an empty `enforcedProjects`. They only restrict VPC-SC projects, so they don't block this one.

## Google Cloud: `scripts/gcp/status.sh --raw` (after the console steps)

```
== Gemini Enterprise: licenses
   free_trial_gemini: SUBSCRIPTION_TIER_SEARCH_AND_ASSISTANT ACTIVE seats=50 2026-12-15..2027-1-15
   <you@example.com>: ASSIGNED

== Gemini Enterprise: apps
   nebula-liveops  "nebula-liveops"  SOLUTION_TYPE_SEARCH APP_TYPE_INTRANET  data stores: snowflake-tools-mcp_<id>_mcp_data

== Gemini Enterprise: data stores and connectors
   snowflake-tools-mcp_<id>_mcp_data  "mcp_data"  collection="default_collection"
     connector: source=custom_mcp state=ACTIVE actions=ACTIVE
```

Excerpt from the connector JSON (`params` and `actionParams` are reduced to key names, so no URLs or secrets are printed):

```json
"dataSource": "custom_mcp",
"state": "ACTIVE",
"actionState": "ACTIVE",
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

| Prompt | Expected | Observed |
| --- | --- | --- |
| "How is Dungeon Bakery doing over the last 14 days compared with the 14 days before?" | `game-kpis`, DAU ~554 → ~775 (+40%) | Pass. Avg DAU 554.4 → 775.3 (+39.9%), revenue $4,851.60 → $6,552.24 (+35.1%), ARPDAU $0.625 → $0.604. "Data current through November 30, 2026" |
| "What are the top 5 store items in Starlane Racers over the last 30 days?" | `top-store-items`, Neon Wings ~$6,650 / 666 units | Pass. Neon Wings $6,653.34 / 666 units, then Season 4 Pass, Turbo Boost Pack, Chrome Decals, Nitro Refill. Same numbers as `demo smoke` |
| "Did Starlane Racers retention change by platform for players who signed up after patch 2.3?" | `retention-by-platform`, Android D7 ~19% vs iOS ~25%, PC ~32% | Tool called 3 times (query history below); answer not captured |
| "What's D7 retention by platform for Orbit Gardens players who signed up since June 1?" | Console flagged `insufficient_data` | _to do_ |
| "Write the SQL for revenue by acquisition channel over the last 30 days." | `liveops-analyst`, SQL on `acquisition_channel` | _to do (connect `ANALYST_MCP`)_ |
| "Which game should we prioritize for a live-ops fix this week, and why?" | `live-ops-copilot` | _to do (needs a Snowflake payment method, then connect `AGENT_MCP`)_ |

`game-kpis`:

![Gemini answer for Dungeon Bakery, last 14 days vs the 14 before](images/gemini/prompt-game-kpis.png)

`top-store-items`:

![Gemini answer for the top 5 Starlane Racers store items](images/gemini/prompt-top-store-items.png)

## Snowflake: `demo gemini-calls`

Queries Snowflake received from Gemini (user `GEMINI_MCP_USER`), newest first:

```
start                      status       ms  role            query
2026-12-15 15:39:14 -08:00 SUCCESS     775  ACCOUNTADMIN    SELECT R FROM ( WITH MX AS ( SELECT MAX(SESSION_DATE) AS MAX_D FROM NEBULA_DEMO.GAMEDATA.SESSIONS ), C AS ( SE
2026-12-15 15:39:14 -08:00 SUCCESS      98  ACCOUNTADMIN    SELECT MAX(g.GAME_ID) FROM NEBULA_DEMO.GAMEDATA.GAMES g WHERE UPPER(g.GAME_TITLE) = UPPER(TRIM(:GAME_TITLE));
2026-12-15 15:39:13 -08:00 SUCCESS    1285  MCP_CLIENT_ROLE CALL NEBULA_DEMO.TOOLS.RETENTION_BY_PLATFORM(signup_after => ?, game_title => ?)
...
2026-12-15 15:38:46 -08:00 SUCCESS     803  MCP_CLIENT_ROLE SELECT NEBULA_DEMO.TOOLS.TOP_STORE_ITEMS(top_n => ?, days => ?, game_title => ?)
2026-12-15 15:38:41 -08:00 SUCCESS    2096  MCP_CLIENT_ROLE SELECT NEBULA_DEMO.TOOLS.GAME_KPIS(days => ?, game_title => ?)
2026-12-15 15:35:52 -08:00 SUCCESS     538  MCP_CLIENT_ROLE SELECT NEBULA_DEMO.TOOLS.TOP_STORE_ITEMS(top_n => ?, days => ?, game_title => ?)
2026-12-15 15:33:57 -08:00 SUCCESS     943  MCP_CLIENT_ROLE SELECT NEBULA_DEMO.TOOLS.GAME_KPIS(days => ?, game_title => ?)
```

Every tool call runs as `MCP_CLIENT_ROLE`. The two `ACCOUNTADMIN` rows under each `CALL` are the statements inside `RETENTION_BY_PLATFORM`, which runs with owner's rights. That is how the tool reads player-level tables that `MCP_CLIENT_ROLE` can't `SELECT` directly.

## Still to test

- [ ] `retention-by-platform` and the Orbit Gardens `insufficient_data` prompt: capture the answers
- [ ] Connect `ANALYST_MCP` as a second data store and run the Analyst prompt
- [ ] Add a payment method in Snowflake, re-run `uv run demo smoke --server AGENT_MCP`, then connect `AGENT_MCP`
- [ ] Run `scripts/gcp/teardown.sh` for real and record the output
