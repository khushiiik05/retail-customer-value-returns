-- 05_kpis.sql
-- KPI views. Revenue = quantity x unit price on merchandise lines (v_sales).
-- Postage, fees and manual entries are excluded, and listed in v_excluded_summary.

-- Monthly KPIs: revenue, units, basket size, customers, returns.
-- December 2011 has 9 days of data and is marked partial.
DROP VIEW IF EXISTS v_kpi_monthly;
CREATE VIEW v_kpi_monthly AS
WITH s AS (
    SELECT month_start,
           SUM(revenue)                 AS revenue,
           SUM(quantity)                AS units,
           COUNT(*)                     AS lines,
           COUNT(DISTINCT invoice)      AS invoices,
           COUNT(DISTINCT customer_id)  AS customers
    FROM v_sales GROUP BY month_start
),
r AS (
    SELECT month_start, SUM(revenue_abs) AS return_value, SUM(units_returned) AS units_returned
    FROM v_returns GROUP BY month_start
),
n AS (
    SELECT cohort_month AS month_start, COUNT(*) AS new_customers
    FROM dim_customer GROUP BY cohort_month
)
SELECT
    s.month_start,
    substr('JanFebMarAprMayJunJulAugSepOctNovDec', 3 * CAST(substr(s.month_start, 6, 2) AS INTEGER) - 2, 3)
        || ' ' || substr(s.month_start, 1, 4)              AS month_label,
    ROUND(s.revenue, 2)                                     AS revenue,
    s.units,
    s.invoices,
    s.customers,
    ROUND(s.revenue / s.invoices, 2)                        AS avg_basket_value,
    ROUND(1.0 * s.lines / s.invoices, 2)                    AS avg_lines_per_invoice,
    ROUND(COALESCE(r.return_value, 0), 2)                   AS return_value,
    ROUND(COALESCE(r.return_value, 0) / s.revenue, 4)       AS return_rate,
    COALESCE(n.new_customers, 0)                            AS new_customers,
    s.customers - COALESCE(n.new_customers, 0)              AS returning_customers,
    (s.month_start = '2011-12-01')                          AS is_partial_month
FROM s
LEFT JOIN r USING (month_start)
LEFT JOIN n USING (month_start);

-- Country KPIs over the whole period.
DROP VIEW IF EXISTS v_kpi_country;
CREATE VIEW v_kpi_country AS
WITH s AS (
    SELECT country, SUM(revenue) AS revenue, COUNT(DISTINCT invoice) AS invoices,
           COUNT(DISTINCT customer_id) AS customers
    FROM v_sales GROUP BY country
),
r AS (SELECT country, SUM(revenue_abs) AS return_value FROM v_returns GROUP BY country)
SELECT
    s.country,
    c.region,
    ROUND(s.revenue, 2)                                         AS revenue,
    ROUND(s.revenue / (SELECT SUM(revenue) FROM v_sales), 4)    AS revenue_share,
    s.invoices,
    s.customers,
    ROUND(s.revenue / s.invoices, 2)                            AS avg_basket_value,
    ROUND(COALESCE(r.return_value, 0), 2)                       AS return_value,
    ROUND(COALESCE(r.return_value, 0) / s.revenue, 4)           AS return_rate
FROM s
JOIN dim_country AS c USING (country)
LEFT JOIN r USING (country);

-- Product scorecard: sales, returns and how concentrated the returns are.
-- excess_return_value = returns above what the average return rate would give
-- for the product's revenue, the ranking for products to review.
-- still_on_sale = sold in the last 90 days of the data; a discontinued product
-- needs no fix.
DROP VIEW IF EXISTS v_product_scorecard;
CREATE VIEW v_product_scorecard AS
WITH s AS (
    SELECT stock_code, SUM(revenue) AS revenue, SUM(quantity) AS units_sold,
           COUNT(DISTINCT invoice) AS invoices, COUNT(DISTINCT customer_id) AS customers
    FROM v_sales GROUP BY stock_code
),
r AS (
    SELECT stock_code, SUM(revenue_abs) AS return_value, SUM(units_returned) AS units_returned,
           COUNT(DISTINCT invoice) AS return_invoices, COUNT(DISTINCT customer_id) AS return_customers
    FROM v_returns GROUP BY stock_code
),
top_returner AS (
    SELECT stock_code, MAX(value) AS top_customer_value
    FROM (SELECT stock_code, customer_id, SUM(revenue_abs) AS value
          FROM v_returns WHERE customer_id IS NOT NULL GROUP BY stock_code, customer_id)
    GROUP BY stock_code
),
overall AS (
    SELECT (SELECT SUM(revenue_abs) FROM v_returns) / (SELECT SUM(revenue) FROM v_sales) AS rate
)
SELECT
    s.stock_code,
    p.description,
    ROUND(s.revenue, 2)                                          AS revenue,
    s.units_sold,
    s.invoices,
    s.customers,
    ROUND(COALESCE(r.return_value, 0), 2)                        AS return_value,
    COALESCE(r.units_returned, 0)                                AS units_returned,
    COALESCE(r.return_invoices, 0)                               AS return_invoices,
    COALESCE(r.return_customers, 0)                              AS return_customers,
    ROUND(COALESCE(r.return_value, 0) / s.revenue, 4)            AS return_rate,
    ROUND(t.top_customer_value / r.return_value, 3)              AS top_customer_share_of_returns,
    ROUND(COALESCE(r.return_value, 0) - o.rate * s.revenue, 2)   AS excess_return_value,
    p.last_sold,
    (p.last_sold >= (SELECT date(MAX(invoice_date), '-90 days') FROM v_sales)) AS still_on_sale
FROM s
JOIN dim_product AS p USING (stock_code)
LEFT JOIN r USING (stock_code)
LEFT JOIN top_returner AS t USING (stock_code)
CROSS JOIN overall AS o;

-- Top 20 products by revenue.
DROP VIEW IF EXISTS v_top_products;
CREATE VIEW v_top_products AS
SELECT
    ROW_NUMBER() OVER (ORDER BY revenue DESC)                     AS revenue_rank,
    stock_code, description, revenue,
    ROUND(revenue / (SELECT SUM(revenue) FROM v_sales), 4)        AS revenue_share,
    units_sold, invoices, customers, return_value, return_rate
FROM v_product_scorecard
ORDER BY revenue DESC
LIMIT 20;

-- Products to review for returns. A product is flagged when it is
--   * material: GBP 5,000+ revenue (888 products, 76% of revenue), and
--   * high: its return rate is at least twice the average.
-- The flag then says where to look:
--   * 'Review: product' when the returns are broad (5+ customers, and no
--     single customer accounts for half the returned value): likely a product,
--     description or packing problem;
--   * 'Review: customer' when one buyer drives them: a conversation with that
--     account, not a product fix.
-- Ranked by excess return value.
DROP VIEW IF EXISTS v_product_returns;
CREATE VIEW v_product_returns AS
WITH overall AS (
    SELECT (SELECT SUM(revenue_abs) FROM v_returns) / (SELECT SUM(revenue) FROM v_sales) AS rate
)
SELECT
    ps.*,
    ROUND(ps.return_rate / o.rate, 1)                             AS rate_vs_average,
    CASE
        WHEN ps.revenue < 5000 OR ps.return_rate < 2 * o.rate      THEN 'No'
        WHEN ps.return_customers >= 5
         AND ps.top_customer_share_of_returns < 0.5                THEN 'Review: product'
        ELSE 'Review: customer'
    END                                                           AS review_flag
FROM v_product_scorecard AS ps
CROSS JOIN overall AS o
WHERE ps.return_value > 0;

-- Repeat purchase. Two views of it:
--   * any repeat in the data (2+ invoices), by region. The December 2009 cohort
--     includes customers active before the data starts, which flatters this.
--   * new customers only (first purchase Jan 2010 to Sep 2011): share who buy
--     again within 90 days, a window every one of them can be observed for.
DROP VIEW IF EXISTS v_repeat_purchase;
CREATE VIEW v_repeat_purchase AS
WITH inv AS (
    SELECT DISTINCT customer_id, invoice, invoice_date FROM v_sales WHERE customer_id IS NOT NULL
),
ranked AS (
    SELECT customer_id, invoice_date,
           ROW_NUMBER() OVER (PARTITION BY customer_id ORDER BY invoice_date, invoice) AS n
    FROM inv
),
second AS (
    SELECT c.customer_id, c.first_purchase_date, r.invoice_date AS second_date
    FROM dim_customer AS c
    LEFT JOIN ranked AS r ON r.customer_id = c.customer_id AND r.n = 2
),
cust AS (
    SELECT c.customer_id, c.is_repeat, k.region FROM dim_customer AS c JOIN dim_country AS k USING (country)
)
SELECT 1 AS sort_order, 'All customers' AS customer_group,
       'Customers with 2+ invoices' AS measure,
       COUNT(*) AS customers, SUM(is_repeat) AS repeat_customers,
       ROUND(AVG(is_repeat), 4) AS repeat_share
FROM cust
UNION ALL
SELECT CASE region WHEN 'United Kingdom' THEN 2 WHEN 'Rest of Europe' THEN 3
                   WHEN 'Rest of world' THEN 4 ELSE 5 END,
       region, 'Customers with 2+ invoices',
       COUNT(*), SUM(is_repeat), ROUND(AVG(is_repeat), 4)
FROM cust GROUP BY region
UNION ALL
SELECT 6, 'New customers, Jan 2010 to Sep 2011',
       'Buy again within 90 days of first purchase',
       COUNT(*),
       SUM(second_date IS NOT NULL AND julianday(second_date) - julianday(first_purchase_date) <= 90),
       ROUND(AVG(second_date IS NOT NULL AND julianday(second_date) - julianday(first_purchase_date) <= 90), 4)
FROM second
WHERE first_purchase_date BETWEEN '2010-01-01' AND '2011-09-09';
