-- ============================================================================
-- Data QA, ETL/DWH & Database Objects Lab - Schema & Seed Extension
-- ============================================================================
-- Target Engine: PostgreSQL 16 (interview_db)
-- Purpose: Extends public schema with Views, Materialized Views, Functions,
--          Stored Procedures, Triggers, Audit Logs, plus stg (Staging) and
--          dwh (Data Warehouse Star Schema) layers for Data QA practice.
-- ============================================================================

-- 1. Create Dedicated Schemas for ETL Staging & Data Warehouse Layers
CREATE SCHEMA IF NOT EXISTS stg;
CREATE SCHEMA IF NOT EXISTS dwh;

-- ============================================================================
-- 2. REPORTING VIEWS & MATERIALIZED VIEWS (public schema)
-- ============================================================================

-- 2.1 View: Employee Sales Summary (Used for BI reporting & reconciliation)
-- Accounts for employees with 0 sales via LEFT JOIN + COALESCE
CREATE OR REPLACE VIEW public.vw_employee_sales_summary AS
SELECT
    e.employee_id,
    e.first_name || ' ' || e.last_name AS employee_name,
    d.department_name,
    e.salary,
    COUNT(s.sale_id) AS total_transactions,
    COALESCE(SUM(s.amount), 0.00) AS total_sales_amount
FROM public.employees AS e
INNER JOIN public.departments AS d
    ON e.department_id = d.department_id
LEFT JOIN public.sales AS s
    ON e.employee_id = s.employee_id
GROUP BY
    e.employee_id,
    e.first_name,
    e.last_name,
    d.department_name,
    e.salary;

-- 2.2 Materialized View: Department KPI Snapshot
-- Includes Marketing (0 employees, 0 sales) via LEFT JOIN
DROP MATERIALIZED VIEW IF EXISTS public.mv_department_kpi;
CREATE MATERIALIZED VIEW public.mv_department_kpi AS
SELECT
    d.department_id,
    d.department_name,
    COUNT(DISTINCT e.employee_id) AS headcount,
    COALESCE(SUM(DISTINCT e.salary), 0.00) AS total_payroll_approx,
    COUNT(s.sale_id) AS total_sales_count,
    COALESCE(SUM(s.amount), 0.00) AS total_sales_amount
FROM public.departments AS d
LEFT JOIN public.employees AS e
    ON d.department_id = e.department_id
LEFT JOIN public.sales AS s
    ON e.employee_id = s.employee_id
GROUP BY
    d.department_id,
    d.department_name
ORDER BY
    d.department_id;

-- Fix total_payroll_approx fan-out trap: demonstrate accurate pre-aggregated CTE
DROP MATERIALIZED VIEW IF EXISTS public.mv_department_kpi;
CREATE MATERIALIZED VIEW public.mv_department_kpi AS
WITH dept_payroll AS (
    SELECT
        e.department_id,
        COUNT(e.employee_id) AS headcount,
        COALESCE(SUM(e.salary), 0.00) AS total_payroll
    FROM public.employees AS e
    GROUP BY e.department_id
),
dept_sales AS (
    SELECT
        e.department_id,
        COUNT(s.sale_id) AS total_sales_count,
        COALESCE(SUM(s.amount), 0.00) AS total_sales_amount
    FROM public.employees AS e
    INNER JOIN public.sales AS s
        ON e.employee_id = s.employee_id
    GROUP BY e.department_id
)
SELECT
    d.department_id,
    d.department_name,
    COALESCE(dp.headcount, 0) AS headcount,
    COALESCE(dp.total_payroll, 0.00) AS total_payroll,
    COALESCE(ds.total_sales_count, 0) AS total_sales_count,
    COALESCE(ds.total_sales_amount, 0.00) AS total_sales_amount
FROM public.departments AS d
LEFT JOIN dept_payroll AS dp
    ON d.department_id = dp.department_id
LEFT JOIN dept_sales AS ds
    ON d.department_id = ds.department_id
ORDER BY
    d.department_id;

-- ============================================================================
-- 3. AUDIT LOG TABLE & TRIGGER (public schema)
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.sales_audit_log (
    audit_id SERIAL PRIMARY KEY,
    sale_id INT NOT NULL,
    operation VARCHAR(10) NOT NULL CHECK (operation IN ('INSERT', 'UPDATE', 'DELETE')),
    old_amount DECIMAL(10, 2),
    new_amount DECIMAL(10, 2),
    changed_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    changed_by TEXT NOT NULL DEFAULT CURRENT_USER
);

CREATE OR REPLACE FUNCTION public.fn_audit_sales_changes()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        INSERT INTO public.sales_audit_log (sale_id, operation, old_amount, new_amount)
        VALUES (NEW.sale_id, 'INSERT', NULL, NEW.amount);
        RETURN NEW;
    ELSIF TG_OP = 'UPDATE' THEN
        INSERT INTO public.sales_audit_log (sale_id, operation, old_amount, new_amount)
        VALUES (NEW.sale_id, 'UPDATE', OLD.amount, NEW.amount);
        RETURN NEW;
    ELSIF TG_OP = 'DELETE' THEN
        INSERT INTO public.sales_audit_log (sale_id, operation, old_amount, new_amount)
        VALUES (OLD.sale_id, 'DELETE', OLD.amount, NULL);
        RETURN OLD;
    END IF;
    RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS trg_audit_sales_changes ON public.sales;
CREATE TRIGGER trg_audit_sales_changes
AFTER INSERT OR UPDATE OR DELETE ON public.sales
FOR EACH ROW
EXECUTE FUNCTION public.fn_audit_sales_changes();

-- ============================================================================
-- 4. BUSINESS LOGIC FUNCTION (public schema)
-- ============================================================================

-- Calculates an employee's annual bonus based on total sales:
--   >= 8000 -> 15% of salary
--   >= 3000 -> 10% of salary
--   > 0     -> 5% of salary
--   0       -> 0.00
-- Returns NULL if employee_id does not exist.
CREATE OR REPLACE FUNCTION public.fn_calculate_employee_bonus(p_employee_id INT)
RETURNS DECIMAL(10, 2)
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
    v_salary DECIMAL(10, 2);
    v_total_sales DECIMAL(10, 2);
BEGIN
    SELECT e.salary
    INTO v_salary
    FROM public.employees AS e
    WHERE e.employee_id = p_employee_id;

    IF NOT FOUND THEN
        RETURN NULL;
    END IF;

    SELECT COALESCE(SUM(s.amount), 0.00)
    INTO v_total_sales
    FROM public.sales AS s
    WHERE s.employee_id = p_employee_id;

    IF v_total_sales >= 8000.00 THEN
        RETURN ROUND(v_salary * 0.15, 2);
    ELSIF v_total_sales >= 3000.00 THEN
        RETURN ROUND(v_salary * 0.10, 2);
    ELSIF v_total_sales > 0.00 THEN
        RETURN ROUND(v_salary * 0.05, 2);
    ELSE
        RETURN 0.00;
    END IF;
END;
$$;

-- ============================================================================
-- 5. STAGING LAYER (stg) - Raw Dirty Data for ETL QA Practice
-- ============================================================================

CREATE TABLE IF NOT EXISTS stg.raw_sales (
    stg_row_id SERIAL PRIMARY KEY,
    source_sale_id INT,
    employee_id INT,
    raw_employee_name VARCHAR(100),
    amount DECIMAL(10, 2),
    sale_date DATE,
    batch_id VARCHAR(50) NOT NULL
);

TRUNCATE TABLE stg.raw_sales RESTART IDENTITY;

-- Seed realistic dirty data:
--   - Valid rows (matching business rules)
--   - Exact duplicate source_sale_id (1002 appears twice)
--   - Negative amount (-250.00)
--   - NULL amount
--   - Orphan employee_id (999 does not exist in employees)
--   - Leading/trailing whitespace in raw_employee_name
INSERT INTO stg.raw_sales (source_sale_id, employee_id, raw_employee_name, amount, sale_date, batch_id) VALUES
(1001, 6, '  Sofia Martinez  ', 1500.00, '2024-03-01', 'BATCH_2024_03'),
(1002, 6, 'Sofia Martinez', 3200.00, '2024-03-05', 'BATCH_2024_03'),
(1002, 6, 'Sofia Martinez', 3200.00, '2024-03-05', 'BATCH_2024_03'), -- Duplicate!
(1003, 7, 'diego hernandez', 2100.00, '2024-03-10', 'BATCH_2024_03'),
(1004, 3, 'Luis Torres', 5000.00, '2024-03-12', 'BATCH_2024_03'),
(1005, 7, 'Diego Hernandez', -250.00, '2024-03-15', 'BATCH_2024_03'), -- Invalid negative amount!
(1006, 6, 'Sofia Martinez', NULL, '2024-03-18', 'BATCH_2024_03'),    -- Invalid NULL amount!
(1007, 999, 'Ghost Employee', 1200.00, '2024-03-20', 'BATCH_2024_03'); -- Orphan FK!

-- ============================================================================
-- 6. DATA WAREHOUSE LAYER (dwh) - Star Schema & SCD Type 2
-- ============================================================================

CREATE TABLE IF NOT EXISTS dwh.dim_department (
    dept_sk SERIAL PRIMARY KEY,
    department_id INT UNIQUE NOT NULL,
    department_name VARCHAR(100) NOT NULL
);

-- SCD Type 2 Employee Dimension (tracks historical salary/department changes)
CREATE TABLE IF NOT EXISTS dwh.dim_employee (
    emp_sk SERIAL PRIMARY KEY,
    employee_id INT NOT NULL,
    full_name VARCHAR(120) NOT NULL,
    department_name VARCHAR(100) NOT NULL,
    salary DECIMAL(10, 2) NOT NULL,
    effective_from DATE NOT NULL,
    effective_to DATE,
    is_current BOOLEAN NOT NULL DEFAULT TRUE
);

CREATE TABLE IF NOT EXISTS dwh.fact_sales (
    sales_sk SERIAL PRIMARY KEY,
    source_sale_id INT UNIQUE NOT NULL,
    emp_sk INT NOT NULL REFERENCES dwh.dim_employee(emp_sk),
    dept_sk INT NOT NULL REFERENCES dwh.dim_department(dept_sk),
    sale_amount DECIMAL(10, 2) NOT NULL CHECK (sale_amount > 0),
    sale_date DATE NOT NULL,
    batch_id VARCHAR(50) NOT NULL,
    loaded_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS dwh.etl_rejected_rows (
    rejected_id SERIAL PRIMARY KEY,
    stg_row_id INT NOT NULL,
    source_sale_id INT,
    rejection_reason VARCHAR(200) NOT NULL,
    batch_id VARCHAR(50) NOT NULL,
    rejected_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Seed Dimension Tables
INSERT INTO dwh.dim_department (department_id, department_name)
SELECT d.department_id, d.department_name
FROM public.departments AS d
ON CONFLICT (department_id) DO UPDATE
SET department_name = EXCLUDED.department_name;

-- Populate SCD Type 2 dim_employee (with one historical row for Carlos Mendoza)
TRUNCATE TABLE dwh.fact_sales, dwh.etl_rejected_rows, dwh.dim_employee RESTART IDENTITY;

INSERT INTO dwh.dim_employee (employee_id, full_name, department_name, salary, effective_from, effective_to, is_current)
VALUES
(1, 'Carlos Mendoza', 'Engineering', 85000.00, '2021-03-15', '2022-12-31', FALSE), -- Historical version
(1, 'Carlos Mendoza', 'Engineering', 95000.00, '2023-01-01', NULL, TRUE);          -- Current version

INSERT INTO dwh.dim_employee (employee_id, full_name, department_name, salary, effective_from, effective_to, is_current)
SELECT
    e.employee_id,
    e.first_name || ' ' || e.last_name,
    d.department_name,
    e.salary,
    e.hire_date,
    NULL,
    TRUE
FROM public.employees AS e
INNER JOIN public.departments AS d
    ON e.department_id = d.department_id
WHERE e.employee_id <> 1;

-- ============================================================================
-- 7. STORED PROCEDURE: Idempotent ETL Load (stg.raw_sales -> dwh.fact_sales)
-- ============================================================================

CREATE OR REPLACE PROCEDURE public.sp_load_fact_sales(p_batch_id VARCHAR DEFAULT 'BATCH_2024_03')
LANGUAGE plpgsql
AS $$
BEGIN
    -- Step A: Quarantine invalid or duplicate staging rows not yet logged
    WITH ranked_stg AS (
        SELECT
            s.stg_row_id,
            s.source_sale_id,
            s.employee_id,
            s.amount,
            s.sale_date,
            s.batch_id,
            ROW_NUMBER() OVER (
                PARTITION BY s.source_sale_id
                ORDER BY s.stg_row_id
            ) AS row_num,
            de.emp_sk
        FROM stg.raw_sales AS s
        LEFT JOIN dwh.dim_employee AS de
            ON s.employee_id = de.employee_id
           AND de.is_current = TRUE
        WHERE s.batch_id = p_batch_id
    )
    INSERT INTO dwh.etl_rejected_rows (stg_row_id, source_sale_id, rejection_reason, batch_id)
    SELECT
        r.stg_row_id,
        r.source_sale_id,
        CASE
            WHEN r.amount IS NULL OR r.amount <= 0 THEN 'INVALID_AMOUNT'
            WHEN r.emp_sk IS NULL THEN 'ORPHAN_EMPLOYEE_ID'
            WHEN r.row_num > 1 THEN 'DUPLICATE_SOURCE_SALE_ID'
            ELSE 'UNKNOWN_ERROR'
        END AS rejection_reason,
        r.batch_id
    FROM ranked_stg AS r
    WHERE (r.amount IS NULL OR r.amount <= 0 OR r.emp_sk IS NULL OR r.row_num > 1)
      AND NOT EXISTS (
          SELECT 1
          FROM dwh.etl_rejected_rows AS err
          WHERE err.stg_row_id = r.stg_row_id
            AND err.batch_id = r.batch_id
      );

    -- Step B: Load clean, deduplicated rows into dwh.fact_sales (idempotent via ON CONFLICT)
    WITH valid_stg AS (
        SELECT
            s.source_sale_id,
            de.emp_sk,
            dd.dept_sk,
            s.amount,
            s.sale_date,
            s.batch_id,
            ROW_NUMBER() OVER (
                PARTITION BY s.source_sale_id
                ORDER BY s.stg_row_id
            ) AS row_num
        FROM stg.raw_sales AS s
        INNER JOIN public.employees AS e
            ON s.employee_id = e.employee_id
        INNER JOIN dwh.dim_employee AS de
            ON e.employee_id = de.employee_id
           AND de.is_current = TRUE
        INNER JOIN dwh.dim_department AS dd
            ON e.department_id = dd.department_id
        WHERE s.batch_id = p_batch_id
          AND s.amount IS NOT NULL
          AND s.amount > 0
    )
    INSERT INTO dwh.fact_sales (source_sale_id, emp_sk, dept_sk, sale_amount, sale_date, batch_id)
    SELECT
        v.source_sale_id,
        v.emp_sk,
        v.dept_sk,
        v.amount,
        v.sale_date,
        v.batch_id
    FROM valid_stg AS v
    WHERE v.row_num = 1
    ON CONFLICT (source_sale_id) DO NOTHING;
END;
$$;

-- Execute initial ETL batch load
CALL public.sp_load_fact_sales('BATCH_2024_03');

-- Helpful index for EXPLAIN ANALYZE exercises
CREATE INDEX IF NOT EXISTS idx_sales_employee_date
ON public.sales (employee_id, sale_date);
