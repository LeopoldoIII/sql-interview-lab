# 🧠 Data QA, ETL & Database Concepts: Zero-to-Hero Guide

If your background is **Playwright + Python UI/API automation**, many terms in Data Engineering and Database QA can sound intimidating at first. This guide translates every core concept from your job description into plain English using **automation analogies**, **diagrams**, **real examples from this lab**, and **interview talking points**.

---

## 🗺️ Big Picture: How Data Flows from App to BI Dashboard

In Playwright UI testing, you verify that clicking a button updates the UI and backend API. In **Data QA**, you verify the **data pipeline** that moves and transforms data from the application database into analytics dashboards:

```mermaid
flowchart LR
    APP["App / OLTP DB<br/>(public.employees, public.sales)"] -->|Extract| STG["Staging Layer<br/>(stg.raw_sales - dirty raw data)"]
    STG -->|Transform & Clean| DWH["Data Warehouse / Star Schema<br/>(dwh.dim_employee, dwh.fact_sales)"]
    STG -->|Reject Invalid Rows| REJ["Quarantine / Rejected Log<br/>(dwh.etl_rejected_rows)"]
    DWH -->|Views & KPIs| BI["BI Tools<br/>(Tableau / Power BI)"]
```

Every arrow in that diagram is a place where bugs happen—and where **Data QA** writes SQL and Python checks to catch them.

---

## 1. The Four Pillars of Data Quality

| Pillar | Plain-English Meaning | Playwright/UI Analogy | How We Test It in SQL |
| :--- | :--- | :--- | :--- |
| **Accuracy** | Values match reality and source calculations (e.g., `$1,500.00` sale is not `$150.00` or `-250.00`). | Asserting the cart total equals `price * quantity`. | `SUM()` parity checks, range checks (`amount > 0`). |
| **Integrity** | Relationships between tables are valid (no "orphan" child rows pointing to a non-existent parent). | Ensuring an API `user_id` actually exists in `/users`. | Foreign Key checks, `LEFT JOIN ... WHERE parent.id IS NULL`. |
| **Consistency** | The same metric means the same thing across tables, views, and BI reports. | Ensuring mobile and web UI show the same order status. | `EXCEPT` / `FULL OUTER JOIN` diffs between staging, DWH, and views. |
| **Completeness** | No expected rows or required fields (`NOT NULL`) were silently dropped during a load. | Checking pagination loads all 50 items, not just 10. | `COUNT(*)` parity: `stg_rows == loaded_rows + rejected_rows`. |

---

## 2. Normalization vs. Denormalization (1NF–3NF vs. Star Schema)

### What is Normalization?
**Normalization** means splitting data into clean, non-redundant tables so an update only happens in **one place**.
- **1NF (First Normal Form):** Every column holds atomic (single) values—no comma-separated lists like `'Python, SQL'` in one cell, and every row has a Primary Key.
- **2NF (Second Normal Form):** Every non-key column depends on the **whole** primary key (relevant when a table has a composite key).
- **3NF (Third Normal Form):** Non-key columns depend *only* on the primary key, not on another non-key column (e.g., `department_name` lives in `departments`, not repeated on every row of `employees`).

> **Why OLTP (App) databases normalize:** Fast, safe writes (`INSERT`/`UPDATE`) with zero duplicate department names to go out of sync.

### What is Denormalization & a Star Schema?
**Denormalization** intentionally combines or pre-joins data so analytics queries run fast without joining 12 tables every time.
In a **Data Warehouse (OLAP)**, tables are organized into a **Star Schema**:
- **Fact Table (`dwh.fact_sales`):** Stores measurable business events (transactions, amounts, quantities, timestamps) and foreign keys (surrogate keys) to dimensions.
- **Dimension Tables (`dwh.dim_employee`, `dwh.dim_department`):** Store descriptive context (*who*, *what*, *where*, *when*) used to slice and filter metrics in Tableau/Power BI.
- **Grain:** The exact level of detail represented by one row in a table (e.g., *"one row per sale transaction"*). Mixing grains in a join causes double-counting!

### Slowly Changing Dimensions (SCD Type 1 vs. Type 2)
What happens when an employee gets a raise or switches departments?
- **SCD Type 1:** Overwrite the old value. Simple, but loses history.
- **SCD Type 2:** Close the old row (`effective_to = '2022-12-31'`, `is_current = FALSE`) and insert a **new row** (`effective_from = '2023-01-01'`, `is_current = TRUE`).
- **QA Invariant:** For any `employee_id` in an SCD Type 2 dimension, there must be **at most one** row where `is_current = TRUE`.

---

## 3. ETL vs. ELT & Data Migrations

| Concept | ETL (Extract → Transform → Load) | ELT (Extract → Load → Transform) |
| :--- | :--- | :--- |
| **How it works** | Clean/transform data in Python/Spark *before* writing to the Data Warehouse. | Load raw data into Staging (`stg.*`) *first*, then transform inside the database using SQL. |
| **Where QA tests** | Staging inputs + final DWH outputs + transformation scripts. | Raw staging tables (`stg.*`), SQL transformation procedures, and final DWH tables (`dwh.*`). |

### Key ETL QA Terms You Will Hear in Interviews
- **Staging Table (`stg.raw_sales`):** A temporary landing zone for raw, dirty external data (duplicates, `NULL`s, bad formatting, orphan IDs).
- **Idempotency:** Running the same ETL job or stored procedure **twice** with the same batch produces the **exact same result** without duplicating rows (e.g., using `ON CONFLICT DO NOTHING` or `MERGE`).
- **Quarantine / Rejected Table (`dwh.etl_rejected_rows`):** Invalid rows are never silently dropped; they are logged with a `rejection_reason` so QA can reconcile `total_stg == loaded + rejected`.
- **Schema Drift:** When an upstream source adds, renames, or changes a column type unexpectedly.

---

## 4. Database Objects Demystified (and How QA Tests Them)

| Object | What It Is | Playwright/Python Analogy | How QA Tests It |
| :--- | :--- | :--- | :--- |
| **View** (`vw_employee_sales_summary`) | A saved `SELECT` query that behaves like a virtual table. Always reads live underlying data. | A helper function / API getter that computes a response on the fly. | Verify column names, `LEFT JOIN` edge cases (0-sales employees), and totals vs. base tables. |
| **Materialized View** (`mv_department_kpi`) | A View whose results are **physically cached** on disk for speed. Must be updated via `REFRESH MATERIALIZED VIEW`. | A cached API response / Redis cache entry. | Test stale data before `REFRESH` vs. fresh data after `REFRESH`, plus fan-out join accuracy. |
| **Function** (`fn_calculate_employee_bonus`) | Reusable SQL/PLpgSQL logic that **returns a value** (or table) and can be called inside `SELECT`. | A pure Python utility function `calculate_bonus(emp_id)`. | Test boundary inputs (0 sales, tier thresholds, non-existent ID returning `NULL`). |
| **Stored Procedure** (`sp_load_fact_sales`) | A transactional workflow executed via `CALL` that can `INSERT`, `UPDATE`, `DELETE`, and commit. | An end-to-end batch script or CLI job. | Test happy path, invalid/rejected rows, and **idempotency** (run twice → no duplicate rows). |
| **Trigger** (`trg_audit_sales_changes`) | Event-driven code that fires automatically `BEFORE` or `AFTER` an `INSERT`, `UPDATE`, or `DELETE` on a table. | A Playwright event listener (`page.on("response", ...)`). | Run `INSERT`/`UPDATE`/`DELETE` in a rolled-back transaction and assert `sales_audit_log` recorded `OLD` and `NEW` values. |

---

## 5. Data Reconciliation & Migration Testing

**Data Reconciliation** proves that data moved from **Source** to **Target** accurately and completely. Think of it as an automated assertion suite across two datasets:
1. **Row-Count Parity:** Does `COUNT(source_valid) == COUNT(target)`?
2. **Aggregate / Checksum Parity:** Does `SUM(source.amount) == SUM(target.sale_amount)`?
3. **Row-Level Diffing (`EXCEPT` & `FULL OUTER JOIN`):** Find the exact rows present in Source but missing in Target (or vice versa), or rows where an attribute changed unexpectedly.
4. **Duplicate & Orphan Checks:** `GROUP BY natural_key HAVING COUNT(*) > 1` and `LEFT JOIN` anti-joins to catch broken foreign keys.

---

## 6. BI Verification (Tableau / Power BI)

BI tools like **Tableau** and **Power BI** sit on top of your Data Warehouse or Views. Common BI bugs that Data QA catches:
- **Fan-Out Join Trap (Double Counting):** Joining `departments` → `employees` → `sales` and summing `employees.salary` directly causes each employee's salary to be counted once per sale! (Pre-aggregating in CTEs or separate fact queries prevents this.)
- **Wrong Filter / Null Handling:** Excluding `NULL` or `0`-sale employees unintentionally when using inner joins instead of left joins.
- **Calculated Field Mismatch:** A Tableau/Power BI formula (`SUM(Sales) / COUNTD(Employee)`) diverging from the SQL Source-of-Truth query.
- **How Playwright + Python Fits In:** Once a BI report or web analytics page is published, Playwright can log in, apply UI filters, scrape the rendered KPI cards/tables from the DOM (or intercept the network JSON), and assert exact parity with PostgreSQL!

---

## 7. Execution Plans & Slow Queries (`EXPLAIN (ANALYZE, BUFFERS)`)

When a query takes 15 seconds in production, DBAs and Data QA engineers inspect its **Execution Plan** using:
```sql
EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT)
SELECT ...;
```
Key terms to recognize:
- **`Seq Scan` (Sequential Scan):** PostgreSQL reads every single row in the table from start to finish. Fine for 10 rows; slow for 10 million rows.
- **`Index Scan` / `Index Only Scan`:** PostgreSQL jumps directly to matching rows using a B-Tree index. Much faster for selective filters (`WHERE employee_id = 6`).
- **Join Algorithms:**
  - **`Nested Loop`:** Great for small datasets or when the inner table has an index.
  - **`Hash Join`:** Builds an in-memory hash table of the smaller dataset; great for medium/large joins without pre-sorted keys.
  - **`Merge Join`:** Zips two already-sorted datasets together.
- **What QA Reports to a DBA:** Look for `actual time`, `rows` (estimated vs. actual—huge mismatches mean stale `ANALYZE` statistics), `Seq Scan` on large tables, and `Buffers: shared read` (disk I/O).

---

## 8. Quick Interview Cheat Sheet: Connecting Your Strengths

> **"I don't have years of DBA experience, how do I frame my Playwright + Python background?"**

Use this framing in interviews:
1. *"In Playwright and Python, I treat the UI and API as a contract. In Data QA, I apply the exact same mindset to the data pipeline: **Source → Staging → Warehouse → BI** is just a multi-layer system under test."*
2. *"I use `pytest` + `psycopg` to automate regression suites that verify ETL idempotency, database triggers/procedures, and SQL reconciliation parity in CI/CD—and I use Playwright to close the loop by verifying that the numbers rendered in the BI/web UI match the PostgreSQL source of truth."*
