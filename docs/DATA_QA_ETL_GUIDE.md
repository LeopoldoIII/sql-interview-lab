# 🧪 Data QA, ETL Reconciliation & Database Testing Lab

Welcome to the hands-on **Data QA & ETL Testing** curriculum. If any term (like *Star Schema*, *SCD Type 2*, *Materialized View*, or *Seq Scan*) is new to you, start with the **[Data QA Concepts Guide](DATA_QA_CONCEPTS.md)** first.

All queries in this guide run directly against `interview_db` using PGWeb (**[http://localhost:8081](http://localhost:8081)**) or `psql`, and are mirrored in [`sql_data_qa_practice.sql`](../sql_data_qa_practice.sql).

---

## 📌 Module 1: Auditing Staging Data (`stg.raw_sales`)

Before an ETL job loads data into the Data Warehouse (`dwh`), Data QA inspects the **staging** table (`stg.raw_sales`) to identify dirty records.

### 1.1 Detect Duplicates, Invalid Amounts, and Orphan Foreign Keys
```sql
SELECT
    s.stg_row_id,
    s.source_sale_id,
    s.employee_id,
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
```

---

## 📌 Module 2: Source-to-Target ETL Reconciliation

After `CALL public.sp_load_fact_sales('BATCH_2024_03');` runs, QA verifies that **zero rows were silently lost**.

### 2.1 Completeness Parity (`Staging == Loaded + Rejected`)
```sql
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
```
> **Expected Result:** `unexplained_diff = 0` (`8 - (4 + 4) = 0`).

### 2.2 Aggregate (`SUM`) Parity & Row-Level `EXCEPT` Diffing
```sql
-- Compare clean staging total vs. dwh.fact_sales total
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
```

### 2.3 SCD Type 2 Integrity Check (`dwh.dim_employee`)
Every employee must have **at most one** active row (`is_current = TRUE`):
```sql
SELECT
    employee_id,
    COUNT(*) AS active_versions
FROM dwh.dim_employee
WHERE is_current = TRUE
GROUP BY employee_id
HAVING COUNT(*) > 1;
```
> **Expected Result:** `0 rows` returned.

---

## 📌 Module 3: Testing Database Objects

### 3.1 Views & Materialized Views
- **View (`public.vw_employee_sales_summary`):** Verify employees with zero sales still appear with `0.00`.
- **Materialized View (`public.mv_department_kpi`):** Verify `Marketing` (`headcount = 0`, `total_sales_amount = 0.00`) is present and `Engineering` / `Sales` payrolls are not inflated by fan-out joins.
```sql
SELECT department_name, headcount, total_payroll, total_sales_count, total_sales_amount
FROM public.mv_department_kpi
ORDER BY department_id;
```
Remember: after modifying `public.sales`, a materialized view stays stale until you run:
```sql
REFRESH MATERIALIZED VIEW public.mv_department_kpi;
```

### 3.2 Functions (`public.fn_calculate_employee_bonus`)
Test boundary conditions (high sales tier, zero sales, non-existent ID):
```sql
SELECT
    e.employee_id,
    e.first_name,
    e.salary,
    public.fn_calculate_employee_bonus(e.employee_id) AS computed_bonus
FROM public.employees AS e
ORDER BY e.employee_id;

-- Edge case: non-existent employee should return NULL
SELECT public.fn_calculate_employee_bonus(-1) AS unknown_emp_bonus;
```

### 3.3 Triggers (`trg_audit_sales_changes`) — Safe Rollback Test
Always wrap destructive trigger tests in `BEGIN; ... ROLLBACK;` during manual testing so you leave the database clean:
```sql
BEGIN;

INSERT INTO public.sales (employee_id, amount, sale_date)
VALUES (1, 999.99, '2024-04-01');

SELECT audit_id, sale_id, operation, old_amount, new_amount, changed_by
FROM public.sales_audit_log
ORDER BY audit_id DESC
LIMIT 1;

ROLLBACK;
```

### 3.4 Stored Procedure Idempotency (`public.sp_load_fact_sales`)
Running the procedure twice for the same `batch_id` must not duplicate rows in `dwh.fact_sales` or `dwh.etl_rejected_rows`:
```sql
CALL public.sp_load_fact_sales('BATCH_2024_03');
CALL public.sp_load_fact_sales('BATCH_2024_03');

SELECT COUNT(*) AS fact_rows FROM dwh.fact_sales WHERE batch_id = 'BATCH_2024_03';
SELECT COUNT(*) AS rejected_rows FROM dwh.etl_rejected_rows WHERE batch_id = 'BATCH_2024_03';
```

---

## 📌 Module 4: Execution Plans & Slow Queries (`EXPLAIN (ANALYZE, BUFFERS)`)

Use `EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT)` to inspect how PostgreSQL executes a query:
```sql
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
```
**What to look for when talking with a DBA:**
1. **Non-SARGable anti-pattern:** Wrapping `s.sale_date` in `EXTRACT(YEAR FROM s.sale_date) = 2024` prevents index usage on `idx_sales_employee_date` and forces a `Seq Scan`.
2. **Estimated vs. Actual Rows:** Large gaps indicate `ANALYZE` statistics are stale.
3. **Buffers (`shared hit` vs. `shared read`):** `hit` means served from RAM; `read` means disk I/O.

---

## 📌 Module 5: BI Verification & Playwright Automation

When testing **Tableau** or **Power BI**:
1. Run the SQL Source-of-Truth query (`SELECT department_name, total_sales_amount FROM public.mv_department_kpi`).
2. Compare every KPI card, filter state, and chart total rendered in the BI tool against the SQL output.
3. Automate the regression check using **Python + Pytest + Playwright** in [`tests/data_qa/`](../tests/data_qa/):
   - [`test_etl_reconciliation.py`](../tests/data_qa/test_etl_reconciliation.py): Validates `stg` vs. `dwh` parity, duplicates, orphans, and SCD Type 2 invariants.
   - [`test_db_objects.py`](../tests/data_qa/test_db_objects.py): Validates views, functions, triggers, and stored procedure idempotency.
   - [`test_bi_playwright.py`](../tests/data_qa/test_bi_playwright.py): Opens the local BI HTML report in Chromium via Playwright and asserts DOM KPI values match live PostgreSQL query results.
