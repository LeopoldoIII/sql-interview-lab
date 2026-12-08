-- ============================================================================
-- Data QA, ETL & Stored Procedures Practice Script
-- Companion to: docs/DATA_QA_GUIDE.md
-- Prerequisite: Run sql_init/02_qa_etl_objects.sql first.
-- ============================================================================

-- ============================================================================
-- LEVEL 0: SQL Fundamentals Warm-Up
-- ============================================================================
-- If SELECT, WHERE, JOIN, or GROUP BY feel unfamiliar, start with
-- docs/SQL_GUIDE.md (Modules 1 to 3) and sql_practice.sql first.


-- ============================================================================
-- LEVEL 1: Data Quality & Referential Integrity Checks (Staging Inspection)
-- ============================================================================

-- 1.1 Completeness & Validity: Find rows with NULL or non-positive amounts
SELECT
    s.raw_sale_id,
    s.source_tx_id,
    s.employee_id,
    s.amount,
    s.sale_date
FROM qa_lab.stg_sales_raw AS s
WHERE s.amount IS NULL
   OR s.amount <= 0;

-- 1.2 Uniqueness: Find duplicate transaction IDs in staging
SELECT
    s.source_tx_id,
    COUNT(s.raw_sale_id) AS occurrence_count
FROM qa_lab.stg_sales_raw AS s
GROUP BY s.source_tx_id
HAVING COUNT(s.raw_sale_id) > 1;

-- 1.3 Referential Integrity: Find orphaned records (employee_id missing in employees)
SELECT
    s.raw_sale_id,
    s.source_tx_id,
    s.employee_id AS invalid_employee_id
FROM qa_lab.stg_sales_raw AS s
WHERE NOT EXISTS (
    SELECT 1
    FROM public.employees AS e
    WHERE e.employee_id = s.employee_id
);

-- 1.4 Format Standardization Check: Detect leading/trailing spaces or inconsistent casing
SELECT
    s.raw_sale_id,
    s.region AS raw_region,
    INITCAP(TRIM(s.region)) AS expected_clean_region
FROM qa_lab.stg_sales_raw AS s
WHERE s.region IS DISTINCT FROM INITCAP(TRIM(s.region));


-- ============================================================================
-- LEVEL 2: Testing Stored Procedures, Triggers, Functions & Views
-- ============================================================================

-- 2.1 Arrange & Act: Run the ETL Stored Procedure
CALL qa_lab.sp_load_staging_to_fact();

-- 2.2 Assert Target State: Verify only valid, deduplicated, trimmed rows were loaded
SELECT
    f.fact_sale_id,
    f.source_tx_id,
    f.employee_id,
    f.amount,
    f.sale_date,
    f.region
FROM qa_lab.fact_sales_dwh AS f
ORDER BY f.fact_sale_id;

-- 2.3 Assert Idempotency: Calling the Stored Procedure twice must NOT duplicate rows
CALL qa_lab.sp_load_staging_to_fact();

SELECT COUNT(f.fact_sale_id) AS expected_four_rows
FROM qa_lab.fact_sales_dwh AS f;

-- 2.4 Assert Trigger Side Effects: Verify audit log captured all INSERTs
SELECT
    a.audit_id,
    a.fact_sale_id,
    a.action_type,
    a.old_amount,
    a.new_amount,
    a.changed_by
FROM qa_lab.sales_audit_log AS a
ORDER BY a.audit_id;

-- 2.5 Test Trigger on UPDATE: Update one row and verify OLD -> NEW audit entry
UPDATE qa_lab.fact_sales_dwh
SET amount = 1600.00
WHERE source_tx_id = 'TX-1001';

SELECT
    a.audit_id,
    a.fact_sale_id,
    a.action_type,
    a.old_amount,
    a.new_amount
FROM qa_lab.sales_audit_log AS a
WHERE a.action_type = 'UPDATE';

-- 2.6 Test Function with Boundary Cases (Happy Path, Zero, Negative, NULL, Cap)
SELECT
    qa_lab.fn_calculate_bonus(80000.00, 10000.00) AS happy_path_500,
    qa_lab.fn_calculate_bonus(10000.00, 100000.00) AS capped_at_20pct_2000,
    qa_lab.fn_calculate_bonus(80000.00, 0.00) AS zero_sales_0,
    qa_lab.fn_calculate_bonus(80000.00, -500.00) AS negative_sales_0,
    qa_lab.fn_calculate_bonus(80000.00, NULL) AS null_sales_0;

-- 2.7 Test BI View: Verify Marketing (0 employees) still appears with 0.00 sales
SELECT
    v.department_id,
    v.department_name,
    v.employee_count,
    v.total_sales_count,
    v.total_sales_amount
FROM qa_lab.vw_department_kpi_summary AS v;


-- ============================================================================
-- LEVEL 3: Source-to-Target Data Reconciliation
-- ============================================================================

-- 3.1 Aggregate Reconciliation: Compare valid Staging totals vs. Target DWH totals
WITH ValidStaging AS (
    SELECT DISTINCT ON (s.source_tx_id)
        s.source_tx_id,
        s.employee_id,
        s.amount,
        s.sale_date,
        INITCAP(TRIM(s.region)) AS region
    FROM qa_lab.stg_sales_raw AS s
    WHERE s.amount IS NOT NULL
      AND s.amount > 0
      AND EXISTS (
          SELECT 1 FROM public.employees AS e WHERE e.employee_id = s.employee_id
      )
    ORDER BY s.source_tx_id, s.raw_sale_id ASC
)
SELECT
    (SELECT COUNT(vs.source_tx_id) FROM ValidStaging AS vs) AS expected_row_count,
    (SELECT COUNT(f.fact_sale_id) FROM qa_lab.fact_sales_dwh AS f) AS actual_row_count,
    (SELECT COALESCE(SUM(vs.amount), 0.00) FROM ValidStaging AS vs) AS expected_total_amount,
    (SELECT COALESCE(SUM(f.amount), 0.00) FROM qa_lab.fact_sales_dwh AS f) AS actual_total_amount;

-- 3.2 Row-Level Diff: Find any amount mismatch between ValidStaging and Target DWH
WITH ValidStaging AS (
    SELECT DISTINCT ON (s.source_tx_id)
        s.source_tx_id,
        s.employee_id,
        s.amount,
        s.sale_date,
        INITCAP(TRIM(s.region)) AS region
    FROM qa_lab.stg_sales_raw AS s
    WHERE s.amount IS NOT NULL
      AND s.amount > 0
      AND EXISTS (
          SELECT 1 FROM public.employees AS e WHERE e.employee_id = s.employee_id
      )
    ORDER BY s.source_tx_id, s.raw_sale_id ASC
)
SELECT
    COALESCE(vs.source_tx_id, f.source_tx_id) AS source_tx_id,
    vs.amount AS staging_amount,
    f.amount  AS target_amount
FROM ValidStaging AS vs
FULL OUTER JOIN qa_lab.fact_sales_dwh AS f
    ON vs.source_tx_id = f.source_tx_id
WHERE vs.amount IS DISTINCT FROM f.amount
   OR vs.region IS DISTINCT FROM f.region;


-- ============================================================================
-- LEVEL 4: Execution Plans & Query Performance Review
-- ============================================================================

-- 4.1 Inspect execution plan for a date-range lookup (SARGable predicate)
EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT)
SELECT
    f.fact_sale_id,
    f.source_tx_id,
    f.amount
FROM qa_lab.fact_sales_dwh AS f
WHERE f.sale_date >= '2024-03-01'
  AND f.sale_date < '2024-04-01';

-- 4.2 Add a B-Tree index on sale_date and re-run EXPLAIN ANALYZE to compare
CREATE INDEX IF NOT EXISTS idx_fact_sales_dwh_sale_date
    ON qa_lab.fact_sales_dwh (sale_date);

EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT)
SELECT
    f.fact_sale_id,
    f.source_tx_id,
    f.amount
FROM qa_lab.fact_sales_dwh AS f
WHERE f.sale_date >= '2024-03-01'
  AND f.sale_date < '2024-04-01';
