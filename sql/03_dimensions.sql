-- 03_dimensions.sql
-- Star schema dimensions: date (daily), product, customer, country.

-- Daily calendar over the trading period (1 Dec 2009 to 9 Dec 2011).
-- season_year runs December to November, so each of the two complete
-- 12-month periods contains one Christmas season. December 2011 has only
-- 9 days of data and is marked partial.
DROP TABLE IF EXISTS dim_date;
CREATE TABLE dim_date AS
WITH RECURSIVE days(date) AS (
    SELECT MIN(invoice_date) FROM stg_lines
    UNION ALL
    SELECT date(date, '+1 day') FROM days WHERE date < (SELECT MAX(invoice_date) FROM stg_lines)
)
SELECT
    date,
    CAST(strftime('%Y', date) AS INTEGER)                              AS year,
    CAST(strftime('%m', date) AS INTEGER)                              AS month_num,
    substr(date, 1, 7) || '-01'                                        AS month_start,
    substr('JanFebMarAprMayJunJulAugSepOctNovDec',
           3 * CAST(strftime('%m', date) AS INTEGER) - 2, 3) || ' ' || strftime('%Y', date) AS month_label,
    'Q' || ((CAST(strftime('%m', date) AS INTEGER) + 2) / 3) || ' ' || strftime('%Y', date) AS quarter_label,
    CASE CAST(strftime('%w', date) AS INTEGER) WHEN 0 THEN 7 ELSE CAST(strftime('%w', date) AS INTEGER) END AS weekday_num,
    substr('SunMonTueWedThuFriSat', 3 * CAST(strftime('%w', date) AS INTEGER) + 1, 3) AS weekday,
    CASE
        WHEN date < '2010-12-01' THEN 'Dec 2009 - Nov 2010'
        WHEN date < '2011-12-01' THEN 'Dec 2010 - Nov 2011'
        ELSE 'Dec 2011 (partial)'
    END                                                                AS season_year,
    (date >= '2011-12-01')                                             AS is_partial_month
FROM days;

-- Products: every stock code with a sale or a return. A code can carry several
-- descriptions over time; the most frequent one is used (ties go to the most
-- recent). product_label adds the code because some descriptions are shared.
DROP TABLE IF EXISTS dim_product;
CREATE TABLE dim_product AS
WITH codes AS (
    SELECT stock_code FROM v_sales
    UNION
    SELECT stock_code FROM v_returns
),
descs AS (
    SELECT stock_code, description, COUNT(*) AS n, MAX(invoice_ts) AS last_seen
    FROM stg_lines
    WHERE line_type = 'Product' AND price > 0 AND description IS NOT NULL
    GROUP BY stock_code, description
),
best_desc AS (
    SELECT stock_code, description,
           ROW_NUMBER() OVER (PARTITION BY stock_code ORDER BY n DESC, last_seen DESC) AS rn,
           COUNT(*) OVER (PARTITION BY stock_code) AS n_descriptions
    FROM descs
),
sold AS (
    SELECT stock_code, MIN(invoice_date) AS first_sold, MAX(invoice_date) AS last_sold
    FROM v_sales GROUP BY stock_code
),
prices AS (
    SELECT stock_code, price, COUNT(*) AS n,
           ROW_NUMBER() OVER (PARTITION BY stock_code ORDER BY COUNT(*) DESC, price) AS rn
    FROM v_sales GROUP BY stock_code, price
)
SELECT
    c.stock_code,
    COALESCE(d.description, '(no description)')                    AS description,
    COALESCE(d.description, '(no description)') || ' [' || c.stock_code || ']' AS product_label,
    COALESCE(d.n_descriptions, 0)                                  AS n_descriptions,
    p.price                                                        AS typical_price,
    s.first_sold,
    s.last_sold
FROM codes AS c
LEFT JOIN best_desc AS d ON d.stock_code = c.stock_code AND d.rn = 1
LEFT JOIN prices    AS p ON p.stock_code = c.stock_code AND p.rn = 1
LEFT JOIN sold      AS s ON s.stock_code = c.stock_code;

-- Countries, grouped into three regions.
DROP TABLE IF EXISTS dim_country;
CREATE TABLE dim_country AS
SELECT DISTINCT
    country,
    CASE
        WHEN country = 'United Kingdom' THEN 'United Kingdom'
        WHEN country = 'Unspecified' THEN 'Unspecified'
        WHEN country IN ('Austria', 'Belgium', 'Channel Islands', 'Cyprus', 'Czech Republic', 'Denmark',
                         'European Community', 'Finland', 'France', 'Germany', 'Greece', 'Iceland',
                         'Ireland', 'Italy', 'Lithuania', 'Malta', 'Netherlands', 'Norway', 'Poland',
                         'Portugal', 'Spain', 'Sweden', 'Switzerland') THEN 'Rest of Europe'
        ELSE 'Rest of world'
    END AS region
FROM stg_lines;

-- Customers with at least one purchase (customer analysis excludes lines
-- without a customer ID). Country is the one on most of their invoices.
-- cohort_month is the month of the first purchase in the data: the December
-- 2009 cohort also holds every customer who was already active before the
-- data starts.
DROP TABLE IF EXISTS dim_customer;
CREATE TABLE dim_customer AS
WITH inv AS (
    SELECT customer_id, invoice, MIN(invoice_date) AS invoice_date, MIN(country) AS country
    FROM v_sales
    WHERE customer_id IS NOT NULL
    GROUP BY customer_id, invoice
),
country_rank AS (
    SELECT customer_id, country,
           ROW_NUMBER() OVER (PARTITION BY customer_id ORDER BY COUNT(*) DESC, MAX(invoice_date) DESC) AS rn
    FROM inv GROUP BY customer_id, country
)
SELECT
    i.customer_id,
    cr.country,
    MIN(i.invoice_date)                           AS first_purchase_date,
    substr(MIN(i.invoice_date), 1, 7) || '-01'    AS cohort_month,
    MAX(i.invoice_date)                           AS last_purchase_date,
    COUNT(*)                                      AS invoices,
    COUNT(*) >= 2                                 AS is_repeat
FROM inv AS i
JOIN country_rank AS cr ON cr.customer_id = i.customer_id AND cr.rn = 1
GROUP BY i.customer_id, cr.country;
