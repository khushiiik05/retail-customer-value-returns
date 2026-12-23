-- 01_staging.sql
-- One cleaned row per invoice line. raw_retail stays untouched.
--
-- Materialized as a table, not a view: 02_sales_returns.sql matches each
-- cancellation to the sale it reverses, which joins 1M lines to themselves
-- and needs an index.
--
-- Cleaning rules:
--   * The two yearly sheets overlap: both hold 1-9 Dec 2010 (22,523 identical
--     rows). The second sheet's copy is dropped.
--   * Invoice type from the invoice prefix: C = cancellation, A = bad-debt
--     adjustment, otherwise a sale.
--   * Stock codes are trimmed and upper-cased (174 codes appear in two cases).
--   * Lines are classed as products or one of five non-product types
--     (postage, fees, manual entries and adjustments, tests, gift vouchers).
--   * Country names standardized (EIRE, RSA, USA).
-- Lines that exactly repeat another line on the same invoice are kept: they
-- are the same item added more than once (0.3% of revenue).

DROP TABLE IF EXISTS stg_lines;
CREATE TABLE stg_lines AS
WITH cleaned AS (
    SELECT
        r.rowid                                   AS line_id,
        r.sheet,
        r.invoice,
        UPPER(TRIM(r.stock_code))                 AS stock_code,
        NULLIF(TRIM(r.description), '')           AS description,
        CAST(r.quantity AS INTEGER)               AS quantity,
        r.invoice_ts,
        CAST(r.price AS REAL)                     AS price,
        CAST(NULLIF(r.customer_id, '') AS INTEGER) AS customer_id,
        CASE r.country
            WHEN 'EIRE' THEN 'Ireland'
            WHEN 'RSA'  THEN 'South Africa'
            WHEN 'USA'  THEN 'United States'
            ELSE r.country
        END                                       AS country
    FROM raw_retail AS r
    WHERE NOT (r.sheet = 'Year 2010-2011' AND r.invoice_ts < '2010-12-10')
)
SELECT
    line_id,
    sheet,
    invoice,
    CASE WHEN invoice LIKE 'C%' THEN 'Cancellation'
         WHEN invoice LIKE 'A%' THEN 'Adjustment'
         ELSE 'Sale' END                          AS invoice_type,
    stock_code,
    CASE
        WHEN stock_code IN ('POST', 'DOT', 'C2', 'C3')            THEN 'Postage and carriage'
        WHEN stock_code IN ('BANK CHARGES', 'AMAZONFEE', 'CRUK')  THEN 'Fees and commission'
        WHEN stock_code IN ('M', 'ADJUST', 'ADJUST2', 'B', 'D', 'S') THEN 'Manual entry or adjustment'
        WHEN stock_code LIKE 'TEST%'                              THEN 'Test'
        WHEN stock_code LIKE 'GIFT%'                              THEN 'Gift voucher'
        ELSE 'Product'
    END                                           AS line_type,
    description,
    quantity,
    price,
    quantity * price                              AS revenue,
    invoice_ts,
    substr(invoice_ts, 1, 10)                     AS invoice_date,
    substr(invoice_ts, 1, 7) || '-01'             AS month_start,
    customer_id,
    country
FROM cleaned;

CREATE INDEX ix_stg_match   ON stg_lines (customer_id, stock_code, price, quantity, invoice_ts);
CREATE INDEX ix_stg_type    ON stg_lines (invoice_type, line_type);
CREATE INDEX ix_stg_invoice ON stg_lines (invoice);

-- Canadian retail sales, Canada level, unadjusted (seasonality needs the raw
-- pattern). Two Statistics Canada tables: 20-10-0008-01 (archived, used for
-- the retailer's own years) and 20-10-0056-01 (its replacement, 2017 on).
-- VALUE is in thousands of dollars.
DROP VIEW IF EXISTS stg_canada_retail;
CREATE VIEW stg_canada_retail AS
SELECT ref_date || '-01'               AS month_start,
       'Total retail sales'            AS series,
       '20-10-0008-01'                 AS source_table,
       value * 1000                    AS sales_dollars,
       status
FROM raw_canada_retail_archived
WHERE geo = 'Canada' AND naics = 'Retail trade [44-45]' AND adjustments = 'Unadjusted'
  AND value IS NOT NULL
UNION ALL
SELECT ref_date || '-01',
       sales,
       '20-10-0056-01',
       value * 1000,
       status
FROM raw_canada_retail
WHERE geo = 'Canada' AND naics = 'Retail trade [44-45]' AND adjustments = 'Unadjusted'
  AND value IS NOT NULL;
