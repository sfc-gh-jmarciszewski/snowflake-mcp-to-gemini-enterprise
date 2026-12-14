# Troubleshooting

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| Gemini: 503 or "can't connect" | Underscore in the host, or TLS/IPv4 issue | Use `<org>-<account>` with hyphens. Check `openssl s_client -connect <host>:443 -servername <host> -showcerts` |
| `invalid_client` from `/oauth/token-request` | Wrong client secret, **or a network policy blocked Google** | Re-copy from `demo oauth-info --show-secret`; check account/user network policies |
| `invalid_scope` | The scope Gemini sent isn't accepted | Use `session:role:MCP_CLIENT_ROLE refresh_token`. If it still fails, use `session:role:all refresh_token`; the user's `DEFAULT_ROLE` (`MCP_CLIENT_ROLE`) still applies |
| Consent screen rejects the role | Signed in as a user without `MCP_CLIENT_ROLE`, or as an admin (privileged roles are blocked by default) | Sign in as `GEMINI_MCP_USER` |
| Session fails to start | User has no `DEFAULT_WAREHOUSE` | `ALTER USER GEMINI_MCP_USER SET DEFAULT_WAREHOUSE = NEBULA_WH` |
| `tools/list` is empty or a tool is missing | Missing `USAGE` on the server, function, procedure or agent; `CREATE OR REPLACE MCP SERVER` drops grants | Re-run `uv run demo deploy` (each server's grant follows its CREATE) |
| Tool call errors with "Unknown function" or object not found | Non-qualified names inside a UDF or procedure | Always use `DB.SCHEMA.OBJECT` (an MCP call has no current database) |
| Local PAT call returns 401 or network policy error | `MCP_SMOKE_USER`'s network policy doesn't include your current IP | Re-run `uv run demo deploy` (it refreshes the allowed IP), then `demo create-pat` |
| Client error parsing the `tools/call` response | Client didn't send `Accept: application/json, text/event-stream` | Snowflake streams `tools/call` replies as SSE (BCR-2405); send both types |
| Agent answer arrives as a run handle | Run took longer than about 45 s and was moved to the background | Poll with `ASYNC_AGENT_RUN_STATUS` / `AGENT_RUN_RESULT`, or keep questions narrow |
| Analyst tool "doesn't return numbers" | Expected: `CORTEX_ANALYST_MESSAGE` returns SQL only | Use `AGENT_MCP` for answers |
| Procedure tool call fails or returns nothing useful | The procedure returns a table, or the `USAGE` grant doesn't match its signature | A procedure tool must return a scalar (`RETURNS VARIANT` or `VARCHAR`), not a table. Grant on the full signature: `GRANT USAGE ON PROCEDURE NEBULA_DEMO.TOOLS.RETENTION_BY_PLATFORM(VARCHAR, VARCHAR) ...` |
| Tool returns `"unknown game"` | Title misspelled | The reply lists the valid titles; the model normally retries with one of them |
