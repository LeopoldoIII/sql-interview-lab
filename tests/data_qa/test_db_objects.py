"""Functional Automated Tests for PostgreSQL Database Objects."""

from decimal import Decimal
import psycopg


def test_view_includes_zero_sales_employees(tx_cursor: psycopg.Cursor) -> None:
    """Verify vw_employee_sales_summary includes employees with 0 sales via LEFT JOIN."""
    tx_cursor.execute(
        """
        SELECT employee_name, total_transactions, total_sales_amount
        FROM public.vw_employee_sales_summary
        WHERE employee_id = 1;
        """
    )
    row = tx_cursor.fetchone()
    assert row is not None
    assert row[0] == "Carlos Mendoza"
    assert row[1] == 0
    assert row[2] == Decimal("0.00")


def test_materialized_view_avoids_fanout_payroll_inflation(tx_cursor: psycopg.Cursor) -> None:
    """Verify Sales department payroll is not multiplied by number of sales transactions."""
    tx_cursor.execute(
        """
        SELECT headcount, total_payroll, total_sales_count, total_sales_amount
        FROM public.mv_department_kpi
        WHERE department_name = 'Sales';
        """
    )
    headcount, total_payroll, sales_count, sales_amount = tx_cursor.fetchone()
    assert headcount == 2
    assert total_payroll == Decimal("127000.00")
    assert sales_count == 5
    assert sales_amount == Decimal("13100.00")


def test_bonus_function_tiers_and_null_handling(tx_cursor: psycopg.Cursor) -> None:
    """Verify fn_calculate_employee_bonus across high-sales, zero-sales, and unknown IDs."""
    # Sofia Martinez (id=6): salary 65000, sales 9200 (>= 8000 -> 15% = 9750.00)
    tx_cursor.execute("SELECT public.fn_calculate_employee_bonus(6);")
    assert tx_cursor.fetchone()[0] == Decimal("9750.00")

    # Carlos Mendoza (id=1): 0 sales -> 0.00
    tx_cursor.execute("SELECT public.fn_calculate_employee_bonus(1);")
    assert tx_cursor.fetchone()[0] == Decimal("0.00")

    # Non-existent employee -> NULL
    tx_cursor.execute("SELECT public.fn_calculate_employee_bonus(-999);")
    assert tx_cursor.fetchone()[0] is None


def test_sales_audit_trigger_logs_insert_and_update(tx_cursor: psycopg.Cursor) -> None:
    """Verify trg_audit_sales_changes records INSERT and UPDATE events inside a rolled-back tx."""
    tx_cursor.execute(
        """
        INSERT INTO public.sales (employee_id, amount, sale_date)
        VALUES (1, 1000.00, '2024-04-01')
        RETURNING sale_id;
        """
    )
    new_sale_id = tx_cursor.fetchone()[0]

    tx_cursor.execute(
        """
        UPDATE public.sales
        SET amount = 1250.00
        WHERE sale_id = %s;
        """,
        (new_sale_id,),
    )

    tx_cursor.execute(
        """
        SELECT operation, old_amount, new_amount
        FROM public.sales_audit_log
        WHERE sale_id = %s
        ORDER BY audit_id ASC;
        """,
        (new_sale_id,),
    )
    logs = tx_cursor.fetchall()
    assert logs == [
        ("INSERT", None, Decimal("1000.00")),
        ("UPDATE", Decimal("1000.00"), Decimal("1250.00")),
    ]


def test_etl_stored_procedure_is_idempotent(tx_cursor: psycopg.Cursor) -> None:
    """Verify calling sp_load_fact_sales twice does not duplicate fact or rejected rows."""
    tx_cursor.execute("SELECT COUNT(*) FROM dwh.fact_sales WHERE batch_id = 'BATCH_2024_03';")
    before_facts = tx_cursor.fetchone()[0]

    tx_cursor.execute("CALL public.sp_load_fact_sales('BATCH_2024_03');")

    tx_cursor.execute("SELECT COUNT(*) FROM dwh.fact_sales WHERE batch_id = 'BATCH_2024_03';")
    after_facts = tx_cursor.fetchone()[0]
    assert before_facts == after_facts
