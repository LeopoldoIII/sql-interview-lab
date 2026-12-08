# 🧪 Complete Data QA, ETL & Stored Procedures Guide

A beginner-friendly **Concept Glossary and Testing Playbook** designed for **Data QA / ETL QA Engineer** interviews and day-to-day database validation.

> [!TIP]
> **How to use this guide:** Read the concept definitions first so you understand *what each term means* and *why QA tests it*, then run the hands-on exercises in [`qa_practice.sql`](../qa_practice.sql) against the `qa_lab` schema in PostgreSQL 16.
> If you are brand new to SQL syntax (`SELECT`, `WHERE`, `JOIN`, `GROUP BY`), complete **Modules 1–3** of [`docs/SQL_GUIDE.md`](SQL_GUIDE.md) first.

---

## 🧭 Learning Roadmap

1. **Part 1 — Relational & Data Modeling Foundations** (Keys, Referential Integrity, Normalization, Star Schema)
2. **Part 2 — ETL / ELT & Data Reconciliation** (Staging vs. Target, Data Quality Checks, `EXCEPT`, `FULL OUTER JOIN`)
3. **Part 3 — Programmable Database Objects** (Views, Functions, Stored Procedures, Triggers — and how QA tests each one)
4. **Part 4 — BI & Reporting Validation** (Reconciling Tableau / Power BI dashboards with SQL)
5. **Part 5 — Performance & Execution Plans** (`EXPLAIN (ANALYZE, BUFFERS)`, Indexes, Slow Queries)
6. **Part 6 — QA Automation & Defect Reporting** (Automated SQL Assertions, JIRA & TestRail Templates)

---

## 📌 Part 1: Relational & Data Modeling Foundations

> **Goal:** Understand how relational tables and Data Warehouses are structured so you can spot broken links, duplicate data, and modeling flaws.

### 1.1 Keys & Referential Integrity
| Term | Plain-English Meaning | Objective (Why It Matters) | What QA Checks |
| :--- | :--- | :--- | :--- |
| **Primary Key (PK)** | A column (or set of columns) that uniquely identifies every row in a table. Cannot be `NULL` or duplicated. | Prevents duplicate records and gives every row a reliable, unambiguous identifier. | Are there duplicate PKs or `NULL`s in staging/unconstrained tables? |
| **Foreign Key (FK)** | A column that points to the Primary Key of another table to link them (e.g., `sales.employee_id` → `employees.employee_id`). | Connects related tables without duplicating parent data across every child row. | Does every FK value actually exist in the parent table? |
| **Referential Integrity** | The rule that relationships between tables stay valid—you cannot have a child record pointing to a non-existent parent. | Guarantees database consistency so joins and BI aggregations never silently drop or miscount data. | Run an **anti-join** (`LEFT JOIN ... WHERE parent.id IS NULL` or `NOT EXISTS`) to find broken links. |
| **Orphaned Record** | A child row whose Foreign Key points to a parent ID that does not exist (e.g., a sale for `employee_id = 999`). | Identifying orphans prevents corrupt data from entering the Data Warehouse or skewing reports. | Flag orphaned rows before they enter the Data Warehouse or break BI reports. |

### 1.2 Normalization (1NF, 2NF, 3NF) vs. Denormalization
**Normalization** is organizing tables to reduce duplicate data and prevent update anomalies:
- **1NF (First Normal Form):** Every cell holds a single atomic value (no comma-separated lists like `"SQL, Python"` in one column) and each row is unique.
- **2NF (Second Normal Form):** In 1NF, plus every non-key column depends on the **entire** Primary Key (matters when you have composite keys).
- **3NF (Third Normal Form):** In 2NF, plus non-key columns do **not** depend on other non-key columns (e.g., `department_name` belongs in `departments`, not repeated on every row of `employees`).

**Denormalization** intentionally combines tables (adding controlled redundancy) in **Data Warehouses** to make analytical queries and BI dashboards faster.

### 1.3 Data Warehouse Modeling: Star Schema
Analytical databases often use a **Star Schema**:
- **Fact Table** (e.g., `fact_sales_dwh`): Stores measurable events/metrics (`amount`, `quantity`, `sale_date`) and Foreign Keys to dimensions. Usually large and append-heavy.
- **Dimension Table** (e.g., `dim_employees`, `dim_departments`): Stores descriptive attributes (`first_name`, `department_name`, `hire_date`) used to filter and group facts.
- **Slowly Changing Dimensions (SCD):** How a Data Warehouse handles changes to dimension attributes over time:
  - **SCD Type 1:** Overwrite the old value (no history kept).
  - **SCD Type 2:** Insert a new row with `effective_from`, `effective_to`, and `is_current` flags so historical reports remain accurate.

---

## 📌 Part 2: ETL / ELT & Data Reconciliation

> **Goal:** Learn how raw data moves from Staging to a Target Data Warehouse and how QA proves no rows were lost, duplicated, or corrupted.

### 2.1 What is ETL vs. ELT?
- **ETL (Extract → Transform → Load):** Data is extracted from source systems, cleaned/transformed on an intermediate server or staging area, and loaded into the target Data Warehouse.
- **ELT (Extract → Load → Transform):** Raw data is loaded directly into the target warehouse's **Staging** schema first, then transformed using SQL / Stored Procedures inside the database.

```text
[Source System / CSV] ──▶ [Staging Table: stg_sales_raw] ──▶ [Transform / Clean] ──▶ [Target: fact_sales_dwh]
                            (raw, may have duplicates,          (SP / SQL)             (clean, validated,
                             NULLs, bad FKs, spaces)                                    ready for BI)
```

### 2.2 The 5 Data Quality Dimensions QA Validates
1. **Completeness:** Did all expected rows and mandatory columns arrive? (Check `COUNT(*)` and `IS NULL`).
2. **Uniqueness:** Are there duplicate records? (Check `GROUP BY ... HAVING COUNT(*) > 1`).
3. **Validity / Domain:** Do values match allowed formats and ranges? (e.g., `amount > 0`, valid dates, trimmed strings).
4. **Consistency / Referential Integrity:** Do Foreign Keys match parent Dimension tables?
5. **Accuracy:** Do transformed calculations (taxes, bonuses, currency conversions) match business rules?

### 2.3 Data Reconciliation Techniques (Source vs. Target)
**Data Reconciliation** means proving that the Target table matches the Source table after an ETL job or migration:
- **Aggregate Reconciliation:** Compare `COUNT(*)`, `SUM(amount)`, `MIN(date)`, `MAX(date)` between source and target.
- **Row-Level Diff with `EXCEPT`:**
  - `SELECT ... FROM source EXCEPT SELECT ... FROM target` shows rows in Source missing from Target.
  - Swap the order to find extra/unexpected rows in Target.
- **`NULL`-Safe Comparison (`IS DISTINCT FROM`):**
  - In SQL, `NULL = NULL` evaluates to `UNKNOWN` (not `TRUE`), so `a <> b` misses `NULL` mismatches!
  - Always use `a IS DISTINCT FROM b` in `FULL OUTER JOIN` reconciliation queries so `NULL` vs. `'value'` is caught accurately.

---

## 📌 Part 3: Programmable Database Objects (How QA Tests Them)

> **Goal:** Know what Views, Functions, Stored Procedures, and Triggers are designed to do so you can test their inputs, outputs, and side effects.

Understanding **stored procedures, views, triggers, and functions**—what each object does and how QA validates it:

| Object | What It Is | How You Run It | What QA Tests |
| :--- | :--- | :--- | :--- |
| **View** | A saved `SELECT` query that acts like a virtual table (no data stored, unless it is a **Materialized View**). | `SELECT * FROM qa_lab.vw_name;` | Column names/types, filter logic, `LEFT JOIN` + `COALESCE` for empty groups, row counts vs. base tables. |
| **Function** | A reusable routine that takes inputs, computes a result, and **must return** a value or table. Can be called inside `SELECT`. | `SELECT qa_lab.fn_name(arg1, arg2);` | Happy path, boundary values (`0`, negative numbers, `NULL` inputs), rounding/precision. |
| **Stored Procedure (SP)** | A script of SQL/PLpgSQL statements that performs actions (ETL loads, `INSERT`/`UPDATE`/`DELETE`, transaction control). Does **not** return a value like a function in `SELECT`. | `CALL qa_lab.sp_name();` | Before/after state of target tables, error handling, idempotency (running it twice shouldn't duplicate data!), audit logs. |
| **Trigger** | An automatic hook that fires `BEFORE` or `AFTER` an `INSERT`, `UPDATE`, or `DELETE` event on a table. | Fires automatically when you `INSERT`/`UPDATE`/`DELETE` on the watched table. | Does the trigger fire on all expected events? Does it write the correct old/new values to the audit table without blocking valid writes? |

> [!IMPORTANT]
> **Testing Stored Procedures & Triggers is Always State-Based:**
> 1. **Arrange:** Check or seed the initial state (`stg_sales_raw` and `fact_sales_dwh`).
> 2. **Act:** Execute `CALL qa_lab.sp_load_staging_to_fact();` (or `INSERT` to fire a trigger).
> 3. **Assert:** Query `fact_sales_dwh` and `sales_audit_log` to verify only valid, transformed rows arrived and audit rows were created.

---

## 📌 Part 4: BI & Reporting Validation (Tableau / Power BI)

> **Goal:** Ensure numbers shown on executive dashboards match the database source of truth down to the exact grain, filter, and decimal.

BI dashboards sit on top of **Views** or **Fact/Dimension tables**. When validating a report against the database:
1. **Verify the Grain:** Does one row in the SQL query represent the same level of detail as one bar/row in the dashboard (e.g., per department per month)?
2. **Check `NULL` & Zero Handling:** A common BI bug is dropping departments with 0 sales because an `INNER JOIN` was used instead of a `LEFT JOIN` + `COALESCE(SUM(amount), 0.00)`.
3. **Match Filters & Date Ranges:** Ensure timezone/date-boundary filters (`>= '2024-01-01' AND < '2024-02-01'`) match what the Tableau/Power BI filter applies.
4. **Cross-Check Totals:** Run the SQL source-of-truth query and compare KPI cards (`Total Revenue`, `Headcount`, `Average Sale`) down to the decimal.

---

## 📌 Part 5: Performance & Execution Plans

> **Goal:** Read PostgreSQL execution plans to spot slow table scans and verify that indexes and SARGable filters are working.

When a query or ETL job is slow, QA engineers inspect the **Execution Plan** using:
```sql
EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT)
SELECT ...;
```
Key terms to recognize:
- **`Seq Scan` (Sequential Scan):** PostgreSQL reads every row in the table from start to finish. Normal for tiny tables, but a red flag on large tables when filtering by a selective column.
- **`Index Scan` / `Index Only Scan`:** PostgreSQL uses a B-Tree index to jump directly to matching rows. Much faster for selective `WHERE` filters and `JOIN`s.
- **SARGable Predicates:** Keep columns clean on the left of operators (`sale_date >= '2024-01-01'`) instead of wrapping them in functions (`EXTRACT(YEAR FROM sale_date) = 2024`), which prevents index usage.
- **`Actual Time` & `Rows`:** Compare `estimated rows` vs. `actual rows`—large mismatches mean table statistics are stale (`ANALYZE table_name;`).

---

## 📌 Part 6: QA Automation & Defect Reporting

> **Goal:** Turn manual SQL checks into repeatable automated assertions and document data defects clearly for developers.

### 6.1 Automated SQL Regression Checks
In CI/CD or nightly ETL pipelines, SQL checks are automated so they return a clear `PASS` or `FAIL` (non-zero exit code on failure). In PostgreSQL, you can use `DO $$ ... END $$;` blocks with `RAISE EXCEPTION` when an assertion fails, or run queries via `psql -v ON_ERROR_STOP=1` inside a shell/Python script (see [`scripts/run_qa_checks.sh`](../scripts/run_qa_checks.sh)).

### 6.2 JIRA Data-Bug Report Template
```markdown
**Title:** [ETL][sp_load_staging_to_fact] Negative sale amounts from staging are loaded into fact_sales_dwh
**Severity / Priority:** High / P1
**Environment:** PostgreSQL 16 (interview_db / qa_lab)
**Preconditions:** `qa_lab.stg_sales_raw` contains row with `raw_sale_id = 104` and `amount = -250.00`.
**Steps to Reproduce:**
1. Inspect staging: `SELECT * FROM qa_lab.stg_sales_raw WHERE amount <= 0;`
2. Run ETL procedure: `CALL qa_lab.sp_load_staging_to_fact();`
3. Inspect target: `SELECT * FROM qa_lab.fact_sales_dwh WHERE amount <= 0;`
**Expected Result:** Rows with `amount <= 0` are rejected/quarantined and NOT inserted into `fact_sales_dwh`.
**Actual Result:** Negative amount (`-250.00`) was loaded into `fact_sales_dwh`, skewing `vw_department_kpi_summary`.
```

### 6.3 TestRail Test Case Structure
- **Title:** Verify `qa_lab.fn_calculate_bonus` handles `NULL` and zero sales gracefully
- **Preconditions:** PostgreSQL `qa_lab` schema initialized.
- **Test Steps & SQL:** `SELECT qa_lab.fn_calculate_bonus(80000.00, NULL);`
- **Expected Result:** Returns `0.00` (not `NULL` and no unhandled exception).

---

## 🚀 Next Step: Hands-On Practice
Now that you know what every term means, open [`qa_practice.sql`](../qa_practice.sql) and work through **Levels 0 to 4** step by step!
