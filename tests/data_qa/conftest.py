"""Shared pytest fixtures for Data QA, ETL, and BI verification tests."""

import os
from collections.abc import Generator

import psycopg
import pytest


def get_db_dsn() -> str:
    """Return PostgreSQL connection DSN from environment or local lab defaults."""
    host = os.getenv("PGHOST", "localhost")
    port = os.getenv("PGPORT", "5432")
    dbname = os.getenv("PGDATABASE", "interview_db")
    user = os.getenv("PGUSER", "admin")
    password = os.getenv("PGPASSWORD", "adminpassword")
    return f"postgresql://{user}:{password}@{host}:{port}/{dbname}"


@pytest.fixture(scope="session")
def db_conn() -> Generator[psycopg.Connection, None, None]:
    """Session-scoped read-only/autocommit-off connection for non-destructive checks."""
    with psycopg.connect(get_db_dsn()) as conn:
        yield conn


@pytest.fixture()
def tx_cursor(db_conn: psycopg.Connection) -> Generator[psycopg.Cursor, None, None]:
    """Function-scoped cursor that rolls back all changes after each test."""
    with db_conn.cursor() as cur:
        yield cur
    db_conn.rollback()
