-- 02_sales_returns.sql
-- Separate sales from returns, and both from order corrections.
--
-- Cancellation invoices (prefix C) mix two things:
--   * order corrections: a line cancelled within 24 hours, reversing a sale
--     line exactly (same customer, product, unit price and quantity). These
--     include two mistaken bulk orders: 80,995 paper craft kits (GBP 168k,
--     Dec 2011) and 74,215 storage jars (GBP 77k, Jan 2011), each cancelled
--     within 20 minutes.
--   * returns: every other cancellation line.
-- An order correction was never a real sale, so both its lines are left out
-- of v_sales and v_returns.

-- One-to-one matching. Each cancellation looks for the latest exact sale line
-- in the previous 24 hours. When several identical sale lines share that
-- timestamp (the same item added twice), they are paired in order.
DROP TABLE IF EXISTS order_corrections;
CREATE TABLE order_corrections AS
WITH cancels AS MATERIALIZED (
    SELECT
        c.line_id     AS cancel_line_id,
        c.customer_id,
        c.stock_code,
        c.price,
        -c.quantity   AS quantity,
        c.invoice_ts  AS cancel_ts,
        (SELECT MAX(s.invoice_ts)
           FROM stg_lines AS s
          WHERE s.customer_id = c.customer_id
            AND s.stock_code  = c.stock_code
            AND s.price       = c.price
            AND s.quantity    = -c.quantity
            AND s.invoice_type = 'Sale'
            AND s.invoice_ts BETWEEN datetime(c.invoice_ts, '-1 day') AND c.invoice_ts
        ) AS sale_ts
    FROM stg_lines AS c
    WHERE c.invoice_type = 'Cancellation' AND c.line_type = 'Product'
      AND c.price > 0 AND c.quantity < 0 AND c.customer_id IS NOT NULL
),
matched AS MATERIALIZED (
    SELECT *,
           ROW_NUMBER() OVER (PARTITION BY customer_id, stock_code, price, quantity, sale_ts
                              ORDER BY cancel_ts, cancel_line_id) AS rn
    FROM cancels
    WHERE sale_ts IS NOT NULL
),
candidate_sales AS MATERIALIZED (
    SELECT s.line_id AS sale_line_id, s.customer_id, s.stock_code, s.price, s.quantity,
           s.invoice_ts AS sale_ts,
           ROW_NUMBER() OVER (PARTITION BY s.customer_id, s.stock_code, s.price, s.quantity, s.invoice_ts
                              ORDER BY s.line_id) AS rn
    FROM stg_lines AS s
    JOIN (SELECT DISTINCT customer_id, stock_code, price, quantity, sale_ts FROM matched) AS k
      ON  s.customer_id = k.customer_id AND s.stock_code = k.stock_code
      AND s.price = k.price AND s.quantity = k.quantity AND s.invoice_ts = k.sale_ts
    WHERE s.invoice_type = 'Sale'
)
SELECT
    m.cancel_line_id,
    cs.sale_line_id,
    m.customer_id,
    m.stock_code,
    m.quantity,
    m.price,
    m.quantity * m.price AS value,
    cs.sale_ts,
    m.cancel_ts,
    ROUND((julianday(m.cancel_ts) - julianday(cs.sale_ts)) * 24 * 60) AS minutes_to_cancel
FROM matched AS m
JOIN candidate_sales AS cs
  ON  cs.customer_id = m.customer_id AND cs.stock_code = m.stock_code
  AND cs.price = m.price AND cs.quantity = m.quantity
  AND cs.sale_ts = m.sale_ts AND cs.rn = m.rn;

CREATE UNIQUE INDEX ix_corr_sale   ON order_corrections (sale_line_id);
CREATE UNIQUE INDEX ix_corr_cancel ON order_corrections (cancel_line_id);

-- Sales: product lines on sale invoices, positive quantity and price, not
-- later corrected. Lines without a customer ID stay in (they count toward
-- revenue, but not toward customer analysis).
DROP VIEW IF EXISTS v_sales;
CREATE VIEW v_sales AS
SELECT l.*
FROM stg_lines AS l
WHERE l.invoice_type = 'Sale' AND l.line_type = 'Product'
  AND l.quantity > 0 AND l.price > 0
  AND NOT EXISTS (SELECT 1 FROM order_corrections AS oc WHERE oc.sale_line_id = l.line_id);

-- Returns: product lines on cancellation invoices, not order corrections.
-- revenue_abs and units_returned are positive.
DROP VIEW IF EXISTS v_returns;
CREATE VIEW v_returns AS
SELECT l.*,
       -l.revenue  AS revenue_abs,
       -l.quantity AS units_returned
FROM stg_lines AS l
WHERE l.invoice_type = 'Cancellation' AND l.line_type = 'Product'
  AND l.quantity < 0 AND l.price > 0
  AND NOT EXISTS (SELECT 1 FROM order_corrections AS oc WHERE oc.cancel_line_id = l.line_id);

-- Everything left out of v_sales and v_returns, for the reconciliation in the
-- README: non-product lines, zero-price lines, bad-debt adjustments and order
-- corrections.
DROP VIEW IF EXISTS v_excluded_summary;
CREATE VIEW v_excluded_summary AS
SELECT
    CASE
        WHEN invoice_type = 'Adjustment'                          THEN 'Bad-debt adjustment (A invoices)'
        WHEN line_type <> 'Product'                               THEN line_type
        WHEN price <= 0                                           THEN 'Zero or negative price (product lines)'
        WHEN EXISTS (SELECT 1 FROM order_corrections AS oc
                     WHERE oc.sale_line_id = l.line_id)           THEN 'Order correction: sale line'
        WHEN EXISTS (SELECT 1 FROM order_corrections AS oc
                     WHERE oc.cancel_line_id = l.line_id)         THEN 'Order correction: cancellation line'
        ELSE 'Other'
    END                    AS reason,
    COUNT(*)               AS lines,
    ROUND(SUM(revenue), 2) AS value
FROM stg_lines AS l
WHERE NOT (invoice_type = 'Sale' AND line_type = 'Product' AND quantity > 0 AND price > 0
           AND NOT EXISTS (SELECT 1 FROM order_corrections AS oc WHERE oc.sale_line_id = l.line_id))
  AND NOT (invoice_type = 'Cancellation' AND line_type = 'Product' AND quantity < 0 AND price > 0
           AND NOT EXISTS (SELECT 1 FROM order_corrections AS oc WHERE oc.cancel_line_id = l.line_id))
GROUP BY 1;
