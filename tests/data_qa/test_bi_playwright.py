"""Playwright + Python E2E BI Reconciliation Test.

Demonstrates how a Data QA Engineer uses Playwright to verify that metrics
rendered in a BI web UI match the PostgreSQL Source of Truth.
"""

from decimal import Decimal
from pathlib import Path

import psycopg
from playwright.sync_api import sync_playwright


DASHBOARD_PATH = Path(__file__).parent / "bi_dashboard_sample.html"


def test_bi_dashboard_matches_postgres_source_of_truth(tx_cursor: psycopg.Cursor) -> None:
    """Assert BI HTML table rows and KPI cards match public.mv_department_kpi."""
    tx_cursor.execute(
        """
        SELECT department_name, headcount, total_payroll, total_sales_amount
        FROM public.mv_department_kpi
        ORDER BY department_id;
        """
    )
    db_rows = {
        name: {
            "headcount": int(headcount),
            "payroll": Decimal(str(payroll)),
            "sales": Decimal(str(sales)),
        }
        for name, headcount, payroll, sales in tx_cursor.fetchall()
    }

    expected_total_sales = sum(row["sales"] for row in db_rows.values())
    expected_total_headcount = sum(row["headcount"] for row in db_rows.values())

    with sync_playwright() as p:
        browser = p.chromium.launch(headless=True)
        page = browser.new_page()
        page.goto(DASHBOARD_PATH.resolve().as_uri())

        ui_total_sales = Decimal(page.get_by_test_id("total-company-sales").inner_text().strip())
        ui_total_headcount = int(page.get_by_test_id("total-headcount").inner_text().strip())

        assert ui_total_sales == expected_total_sales
        assert ui_total_headcount == expected_total_headcount

        for dept_name, expected in db_rows.items():
            row_locator = page.locator(f'tr[data-dept="{dept_name}"]')
            assert row_locator.count() == 1, f"Missing BI row for department: {dept_name}"

            ui_headcount = int(row_locator.locator(".headcount").inner_text().strip())
            ui_payroll = Decimal(row_locator.locator(".payroll").inner_text().strip())
            ui_sales = Decimal(row_locator.locator(".sales").inner_text().strip())

            assert ui_headcount == expected["headcount"], f"Headcount mismatch for {dept_name}"
            assert ui_payroll == expected["payroll"], f"Payroll mismatch for {dept_name}"
            assert ui_sales == expected["sales"], f"Sales mismatch for {dept_name}"

        browser.close()
