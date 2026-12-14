import os

import pytest

from demo.sf import connect  # noqa: F401  (loads .env)


@pytest.fixture(scope="session")
def conn():
    if not os.environ.get("SNOWFLAKE_CONNECTION_NAME"):
        pytest.skip("SNOWFLAKE_CONNECTION_NAME not set")
    c = connect()
    c.cursor().execute("USE WAREHOUSE NEBULA_WH")
    yield c
    c.close()
