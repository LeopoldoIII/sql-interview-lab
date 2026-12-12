"""Automated ETL & Data Warehouse Reconciliation Tests."""

from decimal import Decimal
import psycopg


BATCH_ID = "BATCH_2024_03"


def test_staging_completeness_parity(tx_cursor: psycopg.Cursor) -> None:
    """Verify every staging row is accounted for in either fact_sales or etl_rejected_rows."""
    tx_cursor.execute(
        """
        SELECT
            (SELECT COUNT(*) FROM stg.raw_sales WHERE batch_id = %s) AS stg_total,
            (SELECT COUNT(*) FROM dwh.fact_sales WHERE batch_id = %s) AS dwh_loaded,
            (SELECT COUNT(*) FROM dwh.etl_rejected_rows WHERE batch_id = %s) AS dwh_rejected;
        """,
        (BATCH_ID, BATCH_ID, BATCH_ID),
    )
    stg_total, dwh_loaded, dwh_rejected = tx_cursor.fetchone()
    assert stg_total > 0
    assert stg_total == dwh_loaded + dwh_rejected


def test_financial_sum_parity(tx_cursor: psycopg.Cursor) -> None:
    """Verify SUM(amount) of valid deduplicated staging rows equals SUM(sale_amount) in DWH."""
    tx_cursor.execute(
        """
        WITH clean_stg AS (
            SELECT DISTINCT ON (s.source_sale_id)
                s.source_sale_id,
                s.amount
            FROM stg.raw_sales AS s
            INNER JOIN public.employees AS e
                ON s.employee_id = e.employee_id
            WHERE s.batch_id = %s
              AND s.amount IS NOT NULL
              AND s.amount > 0
            ORDER BY s.source_sale_id, s.stg_row_id
        )
        SELECT
            (SELECT COALESCE(SUM(amount), 0.00) FROM clean_stg) AS expected_total,
            (SELECT COALESCE(SUM(sale_amount), 0.00) FROM dwh.fact_sales WHERE batch_id = %s) AS actual_total;
        """,
        (BATCH_ID, BATCH_ID),
    )
    expected_total, actual_total = tx_cursor.fetchone()
    assert expected_total == actual_total
    assert actual_total > Decimal("0.00")


def test_no_duplicate_facts(tx_cursor: psycopg.Cursor) -> None:
    """Verify dwh.fact_sales contains zero duplicate source_sale_id values."""
    tx_cursor.execute(
        """
        SELECT source_sale_id, COUNT(*)
        FROM dwh.fact_sales
        GROUP BY source_sale_id
        HAVING COUNT(*) > 1;
        """
    )
    assert tx_cursor.fetchall() == []


def test_no_orphan_fact_keys(tx_cursor: psycopg.Cursor) -> None:
    """Verify every fact_sales row links to valid dimension surrogate keys."""
    tx_cursor.execute(
        """
        SELECT f.sales_sk
        FROM dwh.fact_sales AS f
        LEFT JOIN dwh.dim_employee AS de ON f.emp_sk = de.emp_sk
        LEFT JOIN dwh.dim_department AS dd ON f.dept_sk = dd.dept_sk
        WHERE de.emp_sk IS NULL OR dd.dept_sk IS NULL;
        """
    )
    assert tx_cursor.fetchall() == []


def test_scd_type2_single_current_version(tx_cursor: psycopg.Cursor) -> None:
    """Verify each employee has at most one active (is_current = TRUE) row in dim_employee."""
    tx_cursor.execute(
        """
        SELECT employee_id, COUNT(*)
        FROM dwh.dim_employee
        WHERE is_current = TRUE
        GROUP BY employee_id
        HAVING COUNT(*) > 1;
        """
    )
    assert tx_cursor.fetchall() == []
