-- Fixed, read-only tools: two scalar SQL UDFs that return JSON text and one stored procedure.
-- * Owner's rights: callers need USAGE on the function or procedure only, never SELECT on raw tables.
-- * An unknown game title returns the list of valid titles.
-- * Fully qualified names everywhere (an MCP call has no current database).
-- * Time windows are anchored to the last day in the data, not CURRENT_DATE.

CREATE OR REPLACE FUNCTION NEBULA_DEMO.TOOLS.GAME_KPIS(GAME_TITLE VARCHAR, DAYS NUMBER)
RETURNS VARCHAR
COMMENT = 'Live-ops KPIs for one game: last N days vs the N days before (1-90)'
AS
$$
WITH ARG AS (
  SELECT UPPER(TRIM(GAME_TITLE)) AS T  -- arguments shadow columns, so qualify every GAMES column
), G AS (
  SELECT gm.GAME_ID, gm.GAME_TITLE AS TITLE FROM NEBULA_DEMO.GAMEDATA.GAMES gm, ARG
  WHERE UPPER(gm.GAME_TITLE) = ARG.T
), P AS (
  SELECT LEAST(GREATEST(COALESCE(DAYS, 14), 1), 90) AS N,
         (SELECT MAX(SESSION_DATE) FROM NEBULA_DEMO.GAMEDATA.SESSIONS) AS MAX_D
), S AS (
  SELECT IFF(s.SESSION_DATE > DATEADD(DAY, -P.N, P.MAX_D), 'recent', 'prior') AS PERIOD,
         s.SESSION_DATE, COUNT(DISTINCT s.PLAYER_ID) AS DAU, COUNT(*) AS SESSIONS, SUM(s.MINUTES) AS MINUTES
  FROM NEBULA_DEMO.GAMEDATA.SESSIONS s, P
  WHERE s.GAME_ID = (SELECT GAME_ID FROM G)
    AND s.SESSION_DATE > DATEADD(DAY, -2 * P.N, P.MAX_D)
  GROUP BY 1, 2
), R AS (
  SELECT IFF(r.PURCHASE_DATE > DATEADD(DAY, -P.N, P.MAX_D), 'recent', 'prior') AS PERIOD,
         SUM(r.PRICE_USD) AS REVENUE
  FROM NEBULA_DEMO.GAMEDATA.STORE_PURCHASES r, P
  WHERE r.GAME_ID = (SELECT GAME_ID FROM G)
    AND r.PURCHASE_DATE > DATEADD(DAY, -2 * P.N, P.MAX_D)
  GROUP BY 1
), K AS (
  SELECT S.PERIOD, AVG(S.DAU) AS AVG_DAU, SUM(S.SESSIONS) / SUM(S.DAU) AS SPP,
         SUM(S.MINUTES) / SUM(S.SESSIONS) AS AVG_MIN, ANY_VALUE(R.REVENUE) AS REVENUE,
         ANY_VALUE(R.REVENUE) / SUM(S.DAU) AS ARPDAU
  FROM S LEFT JOIN R ON R.PERIOD = S.PERIOD
  GROUP BY S.PERIOD
)
SELECT TO_JSON(IFF((SELECT COUNT(*) FROM G) = 0,
  OBJECT_CONSTRUCT('error', 'unknown game',
    'valid_titles', (SELECT ARRAY_AGG(gm.GAME_TITLE) WITHIN GROUP (ORDER BY gm.GAME_ID) FROM NEBULA_DEMO.GAMEDATA.GAMES gm)),
  OBJECT_CONSTRUCT(
    'game', (SELECT TITLE FROM G),
    'days_per_period', (SELECT N FROM P),
    'data_through', (SELECT MAX_D FROM P)::VARCHAR,
    'recent', (SELECT OBJECT_CONSTRUCT('avg_dau', ROUND(AVG_DAU, 1), 'sessions_per_player', ROUND(SPP, 2),
                 'avg_session_minutes', ROUND(AVG_MIN, 1), 'revenue_usd', ROUND(REVENUE, 2),
                 'arpdau_usd', ROUND(ARPDAU, 3)) FROM K WHERE PERIOD = 'recent'),
    'prior', (SELECT OBJECT_CONSTRUCT('avg_dau', ROUND(AVG_DAU, 1), 'sessions_per_player', ROUND(SPP, 2),
                 'avg_session_minutes', ROUND(AVG_MIN, 1), 'revenue_usd', ROUND(REVENUE, 2),
                 'arpdau_usd', ROUND(ARPDAU, 3)) FROM K WHERE PERIOD = 'prior'),
    'dau_change_pct', (SELECT ROUND(100 * (MAX(IFF(PERIOD = 'recent', AVG_DAU, NULL))
                                         / MAX(IFF(PERIOD = 'prior', AVG_DAU, NULL)) - 1), 1) FROM K))))
$$;
GRANT USAGE ON FUNCTION NEBULA_DEMO.TOOLS.GAME_KPIS(VARCHAR, NUMBER) TO ROLE MCP_CLIENT_ROLE;

CREATE OR REPLACE FUNCTION NEBULA_DEMO.TOOLS.TOP_STORE_ITEMS(GAME_TITLE VARCHAR, DAYS NUMBER, TOP_N NUMBER)
RETURNS VARCHAR
COMMENT = 'Top store items for one game by revenue over the last N days (1-180), with units'
AS
$$
WITH ARG AS (
  SELECT UPPER(TRIM(GAME_TITLE)) AS T  -- arguments shadow columns, so qualify every GAMES column
), G AS (
  SELECT gm.GAME_ID, gm.GAME_TITLE AS TITLE FROM NEBULA_DEMO.GAMEDATA.GAMES gm, ARG
  WHERE UPPER(gm.GAME_TITLE) = ARG.T
), P AS (
  SELECT LEAST(GREATEST(COALESCE(DAYS, 30), 1), 180) AS N,
         LEAST(GREATEST(COALESCE(TOP_N, 5), 1), 20) AS K,
         (SELECT MAX(PURCHASE_DATE) FROM NEBULA_DEMO.GAMEDATA.STORE_PURCHASES) AS MAX_D
), I AS (
  SELECT r.ITEM_NAME, ANY_VALUE(r.ITEM_TYPE) AS ITEM_TYPE, COUNT(*) AS UNITS, SUM(r.PRICE_USD) AS REVENUE
  FROM NEBULA_DEMO.GAMEDATA.STORE_PURCHASES r, P
  WHERE r.GAME_ID = (SELECT GAME_ID FROM G) AND r.PURCHASE_DATE > DATEADD(DAY, -P.N, P.MAX_D)
  GROUP BY r.ITEM_NAME
  QUALIFY ROW_NUMBER() OVER (ORDER BY SUM(r.PRICE_USD) DESC) <= ANY_VALUE(P.K)
)
SELECT TO_JSON(IFF((SELECT COUNT(*) FROM G) = 0,
  OBJECT_CONSTRUCT('error', 'unknown game',
    'valid_titles', (SELECT ARRAY_AGG(gm.GAME_TITLE) WITHIN GROUP (ORDER BY gm.GAME_ID) FROM NEBULA_DEMO.GAMEDATA.GAMES gm)),
  OBJECT_CONSTRUCT(
    'game', (SELECT TITLE FROM G),
    'days', (SELECT N FROM P),
    'data_through', (SELECT MAX_D FROM P)::VARCHAR,
    'items', (SELECT ARRAY_AGG(OBJECT_CONSTRUCT('item', ITEM_NAME, 'type', ITEM_TYPE, 'units', UNITS,
                                                'revenue_usd', ROUND(REVENUE, 2)))
                       WITHIN GROUP (ORDER BY REVENUE DESC) FROM I))))
$$;
GRANT USAGE ON FUNCTION NEBULA_DEMO.TOOLS.TOP_STORE_ITEMS(VARCHAR, NUMBER, NUMBER) TO ROLE MCP_CLIENT_ROLE;

-- Retention: Dn = share of signups with a session exactly n days after signup. Each Dn counts
-- only signups with a full n-day window before the last day in the data. Cohorts smaller than
-- MIN_COHORT (10) are returned with insufficient_data = true and no percentage.
CREATE OR REPLACE PROCEDURE NEBULA_DEMO.TOOLS.RETENTION_BY_PLATFORM(GAME_TITLE VARCHAR, SIGNUP_AFTER VARCHAR)
RETURNS VARIANT
LANGUAGE SQL
COMMENT = 'D1/D7/D30 retention % per platform for one game, for players who signed up on or after a date'
EXECUTE AS OWNER
AS
$$
DECLARE
  gid NUMBER;
  since DATE;
  result VARIANT;
BEGIN
  SELECT MAX(g.GAME_ID) INTO :gid FROM NEBULA_DEMO.GAMEDATA.GAMES g WHERE UPPER(g.GAME_TITLE) = UPPER(TRIM(:GAME_TITLE));
  IF (gid IS NULL) THEN
    SELECT OBJECT_CONSTRUCT('error', 'unknown game',
             'valid_titles', ARRAY_AGG(GAME_TITLE) WITHIN GROUP (ORDER BY GAME_ID))
      INTO :result FROM NEBULA_DEMO.GAMEDATA.GAMES;
    RETURN result;
  END IF;
  since := COALESCE(TRY_TO_DATE(:SIGNUP_AFTER), '1900-01-01'::DATE);
  SELECT R INTO :result FROM (
  WITH MX AS (
    SELECT MAX(SESSION_DATE) AS MAX_D FROM NEBULA_DEMO.GAMEDATA.SESSIONS
  ), C AS (
    SELECT p.PLAYER_ID, p.PLATFORM, p.SIGNUP_DATE, d.N
    FROM NEBULA_DEMO.GAMEDATA.PLAYERS p, MX, (SELECT COLUMN1 AS N FROM VALUES (1), (7), (30)) d
    WHERE p.GAME_ID = :gid AND p.SIGNUP_DATE >= :since AND p.SIGNUP_DATE <= DATEADD(DAY, -d.N, MX.MAX_D)
  ), H AS (
    SELECT DISTINCT s.PLAYER_ID, DATEDIFF(DAY, p.SIGNUP_DATE, s.SESSION_DATE) AS N
    FROM NEBULA_DEMO.GAMEDATA.SESSIONS s
    JOIN NEBULA_DEMO.GAMEDATA.PLAYERS p ON p.PLAYER_ID = s.PLAYER_ID
    WHERE p.GAME_ID = :gid AND DATEDIFF(DAY, p.SIGNUP_DATE, s.SESSION_DATE) IN (1, 7, 30)
  ), A AS (
    SELECT C.PLATFORM, C.N, COUNT(*) AS COHORT, COUNT(H.PLAYER_ID) AS RETAINED
    FROM C LEFT JOIN H ON H.PLAYER_ID = C.PLAYER_ID AND H.N = C.N
    GROUP BY 1, 2
  ), PL AS (
    SELECT PLATFORM,
           OBJECT_CONSTRUCT_KEEP_NULL(
             'platform', PLATFORM,
             'insufficient_data', BOOLOR_AGG(COHORT < 10),
             'd1_cohort', MAX(IFF(N = 1, COHORT, NULL)),
             'd1_retention_pct', MAX(IFF(N = 1 AND COHORT >= 10, ROUND(100 * RETAINED / COHORT, 1), NULL)),
             'd7_cohort', MAX(IFF(N = 7, COHORT, NULL)),
             'd7_retention_pct', MAX(IFF(N = 7 AND COHORT >= 10, ROUND(100 * RETAINED / COHORT, 1), NULL)),
             'd30_cohort', MAX(IFF(N = 30, COHORT, NULL)),
             'd30_retention_pct', MAX(IFF(N = 30 AND COHORT >= 10, ROUND(100 * RETAINED / COHORT, 1), NULL))) AS OBJ
    FROM A GROUP BY PLATFORM
  )
  SELECT OBJECT_CONSTRUCT(
           'game', (SELECT GAME_TITLE FROM NEBULA_DEMO.GAMEDATA.GAMES WHERE GAME_ID = :gid),
           'signup_after', :since::VARCHAR,
           'data_through', (SELECT MAX_D FROM MX)::VARCHAR,
           'min_cohort', 10,
           'platforms', ARRAY_AGG(OBJ) WITHIN GROUP (ORDER BY PLATFORM)) AS R
  FROM PL);
  RETURN result;
END;
$$;
GRANT USAGE ON PROCEDURE NEBULA_DEMO.TOOLS.RETENTION_BY_PLATFORM(VARCHAR, VARCHAR) TO ROLE MCP_CLIENT_ROLE;
