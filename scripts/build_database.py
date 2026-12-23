"""Load the raw files into SQLite, build the SQL layer and export Power BI tables.

Steps:
  1. Load each raw file into data/retail.db as text, untouched apart from
     snake_case column names (raw_retail, raw_canada_retail,
     raw_canada_retail_archived).
  2. Run sql/*.sql in file-name order.
  3. Check the results and export the star schema and KPI tables to data/processed/.

Run from the project root after scripts/download_data.py:
    python scripts/build_database.py
"""
import re
import sqlite3
from pathlib import Path

import pandas as pd

ROOT = Path(__file__).resolve().parent.parent
RAW = ROOT / "data" / "raw"
DB = ROOT / "data" / "retail.db"
SQL_DIR = ROOT / "sql"
OUT = ROOT / "data" / "processed"

RENAME = {"stockcode": "stock_code", "invoicedate": "invoice_ts",
          "north_american_industry_classification_system_naics": "naics"}

EXPORTS = {
    "dim_date.csv": "SELECT * FROM dim_date ORDER BY date",
    "dim_product.csv": "SELECT * FROM dim_product ORDER BY stock_code",
    "dim_customer.csv": "SELECT * FROM dim_customer ORDER BY customer_id",
    "dim_country.csv": "SELECT * FROM dim_country ORDER BY country",
    "fact_invoice.csv": "SELECT * FROM fact_invoice ORDER BY invoice_date, invoice",
    "fact_product_month.csv": "SELECT * FROM fact_product_month ORDER BY month_start, stock_code, country",
    "kpi_monthly.csv": "SELECT * FROM v_kpi_monthly ORDER BY month_start",
    "kpi_country.csv": "SELECT * FROM v_kpi_country ORDER BY revenue DESC",
    "top_products.csv": "SELECT * FROM v_top_products ORDER BY revenue_rank",
    "product_returns.csv": "SELECT * FROM v_product_returns ORDER BY excess_return_value DESC",
    "repeat_purchase.csv": "SELECT * FROM v_repeat_purchase ORDER BY sort_order",
    "excluded_summary.csv": "SELECT * FROM v_excluded_summary ORDER BY ABS(value) DESC",
    "canada_retail_monthly.csv": "SELECT * FROM stg_canada_retail ORDER BY series, month_start",
}


def snake(name: str) -> str:
    s = re.sub(r"[^0-9a-z]+", "_", name.strip().lower()).strip("_")
    return RENAME.get(s, s)


def load_csv(con: sqlite3.Connection, path: Path, table: str, numeric: tuple[str, ...] = ()) -> int:
    """Load a CSV as text (blanks kept as empty strings); `numeric` columns become numbers."""
    df = pd.read_csv(path, encoding="utf-8-sig", dtype=str, keep_default_na=False)
    df.columns = [snake(c) for c in df.columns]
    for col in numeric:
        df[col] = pd.to_numeric(df[col], errors="coerce")
    df.to_sql(table, con, if_exists="replace", index=False, chunksize=100_000)
    return len(df)


def load_raw(con: sqlite3.Connection) -> None:
    n = load_csv(con, RAW / "online_retail_II.csv", "raw_retail")
    print(f"  raw_retail: {n:,} rows")
    n = load_csv(con, RAW / "20100056.csv", "raw_canada_retail", numeric=("value",))
    print(f"  raw_canada_retail: {n:,} rows")
    n = load_csv(con, RAW / "20100008.csv", "raw_canada_retail_archived", numeric=("value",))
    print(f"  raw_canada_retail_archived: {n:,} rows")


def run_sql(con: sqlite3.Connection) -> None:
    for path in sorted(SQL_DIR.glob("*.sql")):
        con.executescript(path.read_text(encoding="utf-8"))
        print(f"  ran {path.name}")


def check(con: sqlite3.Connection) -> None:
    one = lambda q: con.execute(q).fetchone()[0]
    close = lambda a, b: abs(a - b) < 0.01

    # The sheet overlap is an exact copy: the second sheet holds as many rows
    # for 1-9 Dec 2010 as the first, and exactly those rows are dropped.
    overlap_1 = one("SELECT COUNT(*) FROM raw_retail WHERE sheet = 'Year 2009-2010' AND invoice_ts >= '2010-12-01'")
    overlap_2 = one("SELECT COUNT(*) FROM raw_retail WHERE sheet = 'Year 2010-2011' AND invoice_ts < '2010-12-10'")
    assert overlap_1 == overlap_2 > 0, "the two sheets no longer overlap exactly"
    assert one("SELECT COUNT(*) FROM stg_lines") == one("SELECT COUNT(*) FROM raw_retail") - overlap_2

    # Order corrections are one-to-one and value-neutral.
    n, n_sale, n_cancel = con.execute("""SELECT COUNT(*), COUNT(DISTINCT sale_line_id),
                                         COUNT(DISTINCT cancel_line_id) FROM order_corrections""").fetchone()
    assert n == n_sale == n_cancel > 0, "order corrections are not one-to-one"
    assert one("SELECT MAX(minutes_to_cancel) FROM order_corrections") <= 24 * 60

    # Sales and returns are clean, and sales + corrections = all valid product sale lines.
    assert one("SELECT COUNT(*) FROM v_sales WHERE quantity <= 0 OR price <= 0") == 0
    assert one("SELECT COUNT(*) FROM v_returns WHERE units_returned <= 0 OR price <= 0") == 0
    sales = one("SELECT SUM(revenue) FROM v_sales")
    corrections = one("SELECT SUM(value) FROM order_corrections")
    gross = one("""SELECT SUM(revenue) FROM stg_lines WHERE invoice_type = 'Sale' AND line_type = 'Product'
                   AND quantity > 0 AND price > 0""")
    assert close(sales + corrections, gross)

    # Facts reconcile to v_sales / v_returns.
    assert close(one("SELECT SUM(revenue) FROM fact_invoice"), sales)
    assert close(one("SELECT SUM(revenue) FROM fact_product_month"), sales)
    assert close(one("SELECT SUM(return_value) FROM fact_product_month"),
                 one("SELECT SUM(revenue_abs) FROM v_returns"))
    assert one("SELECT COUNT(*) FROM fact_invoice") == one("SELECT COUNT(DISTINCT invoice) FROM v_sales")
    # Every key in the facts exists in its dimension.
    for fact, key, dim in [("fact_product_month", "stock_code", "dim_product"),
                           ("fact_product_month", "country", "dim_country"),
                           ("fact_invoice", "country", "dim_country"),
                           ("fact_invoice", "invoice_date", "dim_date")]:
        orphans = one(f"SELECT COUNT(*) FROM {fact} WHERE {key} NOT IN (SELECT {key} FROM {dim})")
        assert orphans == 0, f"{fact}.{key} has {orphans} values missing from {dim}"
    assert one("""SELECT COUNT(*) FROM fact_invoice WHERE customer_id IS NOT NULL
                  AND customer_id NOT IN (SELECT customer_id FROM dim_customer)""") == 0

    # Canadian series: both tables present, no gaps.
    for table, lo, hi in [("20-10-0008-01", "2009-12-01", "2011-11-01"), ("20-10-0056-01", "2017-01-01", "2025-12-01")]:
        n_months = one(f"""SELECT COUNT(*) FROM stg_canada_retail WHERE source_table = '{table}'
                           AND series = 'Total retail sales' AND month_start BETWEEN '{lo}' AND '{hi}'""")
        expected = (int(hi[:4]) - int(lo[:4])) * 12 + int(hi[5:7]) - int(lo[5:7]) + 1
        assert n_months == expected, f"{table} has {n_months} months in {lo}..{hi}, expected {expected}"

    lines, inv, cust = con.execute("""SELECT COUNT(*), COUNT(DISTINCT invoice), COUNT(DISTINCT customer_id)
                                      FROM v_sales""").fetchone()
    print(f"  checks passed: {lines:,} sales lines, {inv:,} invoices, {cust:,} customers, "
          f"GBP {sales:,.0f} revenue; {n:,} order corrections (GBP {corrections:,.0f})")


def export(con: sqlite3.Connection) -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    for name, query in EXPORTS.items():
        df = pd.read_sql(query, con)
        df.to_csv(OUT / name, index=False)
        print(f"  exported {name}: {len(df):,} rows")


def main() -> None:
    DB.unlink(missing_ok=True)
    con = sqlite3.connect(DB)
    try:
        print("Loading raw files")
        load_raw(con)
        print("Building the SQL layer")
        run_sql(con)
        check(con)
        print("Exporting Power BI tables to data/processed/")
        export(con)
    finally:
        con.close()


if __name__ == "__main__":
    main()
