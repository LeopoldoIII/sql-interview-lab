-- ============================================================================
-- Data QA, ETL & Stored Procedures Sandbox (qa_lab schema)
-- Safe to run multiple times (idempotent) on top of 01_schema_and_data.sql
-- ============================================================================

CREATE SCHEMA IF NOT EXISTS qa_lab;

-- 1. Staging Table (Simulates raw ETL landing zone with intentional defects)
DROP TABLE IF EXISTS qa_lab.stg_sales_raw CASCADE;
CREATE TABLE qa_lab.stg_sales_raw (
    raw_sale_id   SERIAL PRIMARY KEY,
    source_tx_id  VARCHAR(20) NOT NULL,
    employee_id   INT,
    amount        DECIMAL(10, 2),
    sale_date     DATE,
    region        VARCHAR(50)
);

-- Seed Staging Data (Includes duplicates, NULLs, negative amounts, orphan FK, whitespace)
INSERT INTO qa_lab.stg_sales_raw (source_tx_id, employee_id, amount, sale_date, region) VALUES
('TX-1001', 6,  1500.00, '2024-03-01', '  north '),
('TX-1002', 6,  3200.00, '2024-03-02', 'South'),
('TX-1002', 6,  3200.00, '2024-03-02', 'South'),      -- Defect 1: Duplicate source_tx_id
('TX-1003', 7,  2100.00, '2024-03-03', 'EAST'),
('TX-1004', 7,  NULL,    '2024-03-04', 'West'),       -- Defect 2: NULL amount
('TX-1005', 3, -250.00,  '2024-03-05', 'North'),      -- Defect 3: Negative amount
('TX-1006', 999, 900.00, '2024-03-06', 'South'),      -- Defect 4: Orphaned employee_id (999)
('TX-1007', 3,  5000.00, '2024-03-07', '  west  ');

-- 2. Target Data Warehouse Fact Table
DROP TABLE IF EXISTS qa_lab.fact_sales_dwh CASCADE;
CREATE TABLE qa_lab.fact_sales_dwh (
    fact_sale_id  SERIAL PRIMARY KEY,
    source_tx_id  VARCHAR(20) NOT NULL UNIQUE,
    employee_id   INT NOT NULL REFERENCES public.employees(employee_id),
    amount        DECIMAL(10, 2) NOT NULL CHECK (amount > 0),
    sale_date     DATE NOT NULL,
    region        VARCHAR(50) NOT NULL,
    loaded_at     TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP
);

-- 3. Audit Log Table (Populated automatically by Trigger)
DROP TABLE IF EXISTS qa_lab.sales_audit_log CASCADE;
CREATE TABLE qa_lab.sales_audit_log (
    audit_id      SERIAL PRIMARY KEY,
    fact_sale_id  INT NOT NULL,
    action_type   VARCHAR(10) NOT NULL,
    old_amount    DECIMAL(10, 2),
    new_amount    DECIMAL(10, 2),
    changed_at    TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    changed_by    TEXT NOT NULL DEFAULT CURRENT_USER
);

-- 4. Trigger Function & Trigger on fact_sales_dwh
CREATE OR REPLACE FUNCTION qa_lab.trg_fn_audit_fact_sales()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        INSERT INTO qa_lab.sales_audit_log (fact_sale_id, action_type, old_amount, new_amount)
        VALUES (NEW.fact_sale_id, 'INSERT', NULL, NEW.amount);
        RETURN NEW;
    ELSIF TG_OP = 'UPDATE' THEN
        INSERT INTO qa_lab.sales_audit_log (fact_sale_id, action_type, old_amount, new_amount)
        VALUES (NEW.fact_sale_id, 'UPDATE', OLD.amount, NEW.amount);
        RETURN NEW;
    END IF;
    RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS trg_audit_fact_sales ON qa_lab.fact_sales_dwh;
CREATE TRIGGER trg_audit_fact_sales
AFTER INSERT OR UPDATE ON qa_lab.fact_sales_dwh
FOR EACH ROW
EXECUTE FUNCTION qa_lab.trg_fn_audit_fact_sales();

-- 5. View for BI Report Validation (Tableau / Power BI KPI Source of Truth)
CREATE OR REPLACE VIEW qa_lab.vw_department_kpi_summary AS
SELECT
    d.department_id,
    d.department_name,
    COUNT(DISTINCT e.employee_id) AS employee_count,
    COUNT(f.fact_sale_id)         AS total_sales_count,
    COALESCE(SUM(f.amount), 0.00) AS total_sales_amount
FROM public.departments AS d
LEFT JOIN public.employees AS e
    ON d.department_id = e.department_id
LEFT JOIN qa_lab.fact_sales_dwh AS f
    ON e.employee_id = f.employee_id
GROUP BY d.department_id, d.department_name
ORDER BY d.department_id;

-- 6. Function: Calculate Employee Sales Bonus (5% of sales, capped at 20% of salary)
CREATE OR REPLACE FUNCTION qa_lab.fn_calculate_bonus(
    p_salary      DECIMAL(10, 2),
    p_sales_total DECIMAL(10, 2)
)
RETURNS DECIMAL(10, 2)
LANGUAGE plpgsql
AS $$
DECLARE
    v_raw_bonus DECIMAL(10, 2);
    v_cap       DECIMAL(10, 2);
BEGIN
    IF p_salary IS NULL OR p_sales_total IS NULL OR p_salary <= 0 OR p_sales_total <= 0 THEN
        RETURN 0.00;
    END IF;

    v_raw_bonus := ROUND(p_sales_total * 0.05, 2);
    v_cap       := ROUND(p_salary * 0.20, 2);

    RETURN LEAST(v_raw_bonus, v_cap);
END;
$$;

-- 7. Stored Procedure: ETL Load from Staging to Fact Table (Idempotent & Cleansed)
CREATE OR REPLACE PROCEDURE qa_lab.sp_load_staging_to_fact()
LANGUAGE plpgsql
AS $$
BEGIN
    WITH DeduplicatedStaging AS (
        SELECT
            s.source_tx_id,
            s.employee_id,
            s.amount,
            s.sale_date,
            INITCAP(TRIM(s.region)) AS clean_region,
            ROW_NUMBER() OVER (
                PARTITION BY s.source_tx_id
                ORDER BY s.raw_sale_id ASC
            ) AS rn
        FROM qa_lab.stg_sales_raw AS s
        WHERE s.amount IS NOT NULL
          AND s.amount > 0
          AND s.sale_date IS NOT NULL
          AND EXISTS (
              SELECT 1
              FROM public.employees AS e
              WHERE e.employee_id = s.employee_id
          )
    )
    INSERT INTO qa_lab.fact_sales_dwh (source_tx_id, employee_id, amount, sale_date, region)
    SELECT
        ds.source_tx_id,
        ds.employee_id,
        ds.amount,
        ds.sale_date,
        ds.clean_region
    FROM DeduplicatedStaging AS ds
    WHERE ds.rn = 1
    ON CONFLICT (source_tx_id) DO NOTHING;
END;
$$;
