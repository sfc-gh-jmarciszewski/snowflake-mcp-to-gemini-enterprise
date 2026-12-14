"""Snowflake connection + SQL file runner."""
from __future__ import annotations

import os
from pathlib import Path

import snowflake.connector
from dotenv import load_dotenv

ROOT = Path(__file__).resolve().parents[2]
SQL_DIR = ROOT / "sql"
load_dotenv(ROOT / ".env")


def connect():
    name = os.environ.get("SNOWFLAKE_CONNECTION_NAME")
    if not name:
        raise SystemExit("Set SNOWFLAKE_CONNECTION_NAME in .env (see .env.example)")
    return snowflake.connector.connect(connection_name=name)


def run_sql_file(conn, name: str, subs: dict[str, str] | None = None) -> None:
    sql = (SQL_DIR / name).read_text()
    for k, v in (subs or {}).items():
        sql = sql.replace("{{" + k + "}}", v)
    with conn.cursor() as cur:
        for stmt in split_statements(sql):
            cur.execute(stmt)


def split_statements(sql: str) -> list[str]:
    """Split on ';' at end of line, ignoring '--' comment lines and anything inside $$ ... $$."""
    out, buf, in_dollar = [], [], False
    for line in sql.splitlines():
        if not in_dollar and not buf and (not line.strip() or line.strip().startswith("--")):
            continue
        buf.append(line)
        if line.count("$$") % 2:
            in_dollar = not in_dollar
        if not in_dollar and line.split("--")[0].rstrip().endswith(";"):
            out.append("\n".join(buf).rstrip().rstrip(";"))
            buf = []
    if "".join(buf).strip():
        out.append("\n".join(buf))
    return out


def scalar(conn, sql: str, *params):
    with conn.cursor() as cur:
        cur.execute(sql, params)
        return cur.fetchone()[0]
