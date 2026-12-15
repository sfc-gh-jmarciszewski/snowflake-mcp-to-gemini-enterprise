# Gemini Enterprise setup (Google Cloud side)

Do this after `uv run demo deploy` and `uv run demo smoke` pass on the Snowflake side. `TOOLS_MCP` is all you need to start. `AGENT_MCP` fails on a trial account until you add a payment method (see [troubleshooting](troubleshooting.md)), so you can connect it later.

What's scripted and what isn't:

| Step | How |
| --- | --- |
| Enable APIs, IAM, org policy override, budget alert | `scripts/gcp/setup.sh` |
| Start the Gemini Enterprise trial, create the app | Console |
| Create the custom MCP data store (OAuth sign-in), enable actions | Console. Google offers no API for this because the OAuth check is interactive |
| Check what exists and its state | `scripts/gcp/status.sh` |
| Prove Gemini called Snowflake | `uv run demo gemini-calls` |
| Remove everything | Console (trial) + `scripts/gcp/teardown.sh` |

## 0. Before you start

- **Tools:** the [gcloud CLI](https://cloud.google.com/sdk/docs/install), signed in (`gcloud auth login`), plus `jq` and `curl`.
- **A Google Cloud project with billing enabled**, inside an organization. You need **Owner** on the project. To change the org policy you also need **Organization Administrator** (or someone who has it). See section 1.
- **Snowflake network policy.** Gemini calls Snowflake from Google's infrastructure, not from your browser. If your account has an **account-level** network policy, Gemini will be blocked. This usually shows up as `invalid_client` from `/oauth/token-request`. A fresh trial has no such policy. If yours does, either add Google's egress IPs (you get fixed IPs by routing through Agent Gateway), or set a user-level policy on `GEMINI_MCP_USER` that allows them.
- **Password for the Gemini user.** In Snowsight, as `ACCOUNTADMIN`, run `ALTER USER GEMINI_MCP_USER SET PASSWORD = '...'`. You sign in as this user in the OAuth consent window, so Gemini only ever gets `MCP_CLIENT_ROLE`.
- **Check OAuth from your laptop first:**
  ```bash
  uv run demo oauth-smoke     # sign in as GEMINI_MCP_USER; ends with "tools/list over OAuth: [...]"
  ```
  This is the authorization-code flow Gemini uses. If it fails here, it will fail in Gemini too, and the error is easier to read here.

## 1. Scripted setup

Set the Google Cloud values in `.env` (see `.env.example`). Only `GCP_PROJECT_ID` is required. The account, project number, organization and billing account are looked up with gcloud.

```bash
scripts/gcp/setup.sh
```

| Step | What it does |
| --- | --- |
| 1. APIs | Enables `discoveryengine`, `orgpolicy`, `cloudresourcemanager`, `cloudbilling`, `billingbudgets` and `serviceusage` |
| 2. IAM | Grants your user **Discovery Engine Editor** (`roles/discoveryengine.editor`) on the project, and **Organization Policy Administrator** (`roles/orgpolicy.policyAdmin`). Google only allows the second role at the organization level |
| 3. Org policy | Sets a **project-level** override for `constraints/discoveryengine.managed.disableCustomMcpServerConnector` to `enforce: false`. This managed constraint is on by default and denies every custom MCP data store |
| 4. Budget | Creates a monthly budget alert (`BUDGET_USD`, default $5) scoped to the project, with alerts at 50, 90 and 100% |

The script is safe to re-run: a second run reports `0 change(s)`. Output goes to the terminal and to `logs/gcp-setup-<timestamp>.log`, which is gitignored.

Two more constraints govern custom MCP data stores: `discoveryengine.managed.allowedDataSources` and `discoveryengine.managed.allowedEgressFqdns`. They only apply to projects with VPC Service Controls, or to projects listed in their `enforcedProjects` parameter, so the demo doesn't need them. To lock this project's connectors to `custom_mcp` and your Snowflake host anyway, set `GE_STRICT_EGRESS=true` and re-run. That single host covers the MCP, authorization and token URLs.

## 2. Start the trial and create the app (console)

1. In the Google Cloud console, open **Gemini Enterprise** and start the free trial. Use **Google identity** as the identity provider. The trial comes with a pool of seats (50 in our run, for 30 days); you only need one.
2. Check that your edition offers **Custom MCP server** data stores.
3. Assign the license to your own user.
4. Create an app, for example `nebula-liveops`, in the `global` location (it must match `GE_LOCATION`).

`scripts/gcp/status.sh` should now list the license and the app.

## 3. Create the data store (once per server)

Start with `TOOLS_MCP`. Add `ANALYST_MCP` if you want to compare the two, and `AGENT_MCP` once your Snowflake account can run agents.

Get the values for the form:

```bash
uv run demo oauth-info --show-secret
```

This prints the MCP server URLs, the authorization URL (`https://<host>/oauth/authorize`), the token URL (`https://<host>/oauth/token-request`), the client ID and secret, and the scope `session:role:MCP_CLIENT_ROLE refresh_token`.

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
7. Name the data store (for example `snowflake-tools`) and click **Create**. Gemini adds a suffix: the connector gets its own collection, `snowflake-tools-mcp_<id>`, and its data store is `snowflake-tools-mcp_<id>_mcp_data`.
8. Wait until the status changes from **Creating** to **Active**.

`sql/08_oauth.sql` already sets the Gemini redirect URI, `https://vertexaisearch.cloud.google.com/oauth-redirect`, on the `GEMINI_OAUTH` integration.

## 4. Enable actions

1. Open the data store → **Actions** → **Reload custom actions**.
2. Select the tools and click **Enable actions**.

The tools are annotated `readOnlyHint: true`, so Gemini runs them without asking you to confirm.

Check from the CLI:

```bash
scripts/gcp/status.sh
```

Expect output like this (`--raw` also prints each connector's enabled tools):

```
== Gemini Enterprise: licenses
   free_trial_gemini: SUBSCRIPTION_TIER_SEARCH_AND_ASSISTANT ACTIVE seats=50 ...
   <you@example.com>: ASSIGNED
== Gemini Enterprise: apps
   nebula-liveops  "nebula-liveops"  SOLUTION_TYPE_SEARCH APP_TYPE_INTRANET  data stores: snowflake-tools-mcp_<id>_mcp_data
== Gemini Enterprise: data stores and connectors
   snowflake-tools-mcp_<id>_mcp_data  "mcp_data"  collection="default_collection"
     connector: source=custom_mcp state=ACTIVE actions=ACTIVE
```

## 5. Test prompts

Ask these in the Gemini Enterprise web app (the app's URL is on its **Overview** page). The data ends on 2026-11-30, so "last 14 days" means the 14 days up to that date.

| Data store | Prompt | Expect |
| --- | --- | --- |
| Tools | "How is Dungeon Bakery doing over the last 14 days compared with the 14 days before?" | Calls `game-kpis`. Average DAU is up about 40% (about 554 → 775), from the Winter Festival event |
| Tools | "What are the top 5 store items in Starlane Racers over the last 30 days?" | Calls `top-store-items`. Neon Wings leads (about $6,650, 666 units) |
| Tools | "Did Starlane Racers retention change by platform for players who signed up after patch 2.3?" | Calls `retention-by-platform` (a stored procedure exposed as a tool) with `signup_after` = `2026-10-02`. Android D7 is about 19%, well below iOS (about 25%) and PC (about 32%) |
| Tools | "What's D7 retention by platform for Orbit Gardens players who signed up since June 1?" | The Console row comes back with `insufficient_data: true` (fewer than 10 players). Gemini should say there are too few players to report it |
| Agent | "Which game should we prioritize for a live-ops fix this week, and why?" | Calls `live-ops-copilot`. Answers vary; it usually picks Starlane Racers and cites the Android retention drop |
| Analyst | "Write the SQL for revenue by acquisition channel over the last 30 days." | Calls `liveops-analyst` and returns a SQL statement on `acquisition_channel`, not numbers |

Then confirm on the Snowflake side that the calls came from Gemini:

```bash
uv run demo gemini-calls
```

Each tool call shows up as a query by `GEMINI_MCP_USER` with role `MCP_CLIENT_ROLE`, for example `SELECT NEBULA_DEMO.TOOLS.GAME_KPIS(...)` or `CALL NEBULA_DEMO.TOOLS.RETENTION_BY_PLATFORM(...)`. Cortex Analyst calls show up as `SYSTEM$VALIDATE_QUERY`.

Recorded results are in [testing.md](testing.md).

## 6. Cleanup

1. Remove the apps, data stores, org policy override, IAM grants and budget:
   ```bash
   scripts/gcp/teardown.sh --dry-run    # shows what would be removed
   scripts/gcp/teardown.sh              # asks before deleting
   ```
   The script deletes the apps first, because a data store can't be deleted while an app uses it. Then it deletes each MCP connector's collection, then any data stores that are left. If the API refuses to delete a connector, the script prints where to delete it in the console.
2. End the Gemini Enterprise trial in the console. If you don't need the project any more, run `scripts/gcp/teardown.sh --delete-project` instead of step 1. It asks you to type the project ID, and you can recover the project for 30 days.
3. On the Snowflake side: `uv run demo teardown`.
