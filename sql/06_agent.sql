CREATE OR REPLACE AGENT NEBULA_DEMO.AGENTS.LIVEOPS_AGENT
  COMMENT = 'Live Ops Copilot: answers live-ops questions with 3 custom tools + Cortex Analyst'
  PROFILE = '{"display_name": "Live Ops Copilot"}'
  FROM SPECIFICATION
$$
models:
  orchestration: auto
orchestration:
  budget:
    seconds: 60
    tokens: 20000
instructions:
  response: >
    Be concise (under 150 words). Say which tool produced each number.
    If a cohort is flagged insufficient_data, say there are too few players to report it.
  orchestration: >
    Games are Starlane Racers, Dungeon Bakery and Orbit Gardens.
    Use game_kpis to compare a game's recent DAU, engagement and revenue with the period before.
    Use top_store_items for best-selling store items in one game.
    Use retention_by_platform for D1/D7/D30 retention by platform for players who signed up after a date.
    Use liveops_analyst for other questions about revenue, DAU, minutes or new players by date,
    game, platform, country or acquisition channel.
    For prioritization questions, check game_kpis for every game and retention_by_platform for any game with a drop.
tools:
  - tool_spec:
      type: generic
      name: game_kpis
      description: A game's avg DAU, sessions per player, avg session minutes, revenue and ARPDAU, last N days vs the N days before.
      input_schema:
        type: object
        properties:
          game_title: {type: string, description: "Starlane Racers, Dungeon Bakery or Orbit Gardens"}
          days: {type: number, description: "Days per period, 1-90"}
        required: [game_title, days]
  - tool_spec:
      type: generic
      name: top_store_items
      description: Top store items in one game ranked by revenue over the last N days, with units sold.
      input_schema:
        type: object
        properties:
          game_title: {type: string, description: "Starlane Racers, Dungeon Bakery or Orbit Gardens"}
          days: {type: number, description: "Days to look back, 1-180"}
          top_n: {type: number, description: "Number of items, 1-20"}
        required: [game_title, days, top_n]
  - tool_spec:
      type: generic
      name: retention_by_platform
      description: D1/D7/D30 retention percent per platform for one game, for players who signed up on or after a date.
      input_schema:
        type: object
        properties:
          game_title: {type: string, description: "Starlane Racers, Dungeon Bakery or Orbit Gardens"}
          signup_after: {type: string, description: "Signup date lower bound, YYYY-MM-DD"}
        required: [game_title, signup_after]
  - tool_spec:
      type: cortex_analyst_text_to_sql
      name: liveops_analyst
      description: Revenue, DAU, minutes and new players by date, game, platform, country and acquisition channel (aggregated data).
tool_resources:
  game_kpis:
    type: function
    identifier: NEBULA_DEMO.TOOLS.GAME_KPIS
    execution_environment: {type: warehouse, warehouse: NEBULA_WH}
  top_store_items:
    type: function
    identifier: NEBULA_DEMO.TOOLS.TOP_STORE_ITEMS
    execution_environment: {type: warehouse, warehouse: NEBULA_WH}
  retention_by_platform:
    type: procedure
    identifier: NEBULA_DEMO.TOOLS.RETENTION_BY_PLATFORM
    execution_environment: {type: warehouse, warehouse: NEBULA_WH}
  liveops_analyst:
    semantic_view: NEBULA_DEMO.GAMEDATA.LIVEOPS_SV
    execution_environment: {type: warehouse, warehouse: NEBULA_WH, query_timeout: 60}
$$;

GRANT USAGE ON AGENT NEBULA_DEMO.AGENTS.LIVEOPS_AGENT TO ROLE MCP_CLIENT_ROLE;
