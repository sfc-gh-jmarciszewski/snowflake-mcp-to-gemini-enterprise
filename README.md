# Snowflake-managed MCP → Gemini Enterprise

A minimal, reproducible end-to-end example that connects **[Gemini Enterprise](https://docs.cloud.google.com/gemini/enterprise/docs)** to **Snowflake** through **[Snowflake-managed MCP servers](https://docs.snowflake.com/en/user-guide/snowflake-cortex/cortex-agents-mcp)**. It covers three patterns:

| MCP server | Tool type | What Gemini gets |
| --- | --- | --- |
| `TOOLS_MCP` | `GENERIC` (2 SQL UDFs + 1 stored procedure) | Fixed, read-only tools that return small JSON results. **Main path.** |
| `ANALYST_MCP` | `CORTEX_ANALYST_MESSAGE` ([Cortex Analyst](https://docs.snowflake.com/en/user-guide/snowflake-cortex/cortex-analyst)) | Text-to-SQL over a [semantic view](https://docs.snowflake.com/en/user-guide/views-semantic/overview). Returns the **generated SQL, not results**. Use it as a connectivity test. |
| `AGENT_MCP` | `CORTEX_AGENT_RUN` ([Cortex Agents](https://docs.snowflake.com/en/user-guide/snowflake-cortex/cortex-agents)) | A Cortex Agent ("Live Ops Copilot") that picks between the tools and Cortex Analyst and answers in prose. Needs a Snowflake account with a payment method (see [Step 2](#step-2-snowflake-deploy-the-demo)). |

The story: **Nebula Forge Games**, a fictional indie studio, runs three live-service games (*Starlane Racers*, *Dungeon Bakery*, *Orbit Gardens*) and wants Gemini to answer live-ops questions. The data (about 20k players, 300k sessions and 40k store purchases over 180 days ending 2026-11-30) is generated locally with a fixed seed. A few signals are planted so every answer has a known right result:

1. *Dungeon Bakery* runs a "Winter Festival" event: DAU is up about 40% in the last 14 days.
2. *Starlane Racers* patch 2.3 (2026-10-02) hurt Android D7 retention (about 30% → 19%); iOS and PC are unchanged.
3. The "Neon Wings" cosmetic is the top-grossing item in *Starlane Racers*.
4. Players acquired through `app_store_feature` bring the most revenue per new player.
5. *Orbit Gardens* has fewer than 10 Console players, so that retention cohort is flagged `insufficient_data`.

![Architecture: Gemini Enterprise calls Snowflake-managed MCP servers over OAuth](docs/architecture.png)

Source: [`docs/architecture.excalidraw`](docs/architecture.excalidraw) (open at [excalidraw.com](https://excalidraw.com) to edit).

## Contents

- [How it works](#how-it-works)
- [Prerequisites](#prerequisites)
- [Setup guide](#setup-guide)
  1. [Clone and configure](#step-1-clone-and-configure)
  2. [Snowflake: deploy the demo](#step-2-snowflake-deploy-the-demo)
  3. [Snowflake: prepare the Gemini sign-in user](#step-3-snowflake-prepare-the-gemini-sign-in-user)
  4. [Google Cloud: run the setup script](#step-4-google-cloud-run-the-setup-script)
  5. [Gemini Enterprise: start the trial and create the app](#step-5-gemini-enterprise-start-the-trial-and-create-the-app)
  6. [Gemini Enterprise: connect the Snowflake MCP server](#step-6-gemini-enterprise-connect-the-snowflake-mcp-server)
  7. [Gemini Enterprise: enable the tools as actions](#step-7-gemini-enterprise-enable-the-tools-as-actions)
  8. [Test in Gemini](#step-8-test-in-gemini)
- [Cleanup](#cleanup)
- [Commands](#commands)
- [Repo layout](#repo-layout)
- [Cost](#cost)
- [Troubleshooting](#troubleshooting)
- [Documentation links](#documentation-links)

## How it works

1. In Gemini Enterprise, each Snowflake MCP server is added as a **[custom MCP server data store](https://docs.cloud.google.com/gemini/enterprise/docs/connectors/custom-mcp-server/set-up-custom-mcp-server)** that uses OAuth 2.0.
2. When the data store is created, you sign in to **[Snowflake OAuth](https://docs.snowflake.com/en/user-guide/oauth-custom)** (the `GEMINI_OAUTH` security integration) as `GEMINI_MCP_USER`. The integration only allows `MCP_CLIENT_ROLE`, so that is the only role Gemini ever gets.
3. Gemini calls the MCP server URL (`https://<org>-<account>.snowflakecomputing.com/api/v2/databases/NEBULA_DEMO/schemas/MCP/mcp-servers/<SERVER>`) over [Streamable HTTP](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports). Snowflake runs the matching UDF, stored procedure, Cortex Analyst or Cortex Agent and returns the result as text.

### Design choices

- **Read-only, fixed tools.** Every tool is annotated [`readOnlyHint: true`](https://modelcontextprotocol.io/specification/2025-11-25/server/tools), so Gemini runs it without asking the user to confirm. No server exposes `SYSTEM_EXECUTE_SQL`.
- **Two tool shapes.** `game-kpis` and `top-store-items` are SQL UDFs that return `VARCHAR` JSON (`config.type: function`). `retention-by-platform` is a stored procedure exposed as a tool (`config.type: procedure`) that `RETURNS VARIANT`. Both reach Gemini as text. See [`CREATE MCP SERVER`](https://docs.snowflake.com/en/sql-reference/sql/create-mcp-server).
- **Helpful errors.** An unknown game returns `"unknown game"` plus the list of valid titles, so the model can correct itself. Retention cohorts under 10 players are returned with `insufficient_data: true` and no percentage.
- **Anchored to the data.** Every tool, verified query and test uses the last date in the data, never `CURRENT_DATE`, so results don't drift.
- **Least privilege.** MCP clients only ever get `MCP_CLIENT_ROLE`. It has `USAGE` on the servers, functions, procedure and agent, and `SELECT` only on `DAILY_GAME_METRICS` and `LIVEOPS_SV`. The tools run with [owner's rights](https://docs.snowflake.com/en/developer-guide/stored-procedure/stored-procedures-rights), so the role never reads player-level rows. `tests/test_tools.py::test_mcp_role_is_least_privilege` checks this.
- **Named, scalar arguments** (`VARCHAR` and `NUMBER`), because that is what `GENERIC` tool `input_schema` maps to.
- **Fully qualified names inside the tools.** An MCP call has no current database.
- **OAuth for Gemini, a PAT for local tests.** The two use separate users, both with `DEFAULT_ROLE = MCP_CLIENT_ROLE`. The [PAT](https://docs.snowflake.com/en/user-guide/programmatic-access-tokens) user is tied to your IP by a [network policy](https://docs.snowflake.com/en/user-guide/network-policies); the Gemini user is not.
- **Scripts where Google allows it, console where it doesn't.** Google offers no API to create a custom MCP data store, because its OAuth check is interactive:

  | Step | How |
  | --- | --- |
  | Snowflake objects, data, MCP servers, OAuth integration | `uv run demo deploy` |
  | Google Cloud APIs, IAM, org policy override, budget alert | `src/setup_gcp.sh` |
  | Gemini Enterprise trial, app, MCP data store, actions | Console |
  | Check the Google Cloud and Gemini state | `src/status_gcp.sh` |
  | Prove Gemini called Snowflake | `uv run demo gemini-calls` |
  | Remove everything | `src/teardown_gcp.sh`, `uv run demo teardown`, and the console (trial) |

## Prerequisites

| What | Notes |
| --- | --- |
| A Snowflake account with `ACCOUNTADMIN` | A [trial](https://signup.snowflake.com/) works for `TOOLS_MCP` and `ANALYST_MCP`. `AGENT_MCP` needs a payment method on the account ([trial accounts](https://docs.snowflake.com/en/user-guide/admin-trial-account)) |
| A Snowflake connection in `~/.snowflake/connections.toml` | `snow connection add` ([Snowflake CLI](https://docs.snowflake.com/en/developer-guide/snowflake-cli/installation)), or edit the file. See [managing connections](https://docs.snowflake.com/en/developer-guide/snowflake-cli/connecting/configure-connections) |
| Python 3.11+ and [uv](https://docs.astral.sh/uv/) | `curl -LsSf https://astral.sh/uv/install.sh \| sh` |
| A Google Cloud project with [billing enabled](https://docs.cloud.google.com/billing/docs/how-to/modify-project), inside an organization | You need **Owner** on the project. To override the org policy in [Step 4](#step-4-google-cloud-run-the-setup-script) you also need **Organization Administrator**, or someone who has it |
| [gcloud CLI](https://docs.cloud.google.com/sdk/docs/install-sdk), [`jq`](https://jqlang.org/), `curl` | `gcloud auth login`, then `gcloud config set project <project-id>`. `brew install jq` |

## Setup guide

All the commands, in order. Each step below explains what they do and what to expect.

```bash
cp .env.example .env && uv sync                 # Step 1: set SNOWFLAKE_* and GCP_PROJECT_ID in .env
uv run demo deploy && uv run demo create-pat    # Step 2
uv run demo smoke && uv run pytest
# Step 3: ALTER USER GEMINI_MCP_USER SET PASSWORD = '...'  (Snowsight, as ACCOUNTADMIN)
uv run demo oauth-smoke
src/setup_gcp.sh                                # Step 4
# Steps 5-7 in the Google Cloud console. For the MCP form values:
uv run demo oauth-info --show-secret
src/status_gcp.sh                               # after Steps 5 and 7
uv run demo gemini-calls                        # Step 8, after asking Gemini the test prompts
```

### Step 1. Clone and configure

Clone this repo, then:

```bash
cp .env.example .env
uv sync
uv run pytest tests/test_data.py   # local only: generator shape, determinism, planted signals
```

Edit `.env`. It is gitignored.

| Variable | Required | Value |
| --- | --- | --- |
| `SNOWFLAKE_CONNECTION_NAME` | yes | Name of a connection in `~/.snowflake/connections.toml` with an admin role (`ACCOUNTADMIN` on a trial) |
| `SNOWFLAKE_HOST` | yes | `<orgname>-<accountname>.snowflakecomputing.com`, with **hyphens, not underscores** ([account identifiers](https://docs.snowflake.com/en/user-guide/admin-account-identifier)). Underscores break MCP connections |
| `MCP_PAT` | written for you | Set by `uv run demo create-pat` in Step 2 |
| `GCP_PROJECT_ID` | yes | Google Cloud project for Gemini Enterprise. Defaults to `gcloud config get-value project` |
| `GE_LOCATION` | no | Gemini Enterprise [multi-region](https://docs.cloud.google.com/gemini/enterprise/docs/locations): `global` (default), `us` or `eu` |
| `BUDGET_USD` | no | Monthly budget alert for the project, default `5` |
| `GE_STRICT_EGRESS` | no | `true` also restricts the project's data connectors to `custom_mcp` and `SNOWFLAKE_HOST` (see [Step 4](#step-4-google-cloud-run-the-setup-script)) |
| `GCP_USER`, `GCP_PROJECT_NUMBER`, `GCP_BILLING_ACCOUNT` | no | Looked up from gcloud when empty |

### Step 2. Snowflake: deploy the demo

```bash
uv run demo deploy            # objects + data load + tools + semantic view + agent + MCP servers + OAuth
uv run demo create-pat        # role-restricted PAT for MCP_SMOKE_USER, written to .env (not printed)
uv run demo smoke             # initialize -> tools/list -> tools/call on all 3 servers
uv run pytest                 # everything: data, tool, grants and MCP tests
```

`deploy` runs [`sql/01`–`08`](#repo-layout) in order and is safe to re-run. It creates the `NEBULA_DEMO` database, an XSMALL warehouse with a [resource monitor](https://docs.snowflake.com/en/user-guide/resource-monitors), the tools, the semantic view, the agent, the three MCP servers, and the `GEMINI_OAUTH` [security integration](https://docs.snowflake.com/en/sql-reference/sql/create-security-integration-oauth-snowflake). The integration's redirect URI is already set to Gemini's, `https://vertexaisearch.cloud.google.com/oauth-redirect`.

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
== AGENT_MCP    tools: ['live-ops-copilot', ...]    -> "Fix Starlane Racers this week, starting with Android retention." ...
```

On a trial account with no payment method, `live-ops-copilot` fails with `Access denied for trial accounts. (code 399504)`, and `tests/test_mcp.py::test_agent_server` fails with it. The other two servers still work, and so does the rest of this guide. After you add a payment method, re-check with `uv run demo smoke --server AGENT_MCP`.

### Step 3. Snowflake: prepare the Gemini sign-in user

1. **Set a password for `GEMINI_MCP_USER`.** In Snowsight, open a SQL worksheet as `ACCOUNTADMIN` and run:

   ```sql
   ALTER USER GEMINI_MCP_USER SET PASSWORD = '<a long password>' MUST_CHANGE_PASSWORD = FALSE;
   ```

   Use 14 or more characters with upper and lower case and a digit ([`ALTER USER`](https://docs.snowflake.com/en/sql-reference/sql/alter-user)). You sign in as this user in the OAuth window, in this step and in Step 6, so Gemini only ever gets `MCP_CLIENT_ROLE`. If Snowflake asks you to set up [MFA](https://docs.snowflake.com/en/user-guide/security-mfa) for this user, go through it.

2. **Check for an account-level network policy.** Gemini calls Snowflake from Google's infrastructure, not from your browser. An [account-level network policy](https://docs.snowflake.com/en/user-guide/network-policies) blocks it, usually reported as `invalid_client` from `/oauth/token-request`. A fresh trial has none. If yours has one, allow Google's egress IPs (routing through Agent Gateway gives you fixed IPs), or put a user-level policy on `GEMINI_MCP_USER` that allows them.

3. **Test the OAuth flow from your laptop:**

   ```bash
   uv run demo oauth-smoke
   ```

   This runs the same authorization-code flow Gemini uses. When the Snowflake login page opens, sign in as **`GEMINI_MCP_USER`**, not your admin user: only it has `MCP_CLIENT_ROLE`. If the browser fills in another login, open the URL the command prints in a private window. It prints the token's role scope and whether a refresh token was issued, and ends with:

   ```
   tools/list over OAuth: ['game-kpis', 'top-store-items', 'retention-by-platform']
   ```

   While it runs, the command adds an `http://localhost` redirect URI to `GEMINI_OAUTH` and sets `OAUTH_ALLOW_NON_TLS_REDIRECT_URI = TRUE`, because Snowflake rejects `http://` redirects otherwise. It reverts both when it exits, even if it fails. If it fails here it will fail in Gemini too, and the error is easier to read here.

### Step 4. Google Cloud: run the setup script

```bash
src/setup_gcp.sh
```

| Step | What it does |
| --- | --- |
| 1. APIs | Enables `discoveryengine`, `orgpolicy`, `cloudresourcemanager`, `cloudbilling`, `billingbudgets` and `serviceusage` |
| 2. IAM | Grants your user [Discovery Engine Editor](https://docs.cloud.google.com/iam/docs/roles-permissions/discoveryengine) (`roles/discoveryengine.editor`) on the project, and Organization Policy Administrator (`roles/orgpolicy.policyAdmin`) on the organization. Google only allows the second role at the organization level |
| 3. Org policy | Sets a project-level [override](https://docs.cloud.google.com/gemini/enterprise/docs/connectors/custom-mcp-server/override-constraint-for-custom-mcp-data-stores) of `constraints/discoveryengine.managed.disableCustomMcpServerConnector` to `enforce: false`. This [managed constraint](https://docs.cloud.google.com/organization-policy/overview) is on by default and blocks every custom MCP data store |
| 4. Budget | Creates a monthly [budget alert](https://docs.cloud.google.com/billing/docs/how-to/budgets) (`BUDGET_USD`, default $5) scoped to the project, with alerts at 50, 90 and 100% |

The script checks each step first and only changes what's missing, so a second run reports `0 change(s)`. Output goes to the terminal and to `logs/gcp-setup-<timestamp>.log`, which is gitignored.

Two more constraints govern custom MCP data stores: [`allowedEgressFqdns`](https://docs.cloud.google.com/gemini/enterprise/docs/connectors/configure-allowed-egress-fqdns) and [`allowedDataSources`](https://docs.cloud.google.com/gemini/enterprise/docs/connectors/configure-allowed-data-sources). They only apply to projects with VPC Service Controls, or to projects listed in their `enforcedProjects` parameter, so the demo doesn't need them. To lock this project's connectors to `custom_mcp` and your Snowflake host anyway, set `GE_STRICT_EGRESS=true` and re-run. That single host covers the MCP, authorization and token URLs.

### Step 5. Gemini Enterprise: start the trial and create the app

In the Google Cloud console:

1. Open **Gemini Enterprise** and start the free trial ([subscriptions and licenses](https://docs.cloud.google.com/gemini/enterprise/docs/licenses)). The trial comes with a pool of seats (50 in our run, for 30 days); you only need one.
2. Use **Google identity** as the [identity provider](https://docs.cloud.google.com/gemini/enterprise/docs/configure-identity-provider).
3. Check that your [edition](https://docs.cloud.google.com/gemini/enterprise/docs/editions) offers **Custom MCP server** data stores.
4. Assign a license to your own user.
5. [Create an app](https://docs.cloud.google.com/gemini/enterprise/docs/create-app), for example `nebula-liveops`, in the location that matches `GE_LOCATION` (`global` by default).

`src/status_gcp.sh` should now list the license and the app.

### Step 6. Gemini Enterprise: connect the Snowflake MCP server

Start with `TOOLS_MCP`. Add `ANALYST_MCP` the same way to compare them, and `AGENT_MCP` once your Snowflake account can run agents. Each server is its own data store.

Get the values for the form:

```bash
uv run demo oauth-info --show-secret
```

This prints the three MCP server URLs, the authorization and token URLs, the client ID and secret ([`SYSTEM$SHOW_OAUTH_CLIENT_SECRETS`](https://docs.snowflake.com/en/sql-reference/functions/system_show_oauth_client_secrets)), and the scope.

Then follow Google's [set up a custom MCP server data store](https://docs.cloud.google.com/gemini/enterprise/docs/connectors/custom-mcp-server/set-up-custom-mcp-server):

1. Open the app, then **Connected data stores** → **New data store**.
2. Search for **Custom MCP server** → **Add MCP server**.
3. Leave **Route egress through Agent Gateway** off.
4. Authentication: **OAuth 2.0**.

   | Field | Value |
   | --- | --- |
   | MCP server URL | `https://<org>-<account>.snowflakecomputing.com/api/v2/databases/NEBULA_DEMO/schemas/MCP/mcp-servers/TOOLS_MCP` |
   | Authorization URL | `https://<org>-<account>.snowflakecomputing.com/oauth/authorize` |
   | Authorization URL parameters | *(empty)* |
   | Token URL | `https://<org>-<account>.snowflakecomputing.com/oauth/token-request` |
   | Client ID / Client secret | from `demo oauth-info --show-secret` |
   | Scopes | `session:role:MCP_CLIENT_ROLE refresh_token` |
   | PKCE | optional |
   | Use HTTP basic auth | on (default) |

   Use **hyphens** in the host. Underscores in the account name break MCP connections.
5. Click **Verify authentication**. A Snowflake sign-in window opens: sign in as `GEMINI_MCP_USER` and approve.
6. Optionally add an **MCP server description**, for example "Nebula Forge Games live-ops tools: game KPIs, top store items and retention by platform."
7. Name the data store, for example `snowflake-tools`, and click **Create**. Gemini adds a suffix: the connector gets its own collection, `snowflake-tools-mcp_<id>`, and its data store is `snowflake-tools-mcp_<id>_mcp_data`.
8. Wait until the status changes from **Creating** to **Active**.

### Step 7. Gemini Enterprise: enable the tools as actions

1. Open the data store → **Actions** → **Reload custom actions**.
2. Select the tools and click **Enable actions**.

The tools are annotated `readOnlyHint: true`, so Gemini runs them without asking you to confirm. Check from the CLI:

```bash
src/status_gcp.sh         # add --raw to also dump each connector's JSON (params reduced to key names)
```

```
== Gemini Enterprise: licenses
   free_trial_gemini: SUBSCRIPTION_TIER_SEARCH_AND_ASSISTANT ACTIVE seats=50 ...
   <you@example.com>: ASSIGNED
== Gemini Enterprise: apps
   nebula-liveops  "nebula-liveops"  SOLUTION_TYPE_SEARCH APP_TYPE_INTRANET  data stores: snowflake-tools-mcp_<id>_mcp_data
== Gemini Enterprise: data stores and connectors
   snowflake-tools-mcp_<id>_mcp_data  "mcp_data"  collection="default_collection"
   connector snowflake-tools-mcp_<id>: source=custom_mcp state=ACTIVE
     enabled actions (3): game-kpis, retention-by-platform, top-store-items
```

With all three servers connected you get one data store and one connector per server. `AGENT_MCP` shows 4 actions: `live-ops-copilot`, plus `ASYNC_AGENT_RUN_STATUS`, `AGENT_RUN_RESULT` and `ASYNC_AGENT_RUN_CANCEL`, which Snowflake adds for agent runs that take longer than about 45 seconds.

### Step 8. Test in Gemini

Ask these in the Gemini Enterprise web app. The app's URL is on its **Overview** page. The data ends on 2026-11-30, so "last 14 days" means the 14 days up to that date.

| Data store | Prompt | Expect |
| --- | --- | --- |
| Tools | "How is Dungeon Bakery doing over the last 14 days compared with the 14 days before?" | Calls `game-kpis`. Average DAU is up about 40% (about 554 → 775), from the Winter Festival event |
| Tools | "What are the top 5 store items in Starlane Racers over the last 30 days?" | Calls `top-store-items`. Neon Wings leads (about $6,650, 666 units) |
| Tools | "Did Starlane Racers retention change by platform for players who signed up after patch 2.3?" | Calls `retention-by-platform` (a stored procedure exposed as a tool) with `signup_after` = `2026-10-02`. Android D7 is about 19%, well below iOS (about 25%) and PC (about 32%) |
| Tools | "What's D7 retention by platform for Orbit Gardens players who signed up since June 1?" | The Console row comes back with `insufficient_data: true` (fewer than 10 players). Gemini should say there are too few players to report it |
| Analyst | "Write the SQL for revenue by acquisition channel over the last 30 days." | Calls `liveops-analyst` and returns a SQL statement on `acquisition_channel`, not numbers |
| Agent | "Which game should we prioritize for a live-ops fix this week, and why?" | Calls `live-ops-copilot`. Answers vary; it usually picks Starlane Racers and cites the Android retention drop |

Then confirm on the Snowflake side that the calls came from Gemini:

```bash
uv run demo gemini-calls
```

This reads [`QUERY_HISTORY_BY_USER`](https://docs.snowflake.com/en/sql-reference/functions/query_history) for `GEMINI_MCP_USER`. Each tool call shows up with role `MCP_CLIENT_ROLE`, for example `SELECT NEBULA_DEMO.TOOLS.GAME_KPIS(...)` or `CALL NEBULA_DEMO.TOOLS.RETENTION_BY_PLATFORM(...)`. The statements inside the procedure show the owner's role, because it runs with owner's rights. Cortex Analyst calls show up as `SYSTEM$VALIDATE_QUERY`.

Recorded results, with screenshots: [docs/testing.md](docs/testing.md).

## Cleanup

1. **Google Cloud.** Remove the apps, data stores, org policy override, IAM grants and budget:

   ```bash
   src/teardown_gcp.sh --dry-run    # shows what would be removed
   src/teardown_gcp.sh              # asks before deleting
   ```

   The script deletes the apps first, because a data store can't be deleted while an app uses it ([delete an app](https://docs.cloud.google.com/gemini/enterprise/docs/delete-app)). Then it deletes each MCP connector's collection, then any data stores that are left. If the API refuses to delete a connector, the script prints where to delete it in the console.
2. **Gemini Enterprise trial.** End it in the console ([subscriptions and licenses](https://docs.cloud.google.com/gemini/enterprise/docs/licenses)). If you don't need the project any more, run `src/teardown_gcp.sh --delete-project` instead of step 1. It asks you to type the project ID, and you can recover the project for 30 days.
3. **Snowflake.** Drop every object the demo created:

   ```bash
   uv run demo teardown
   ```

## Commands

| Command | Does |
| --- | --- |
| `demo generate` | Writes the seeded CSVs to `data/out/` (optional; `deploy` generates in memory) |
| `demo deploy` | Runs `sql/01`–`08` in order and loads the data. Safe to re-run |
| `demo create-pat [--days 7]` | Creates a PAT for `MCP_SMOKE_USER`, restricted to `MCP_CLIENT_ROLE`, and saves it to `.env` |
| `demo smoke [--server TOOLS_MCP]` | Calls the MCP servers the way Gemini does |
| `demo oauth-info [--show-secret]` | Prints the values for the Gemini data store form |
| `demo oauth-smoke` | Runs the OAuth authorization-code flow from localhost, then `tools/list`. Temporarily allows an `http://localhost` redirect on `GEMINI_OAUTH` |
| `demo gemini-calls [--user GEMINI_MCP_USER] [--limit 20]` | Lists recent queries by that user: what Gemini actually called |
| `demo teardown [--yes]` | Drops every Snowflake object the demo created |
| `src/setup_gcp.sh` | Google Cloud: APIs, IAM, org policy override, budget alert. Safe to re-run |
| `src/status_gcp.sh [--raw]` | Google Cloud: read-only report, including Gemini Enterprise licenses, apps and data stores |
| `src/teardown_gcp.sh [--dry-run] [--yes] [--delete-project]` | Google Cloud: removes what `setup_gcp.sh` and the console steps created |

Prefix the `demo` commands with `uv run`.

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
semantic/liveops.yaml      semantic model for Cortex Analyst
src/demo/                  Python package: generator, `demo` CLI, minimal Streamable HTTP MCP client
src/setup_gcp.sh           Google Cloud: APIs, IAM, org policy override, budget alert
src/status_gcp.sh          Google Cloud: read-only report, incl. Gemini Enterprise apps and data stores
src/teardown_gcp.sh        Google Cloud: removes what setup_gcp.sh and the console steps created
src/gcp_env.sh             shared settings (read from .env) and helpers for the *_gcp.sh scripts
tests/                     pytest suites
docs/testing.md            recorded end-to-end test results and screenshots
docs/troubleshooting.md    symptoms, causes and fixes
```

## Cost

| Side | What it costs | Controls |
| --- | --- | --- |
| Snowflake | Small. The build, tests and a few dozen agent calls should be well under 2 credits (an estimate; Snowflake lists no MCP-specific charge). Cortex Analyst and Agent calls are billed as Cortex AI usage | XSMALL warehouse, 60 s auto-suspend, [resource monitor](https://docs.snowflake.com/en/user-guide/resource-monitors) that suspends at 5 credits/month, SQL (not Python) UDFs and procedure |
| Google Cloud | Gemini Enterprise is licensed per seat ([pricing](https://cloud.google.com/gemini-enterprise/pricing)). The 30-day free trial covers this demo | No Cloud Run, VPC or Agent Gateway needed. `setup_gcp.sh` creates a $5 [budget alert](https://docs.cloud.google.com/billing/docs/how-to/budgets). Delete the project when done |

## Troubleshooting

See [docs/troubleshooting.md](docs/troubleshooting.md). The most common problems:

- **"The role MCP_CLIENT_ROLE requested is an invalid role"** at sign-in: you signed in as your admin user. Sign in as `GEMINI_MCP_USER`.
- **Creating the MCP data store is blocked by an org policy:** run `src/setup_gcp.sh`, wait a minute and retry.
- **`Access denied for trial accounts. (code 399504)`** from `live-ops-copilot`: add a payment method in Snowflake, or skip `AGENT_MCP`.
- **Gemini can't connect (503), or `invalid_client`:** check that `SNOWFLAKE_HOST` uses hyphens, and that no account-level network policy blocks Google.

## Documentation links

**Snowflake**

- [Snowflake-managed MCP server](https://docs.snowflake.com/en/user-guide/snowflake-cortex/cortex-agents-mcp) and [`CREATE MCP SERVER`](https://docs.snowflake.com/en/sql-reference/sql/create-mcp-server)
- [BCR-2405: MCP streaming responses for tool calls](https://docs.snowflake.com/en/release-notes/bcr-bundles/un-bundled/bcr-2405)
- [Cortex Agents](https://docs.snowflake.com/en/user-guide/snowflake-cortex/cortex-agents), [Cortex Analyst](https://docs.snowflake.com/en/user-guide/snowflake-cortex/cortex-analyst), [semantic views](https://docs.snowflake.com/en/user-guide/views-semantic/overview)
- [Snowflake OAuth for custom clients](https://docs.snowflake.com/en/user-guide/oauth-custom) and [`CREATE SECURITY INTEGRATION` (Snowflake OAuth)](https://docs.snowflake.com/en/sql-reference/sql/create-security-integration-oauth-snowflake)
- [Programmatic access tokens](https://docs.snowflake.com/en/user-guide/programmatic-access-tokens), [network policies](https://docs.snowflake.com/en/user-guide/network-policies), [MFA](https://docs.snowflake.com/en/user-guide/security-mfa)
- [Caller's and owner's rights procedures](https://docs.snowflake.com/en/developer-guide/stored-procedure/stored-procedures-rights), [resource monitors](https://docs.snowflake.com/en/user-guide/resource-monitors)
- [Account identifiers](https://docs.snowflake.com/en/user-guide/admin-account-identifier), [trial accounts](https://docs.snowflake.com/en/user-guide/admin-trial-account), [Snowflake CLI connections](https://docs.snowflake.com/en/developer-guide/snowflake-cli/connecting/configure-connections)

**Google Cloud and Gemini Enterprise**

- [What is Gemini Enterprise?](https://docs.cloud.google.com/gemini/enterprise/docs), [editions](https://docs.cloud.google.com/gemini/enterprise/docs/editions), [pricing](https://cloud.google.com/gemini-enterprise/pricing)
- [Subscriptions and licenses](https://docs.cloud.google.com/gemini/enterprise/docs/licenses), [identity provider](https://docs.cloud.google.com/gemini/enterprise/docs/configure-identity-provider), [create an app](https://docs.cloud.google.com/gemini/enterprise/docs/create-app), [delete an app](https://docs.cloud.google.com/gemini/enterprise/docs/delete-app), [locations](https://docs.cloud.google.com/gemini/enterprise/docs/locations)
- [Connectors and data stores](https://docs.cloud.google.com/gemini/enterprise/docs/connectors/introduction-to-connectors-and-data-stores), [set up a custom MCP server data store](https://docs.cloud.google.com/gemini/enterprise/docs/connectors/custom-mcp-server/set-up-custom-mcp-server)
- [Override the org policy for custom MCP data stores](https://docs.cloud.google.com/gemini/enterprise/docs/connectors/custom-mcp-server/override-constraint-for-custom-mcp-data-stores), [allowed egress FQDNs](https://docs.cloud.google.com/gemini/enterprise/docs/connectors/configure-allowed-egress-fqdns), [allowed data sources](https://docs.cloud.google.com/gemini/enterprise/docs/connectors/configure-allowed-data-sources)
- [Discovery Engine API reference](https://docs.cloud.google.com/gemini/enterprise/docs/reference/rest) (used by `status_gcp.sh` and `teardown_gcp.sh`), [Discovery Engine IAM roles](https://docs.cloud.google.com/iam/docs/roles-permissions/discoveryengine)
- [Organization Policy overview](https://docs.cloud.google.com/organization-policy/overview), [`gcloud org-policies set-policy`](https://docs.cloud.google.com/sdk/gcloud/reference/org-policies/set-policy)
- [Budgets and budget alerts](https://docs.cloud.google.com/billing/docs/how-to/budgets), [`gcloud billing budgets create`](https://docs.cloud.google.com/sdk/gcloud/reference/billing/budgets/create), [enable billing for a project](https://docs.cloud.google.com/billing/docs/how-to/modify-project)
- [Install the gcloud CLI](https://docs.cloud.google.com/sdk/docs/install-sdk)

**Model Context Protocol**

- [Transports (Streamable HTTP)](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports), [tools and tool annotations](https://modelcontextprotocol.io/specification/2025-11-25/server/tools)

## License

MIT
