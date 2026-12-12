-- ============================================================================
-- Data QA, ETL Reconciliation & Database Objects - Practice Script
-- ============================================================================
-- Run blocks individually in PGWeb (http://localhost:8081) or via psql:
-- docker exec -it sql_interview_postgres psql -U admin -d interview_db
-- ============================================================================

-- ============================================================================
-- MODULE 1: STAGING DATA QUALITY AUDITS (stg.raw_sales)
-- ============================================================================

-- 1.1 Classify every staging row as VALID or with its specific defect reason
SELECT
    s.stg_row_id,
    s.source_sale_id,
    s.employee_id,
    TRIM(s.raw_employee_name) AS cleaned_name,
    s.amount,
    CASE
        WHEN s.amount IS NULL OR s.amount <= 0 THEN 'INVALID_AMOUNT'
        WHEN e.employee_id IS NULL THEN 'ORPHAN_EMPLOYEE_ID'
        WHEN COUNT(*) OVER (PARTITION BY s.source_sale_id) > 1 THEN 'DUPLICATE_SOURCE_SALE_ID'
        ELSE 'VALID'
    END AS qa_status
FROM stg.raw_sales AS s
LEFT JOIN public.employees AS e
    ON s.employee_id = e.employee_id
ORDER BY s.stg_row_id;

-- ============================================================================
-- MODULE 2: SOURCE-TO-TARGET RECONCILIATION (stg -> dwh)
-- ============================================================================

-- 2.1 Completeness parity: stg_total must equal dwh_loaded + dwh_rejected
WITH counts AS (
    SELECT
        (SELECT COUNT(*) FROM stg.raw_sales WHERE batch_id = 'BATCH_2024_03') AS stg_total,
        (SELECT COUNT(*) FROM dwh.fact_sales WHERE batch_id = 'BATCH_2024_03') AS dwh_loaded,
        (SELECT COUNT(*) FROM dwh.etl_rejected_rows WHERE batch_id = 'BATCH_2024_03') AS dwh_rejected
)
SELECT
    stg_total,
    dwh_loaded,
    dwh_rejected,
    (stg_total - (dwh_loaded + dwh_rejected)) AS unexplained_diff
FROM counts;

-- 2.2 Financial SUM parity between clean staging rows and dwh.fact_sales
WITH clean_stg AS (
    SELECT DISTINCT ON (s.source_sale_id)
        s.source_sale_id,
        s.amount
    FROM stg.raw_sales AS s
    INNER JOIN public.employees AS e
        ON s.employee_id = e.employee_id
    WHERE s.batch_id = 'BATCH_2024_03'
      AND s.amount IS NOT NULL
      AND s.amount > 0
    ORDER BY s.source_sale_id, s.stg_row_id
)
SELECT
    (SELECT COALESCE(SUM(amount), 0.00) FROM clean_stg) AS expected_total,
    (SELECT COALESCE(SUM(sale_amount), 0.00) FROM dwh.fact_sales WHERE batch_id = 'BATCH_2024_03') AS actual_total;

-- 2.3 Row-level diff using EXCEPT (should return 0 rows)
SELECT DISTINCT ON (s.source_sale_id)
    s.source_sale_id,
    s.amount
FROM stg.raw_sales AS s
INNER JOIN public.employees AS e
    ON s.employee_id = e.employee_id
WHERE s.batch_id = 'BATCH_2024_03'
  AND s.amount IS NOT NULL
  AND s.amount > 0
ORDER BY s.source_sale_id, s.stg_row_id
EXCEPT
SELECT
    f.source_sale_id,
    f.sale_amount
FROM dwh.fact_sales AS f
WHERE f.batch_id = 'BATCH_2024_03';

-- 2.4 SCD Type 2 invariant check (must return 0 rows)
SELECT
    employee_id,
    COUNT(*) AS active_versions
FROM dwh.dim_employee
WHERE is_current = TRUE
GROUP BY employee_id
HAVING COUNT(*) > 1;

-- ============================================================================
-- MODULE 3: DATABASE OBJECTS TESTING
-- ============================================================================

-- 3.1 Reporting View & Materialized View
SELECT
    employee_id,
    employee_name,
    department_name,
    total_transactions,
    total_sales_amount
FROM public.vw_employee_sales_summary
ORDER BY total_sales_amount DESC, employee_id;

SELECT
    department_id,
    department_name,
    headcount,
    total_payroll,
    total_sales_count,
    total_sales_amount
FROM public.mv_department_kpi
ORDER BY department_id;

-- 3.2 Function boundary checks
SELECT
    e.employee_id,
    e.first_name,
    e.salary,
    public.fn_calculate_employee_bonus(e.employee_id) AS computed_bonus
FROM public.employees AS e
ORDER BY e.employee_id;

SELECT public.fn_calculate_employee_bonus(-1) AS unknown_employee_bonus;

-- 3.3 Trigger verification inside a safe rolled-back transaction
BEGIN;
INSERT INTO public.sales (employee_id, amount, sale_date)
VALUES (1, 999.99, '2024-04-01');

SELECT audit_id, sale_id, operation, old_amount, new_amount, changed_by
FROM public.sales_audit_log
ORDER BY audit_id DESC
LIMIT 1;
ROLLBACK;

-- 3.4 Stored Procedure idempotency test
CALL public.sp_load_fact_sales('BATCH_2024_03');
SELECT COUNT(*) AS fact_rows FROM dwh.fact_sales WHERE batch_id = 'BATCH_2024_03';
SELECT COUNT(*) AS rejected_rows FROM dwh.etl_rejected_rows WHERE batch_id = 'BATCH_2024_03';

-- ============================================================================
-- MODULE 4: EXECUTION PLANS & SARGABILITY (EXPLAIN ANALYZE)
-- ============================================================================

-- 4.1 SARGable predicate (can leverage idx_sales_employee_date)
EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT)
SELECT
    e.first_name,
    s.amount,
    s.sale_date
FROM public.employees AS e
INNER JOIN public.sales AS s
    ON e.employee_id = s.employee_id
WHERE s.employee_id = 6
  AND s.sale_date >= '2024-01-01'
  AND s.sale_date < '2024-03-01';

-- 4.2 Non-SARGable anti-pattern (function on column blocks index range scan)
EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT)
SELECT
    e.first_name,
    s.amount,
    s.sale_date
FROM public.employees AS e
INNER JOIN public.sales AS s
    ON e.employee_id = s.employee_id
WHERE s.employee_id = 6
  AND EXTRACT(YEAR FROM s.sale_date) = 2024;
