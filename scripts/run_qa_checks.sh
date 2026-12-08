#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Automated Data QA Regression Check Runner
# Runs repeatable SQL assertions against PostgreSQL 16 (interview_db / qa_lab).
# ==============================================================================

CONTAINER_NAME="sql_interview_postgres"
DB_USER="admin"
DB_NAME="interview_db"

echo "🔍 Running Data QA Regression Suite against ${CONTAINER_NAME} (${DB_NAME})..."

docker exec -i "${CONTAINER_NAME}" psql -U "${DB_USER}" -d "${DB_NAME}" -v ON_ERROR_STOP=1 <<'SQL'
-- 1. Execute ETL Stored Procedure
CALL qa_lab.sp_load_staging_to_fact();

-- 2. Run Automated Assertions
DO $$
DECLARE
    v_fact_count   INT;
    v_audit_count  INT;
    v_orphan_count INT;
    v_neg_count    INT;
    v_bonus_null   DECIMAL(10, 2);
    v_view_depts   INT;
BEGIN
    -- Assertion 1: Expected 4 clean, deduplicated rows in fact_sales_dwh
    SELECT COUNT(fact_sale_id) INTO v_fact_count FROM qa_lab.fact_sales_dwh;
    IF v_fact_count <> 4 THEN
        RAISE EXCEPTION 'FAIL [ETL Row Count]: Expected 4 rows in fact_sales_dwh, got %', v_fact_count;
    END IF;

    -- Assertion 2: No orphaned employee_id in fact_sales_dwh
    SELECT COUNT(f.fact_sale_id) INTO v_orphan_count
    FROM qa_lab.fact_sales_dwh AS f
    WHERE NOT EXISTS (
        SELECT 1 FROM public.employees AS e WHERE e.employee_id = f.employee_id
    );
    IF v_orphan_count <> 0 THEN
        RAISE EXCEPTION 'FAIL [Referential Integrity]: Found % orphaned rows in fact_sales_dwh', v_orphan_count;
    END IF;

    -- Assertion 3: No negative or NULL amounts in fact_sales_dwh
    SELECT COUNT(fact_sale_id) INTO v_neg_count
    FROM qa_lab.fact_sales_dwh
    WHERE amount IS NULL OR amount <= 0;
    IF v_neg_count <> 0 THEN
        RAISE EXCEPTION 'FAIL [Domain Validity]: Found % invalid amounts in fact_sales_dwh', v_neg_count;
    END IF;

    -- Assertion 4: Audit trigger recorded at least 4 INSERT events
    SELECT COUNT(audit_id) INTO v_audit_count
    FROM qa_lab.sales_audit_log
    WHERE action_type = 'INSERT';
    IF v_audit_count < 4 THEN
        RAISE EXCEPTION 'FAIL [Trigger Audit]: Expected >= 4 INSERT audit rows, got %', v_audit_count;
    END IF;

    -- Assertion 5: Bonus function handles NULL input safely
    SELECT qa_lab.fn_calculate_bonus(80000.00, NULL) INTO v_bonus_null;
    IF v_bonus_null IS DISTINCT FROM 0.00 THEN
        RAISE EXCEPTION 'FAIL [Function Boundary]: Expected 0.00 for NULL sales, got %', v_bonus_null;
    END IF;

    -- Assertion 6: BI View preserves all 5 departments (including Marketing with 0 employees)
    SELECT COUNT(department_id) INTO v_view_depts FROM qa_lab.vw_department_kpi_summary;
    IF v_view_depts <> 5 THEN
        RAISE EXCEPTION 'FAIL [BI View]: Expected 5 departments in vw_department_kpi_summary, got %', v_view_depts;
    END IF;

    RAISE NOTICE 'PASS: All 6 Data QA assertions succeeded!';
END;
$$;
SQL

echo "✅ Data QA Regression Suite completed successfully."
