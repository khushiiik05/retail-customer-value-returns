-- 04_facts.sql
-- Two fact tables for the report. The line-level detail (1M rows) stays in
-- SQLite; these grains answer every question the report asks.

-- One row per sales invoice: basket size, customers, revenue by country and day.
DROP TABLE IF EXISTS fact_invoice;
CREATE TABLE fact_invoice AS
SELECT
    invoice,
    MIN(invoice_ts)          AS invoice_ts,
    MIN(invoice_date)        AS invoice_date,
    MIN(customer_id)         AS customer_id,     -- one customer (or none) per invoice
    MIN(country)             AS country,
    COUNT(*)                 AS lines,
    COUNT(DISTINCT stock_code) AS products,
    SUM(quantity)            AS units,
    SUM(revenue)             AS revenue
FROM v_sales
GROUP BY invoice;

-- One row per product, month and country: sales and returns side by side, so
-- return rate = return_value / revenue at any level.
-- Returns are dated by the cancellation, not by the original sale.
DROP TABLE IF EXISTS fact_product_month;
CREATE TABLE fact_product_month AS
WITH s AS (
    SELECT month_start, stock_code, country,
           SUM(quantity) AS units_sold, SUM(revenue) AS revenue, COUNT(*) AS sale_lines
    FROM v_sales
    GROUP BY month_start, stock_code, country
),
r AS (
    SELECT month_start, stock_code, country,
           SUM(units_returned) AS units_returned, SUM(revenue_abs) AS return_value, COUNT(*) AS return_lines
    FROM v_returns
    GROUP BY month_start, stock_code, country
),
k AS (
    SELECT month_start, stock_code, country FROM s
    UNION
    SELECT month_start, stock_code, country FROM r
)
SELECT
    k.month_start,
    k.stock_code,
    k.country,
    COALESCE(s.units_sold, 0)     AS units_sold,
    COALESCE(s.revenue, 0)        AS revenue,
    COALESCE(s.sale_lines, 0)     AS sale_lines,
    COALESCE(r.units_returned, 0) AS units_returned,
    COALESCE(r.return_value, 0)   AS return_value,
    COALESCE(r.return_lines, 0)   AS return_lines
FROM k
LEFT JOIN s USING (month_start, stock_code, country)
LEFT JOIN r USING (month_start, stock_code, country);
