# Gemini Enterprise setup (Google Cloud side)

Do this after `uv run demo deploy` and `uv run demo smoke` pass on the Snowflake side.

## 0. Before you start

- **Snowflake network policy.** Gemini calls Snowflake from Google's infrastructure, not your browser. If your account has an **account-level** network policy, Gemini will be blocked (often reported as `invalid_client` from `/oauth/token-request`). A fresh trial has none. If yours does, either add Google's egress IPs (you get fixed IPs by routing through Agent Gateway) or set a user-level policy on `GEMINI_MCP_USER` that allows them.
- **Password for the Gemini user.** In Snowsight, as `ACCOUNTADMIN`, set a password for `GEMINI_MCP_USER` (or run `ALTER USER GEMINI_MCP_USER SET PASSWORD = '...'`). You sign in as this user in the OAuth consent window, so Gemini only ever gets `MCP_CLIENT_ROLE`.
- **Values for the form:**
  ```bash
  uv run demo oauth-info --show-secret
  ```
  This prints the MCP server URLs, the authorization URL (`https://<host>/oauth/authorize`), the token URL (`https://<host>/oauth/token-request`), the client ID and secret, and the scope `session:role:MCP_CLIENT_ROLE refresh_token`.

## 1. Project and trial

1. Create a new Google Cloud project with billing enabled. Set a budget alert (for example, $5).
2. Open **Gemini Enterprise** in the console and start the free trial with **1 seat**. Check that your edition offers **Custom MCP server** data stores.
3. Give your user **Discovery Engine Editor** (`roles/discoveryengine.editor`).

## 2. Organization policy (only if creation is blocked)

Custom MCP data stores are governed by organization policy constraints. If creation is blocked:

- Override the constraint that blocks custom MCP data store creation.
- Add `<org>-<account>.snowflakecomputing.com` to the **allowed egress FQDNs**. That one host covers the MCP, authorization and token URLs.
- If project-level enforcement or VPC Service Controls is on, add `custom_mcp` to the allowed data sources.

## 3. Create the data store (once per server)

Start with `TOOLS_MCP`, then repeat for `AGENT_MCP` and `ANALYST_MCP` if you want to compare them.

1. Gemini Enterprise → **Apps** → create or open an app → **Connected data stores** → **New data store**.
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
7. Choose the multi-region location (`global` or `us`), name the data store (for example `snowflake-tools`), and click **Create**.
8. Wait until the status changes from **Creating** to **Active**.

The Gemini redirect URI `https://vertexaisearch.cloud.google.com/oauth-redirect` is already set on the `GEMINI_OAUTH` integration by `sql/08_oauth.sql`.

## 4. Enable actions

1. Open the data store → **Actions** → **Refresh custom actions**.
2. Select the tools and click **Enable actions**.

Because the tools are annotated `readOnlyHint: true`, Gemini runs them without a confirmation prompt.

## 5. Test prompts

The data ends on 2026-11-30, so "last 14 days" means the 14 days up to that date.

| Data store | Prompt | Expect |
| --- | --- | --- |
| Tools | "How is Dungeon Bakery doing over the last 14 days compared with the 14 days before?" | Calls `game-kpis`. Average DAU is up about 40% (about 554 → 775), from the Winter Festival event |
| Tools | "What are the top 5 store items in Starlane Racers over the last 30 days?" | Calls `top-store-items`. Neon Wings leads (about $6,650, 666 units) |
| Tools | "Did Starlane Racers retention change by platform for players who signed up after patch 2.3?" | Calls `retention-by-platform` (a stored procedure exposed as a tool) with `signup_after` = `2026-10-02`. Android D7 is about 19%, well below iOS (about 25%) and PC (about 32%) |
| Agent | "Which game should we prioritize for a live-ops fix this week, and why?" | Calls `live-ops-copilot`. Answers vary; it usually picks Starlane Racers and cites the Android retention drop |
| Analyst | "Write the SQL for revenue by acquisition channel over the last 30 days." | Calls `liveops-analyst` and returns a SQL statement on `acquisition_channel`, not numbers |

If you ask about Orbit Gardens retention, the Console row comes back with `insufficient_data: true` (fewer than 10 players), and Gemini should say there are too few players to report it.

## 6. Cleanup

1. Delete the data stores, then the app.
2. End the trial, or shut down the project (**IAM & Admin → Settings → Shut down**).
3. On the Snowflake side: `uv run demo teardown`.
