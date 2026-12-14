-- One MCP server per pattern, so each Gemini data store tests exactly one thing.
-- CREATE OR REPLACE drops grants, so the GRANT follows each CREATE in this file.
-- No SYSTEM_EXECUTE_SQL tool anywhere: clients can't run arbitrary SQL.

-- 1) Custom tools: two UDFs and a stored procedure (the main path)
CREATE OR REPLACE MCP SERVER NEBULA_DEMO.MCP.TOOLS_MCP FROM SPECIFICATION $$
tools:
  - name: "game-kpis"
    title: "Game KPIs"
    identifier: "NEBULA_DEMO.TOOLS.GAME_KPIS"
    type: "GENERIC"
    description: "Live-ops KPIs for one game (Starlane Racers, Dungeon Bakery, Orbit Gardens): avg DAU, sessions per player, avg session minutes, revenue and ARPDAU for the last N days compared with the N days before."
    annotations: {readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false}
    config:
      type: "function"
      warehouse: "NEBULA_WH"
      query_timeout: 60
      input_schema:
        type: "object"
        properties:
          game_title: {type: "string", description: "Starlane Racers, Dungeon Bakery or Orbit Gardens"}
          days: {type: "number", description: "Days per period, 1-90"}
        required: ["game_title", "days"]
  - name: "top-store-items"
    title: "Top store items"
    identifier: "NEBULA_DEMO.TOOLS.TOP_STORE_ITEMS"
    type: "GENERIC"
    description: "Store items in one game ranked by revenue over the last N days, with units sold."
    annotations: {readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false}
    config:
      type: "function"
      warehouse: "NEBULA_WH"
      query_timeout: 60
      input_schema:
        type: "object"
        properties:
          game_title: {type: "string", description: "Starlane Racers, Dungeon Bakery or Orbit Gardens"}
          days: {type: "number", description: "Days to look back, 1-180"}
          top_n: {type: "number", description: "Number of items, 1-20"}
        required: ["game_title", "days", "top_n"]
  - name: "retention-by-platform"
    title: "Retention by platform"
    identifier: "NEBULA_DEMO.TOOLS.RETENTION_BY_PLATFORM"
    type: "GENERIC"
    description: "D1/D7/D30 retention percent per platform for one game, for players who signed up on or after a date. Cohorts under 10 players are flagged insufficient_data."
    annotations: {readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false}
    config:
      type: "procedure"
      warehouse: "NEBULA_WH"
      query_timeout: 60
      input_schema:
        type: "object"
        properties:
          game_title: {type: "string", description: "Starlane Racers, Dungeon Bakery or Orbit Gardens"}
          signup_after: {type: "string", description: "Signup date lower bound, YYYY-MM-DD"}
        required: ["game_title", "signup_after"]
$$;
GRANT USAGE ON MCP SERVER NEBULA_DEMO.MCP.TOOLS_MCP TO ROLE MCP_CLIENT_ROLE;

-- 2) Cortex Analyst only (returns generated SQL text, not results)
CREATE OR REPLACE MCP SERVER NEBULA_DEMO.MCP.ANALYST_MCP FROM SPECIFICATION $$
tools:
  - name: "liveops-analyst"
    title: "Live-ops text-to-SQL"
    identifier: "NEBULA_DEMO.GAMEDATA.LIVEOPS_SV"
    type: "CORTEX_ANALYST_MESSAGE"
    description: "Generates SQL for questions about daily revenue, DAU, minutes and new players by game, platform, country and acquisition channel. Returns the SQL statement, not query results."
$$;
GRANT USAGE ON MCP SERVER NEBULA_DEMO.MCP.ANALYST_MCP TO ROLE MCP_CLIENT_ROLE;

-- 3) Cortex Agent (recommended for open-ended questions)
CREATE OR REPLACE MCP SERVER NEBULA_DEMO.MCP.AGENT_MCP FROM SPECIFICATION $$
tools:
  - name: "live-ops-copilot"
    title: "Live Ops Copilot"
    identifier: "NEBULA_DEMO.AGENTS.LIVEOPS_AGENT"
    type: "CORTEX_AGENT_RUN"
    description: "Answers live-ops questions for Nebula Forge Games: KPIs, store items, retention by platform, and revenue or DAU breakdowns."
    annotations: {readOnlyHint: true, destructiveHint: false, idempotentHint: false, openWorldHint: false}
$$;
GRANT USAGE ON MCP SERVER NEBULA_DEMO.MCP.AGENT_MCP TO ROLE MCP_CLIENT_ROLE;
