# Test results

End-to-end run of this repo on a Snowflake trial account and a new Google Cloud project. Project IDs, account names, emails and client IDs are replaced with `<placeholders>`.

| Layer | How it was tested | Result |
| --- | --- | --- |
| Snowflake objects + data | `uv run demo deploy` | Pass |
| MCP over PAT | `uv run demo smoke` | `TOOLS_MCP` pass, `ANALYST_MCP` pass, `AGENT_MCP` blocked on trial (code 399504, see below) |
| Google Cloud setup | `scripts/gcp/setup.sh`, run twice | Pass. First run: 5 changes. Second run: 0 changes |
| Google Cloud state | `scripts/gcp/status.sh` | Pass |
| Teardown plan | `scripts/gcp/teardown.sh --dry-run --delete-project` | Pass. It lists the override, both IAM grants, the budget and the project |
| OAuth from laptop | `uv run demo oauth-smoke` | _pending_ |
| Gemini data store `snowflake-tools` | Console + `status.sh` | _pending_ |
| Gemini prompts | Gemini Enterprise web app + `demo gemini-calls` | _pending_ |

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

## Gemini Enterprise (console)

_Pending. Screenshots go in `docs/images/gemini/`._

| # | File | Shows |
| --- | --- | --- |
| 1 | `01-trial-license.png` | Trial active, 1 seat assigned |
| 2 | `02-app.png` | App overview |
| 3 | `03-mcp-form.png` | Custom MCP server form (host and client ID blurred) |
| 4 | `04-datastore-active.png` | `snowflake-tools` data store, status Active |
| 5 | `05-actions.png` | 3 actions enabled |
| 6 | `06-prompt-game-kpis.png` | Dungeon Bakery answer + tool chip |
| 7 | `07-prompt-top-items.png` | Starlane Racers top items answer |
| 8 | `08-prompt-retention.png` | Android D7 retention answer |
| 9 | `09-prompt-insufficient.png` | Orbit Gardens Console `insufficient_data` answer |
| 10 | `10-prompt-analyst.png` | Analyst SQL answer (if `snowflake-analyst` is connected) |

## Prompts and observed answers

_Pending._

| Prompt | Expected | Observed |
| --- | --- | --- |
| Dungeon Bakery, last 14 days vs prior | `game-kpis`, DAU ~554 → ~775 (+40%) | |
| Starlane Racers top 5 items, 30 days | `top-store-items`, Neon Wings ~$6,650 / 666 units | |
| Starlane Racers retention after patch 2.3 | `retention-by-platform`, Android D7 ~19% vs iOS ~25%, PC ~32% | |
| Orbit Gardens D7 by platform since June 1 | Console flagged `insufficient_data` | |
| Analyst: SQL for revenue by acquisition channel | `liveops-analyst`, SQL on `acquisition_channel` | |

## Snowflake: `demo gemini-calls`

_Pending._
