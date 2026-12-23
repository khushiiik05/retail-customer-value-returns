# Customer value, retention and returns: an online giftware retailer

Which customers and products drive sales and repeat purchases, where returns hurt, and what a retail team should change. Built with **SQL (SQLite), Python (pandas) and Power BI** on 1.07 million invoice lines from a UK online retailer, with Canadian retail sales as seasonal context.

## Business problem

A merchandising or CRM team at a retailer has to decide **which customers to protect or win back, which products to fix, and when to plan for the peak**. The work answers four questions:

1. Which products, countries and months drive revenue, and what does a typical order look like? (SQL + Power BI sales page)
2. Which customer segments bring the revenue, and how many new customers come back? (RFM segmentation and cohort retention in Python)
3. Where do returns hurt, and is the cause the product or the buyer? (SQL product scorecard + Power BI returns page)
4. How does the retailer's seasonality compare with Canadian retail? (Statistics Canada tables, as context)

**The retailer is a model, not a Canadian business.** It is UK-based, sells all-occasion giftware online, and many of its customers are wholesalers. **The data has no promotion, cost or margin fields, so the analysis covers revenue, retention and returns, not profit.**

## Data

| Source | What is used | Coverage | Licence and credit |
|---|---|---|---|
| [UCI Online Retail II](https://archive.ics.uci.edu/dataset/502/online+retail+ii) | All 1,067,371 invoice lines: invoice, stock code, description, quantity, timestamp, unit price, customer ID, country | 1 Dec 2009 to 9 Dec 2011 | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). *Chen, D. (2012). Online Retail II [Dataset]. UCI Machine Learning Repository. https://doi.org/10.24432/C5CG6D.* Changes: the two yearly sheets are stacked into one CSV; all cleaning is done in SQL views. |
| [Statistics Canada Table 20-10-0056-01](https://www150.statcan.gc.ca/t1/tbl1/en/tv.action?pid=2010005601), Monthly retail trade sales by province and territory | Canada, retail trade, unadjusted: total retail sales and retail e-commerce sales | Jan 2017 to Sep 2026 (2023-2025 used) | [Statistics Canada Open Licence](https://www.statcan.gc.ca/en/terms-conditions/open-licence). *Adapted from Statistics Canada, Table 20-10-0056-01 Monthly retail trade sales by province and territory. This does not constitute an endorsement by Statistics Canada of this product.* |
| [Statistics Canada Table 20-10-0008-01](https://www150.statcan.gc.ca/t1/tbl1/en/tv.action?pid=2010000801), Retail trade sales by province and territory (archived) | Canada, retail trade, unadjusted total | Jan 1991 to Dec 2022 (Dec 2009 to Nov 2011 used) | Statistics Canada Open Licence. *Adapted from Statistics Canada, Table 20-10-0008-01 Retail trade sales by province and territory (archived). This does not constitute an endorsement by Statistics Canada of this product.* |

`scripts/download_data.py` fetches all three and converts the Excel workbook to one CSV. It records SHA-256 checksums and credit lines in `data/raw/MANIFEST.json`. The raw files are not modified.

**Why two Canadian tables:** the current table, 20-10-0056-01, starts in 2017, so it can't show the retailer's own years. The archived table, 20-10-0008-01, covers them. Its retail total excludes non-store retailers (NAICS 454), so it is compared on shape only. Both are unadjusted, because seasonal adjustment removes exactly the pattern being compared.

**Known issues in the data (and what was done):**

- **The two yearly sheets overlap.** 1 to 9 December 2010 appears in both, identically (22,523 rows). → The second copy is dropped, leaving 1,044,848 lines. The build script checks that the overlap is exact.
- **Cancellations mix two different things.** Invoices starting with "C" (19,165 lines) are cancellations. Some reverse an order within minutes: for example, 80,995 paper craft kits (£168,470) were cancelled 12 minutes after the order. → A cancellation that exactly matches an earlier sale is treated as an **order correction**, and both lines are dropped from sales and returns. The match needs the same customer, product, price and quantity, within 24 hours, one to one. That covers 1,332 pairs, £349,936. The remaining 16,642 merchandise cancellation lines (£369,757) are **returns**.
- **Not every stock code is a product.** The data includes:
  - postage (£433k);
  - Amazon fees, bank charges and charity commission (−£265k);
  - manual adjustments (−£94k);
  - bad-debt write-offs on "A" invoices (−£148k);
  - gift vouchers and test lines.
  → All of these are excluded from revenue and listed in `v_excluded_summary`.
- **Zero-price lines.** 5,973 merchandise lines have a price of zero, mostly stock adjustments with no value. → Dropped.
- **Missing customer IDs.** 2,922 invoices, **13.3% of revenue**, have no customer ID. → Kept in sales totals but left out of all customer analysis (RFM, cohorts, repeat rates).
- **Stock codes differ by case** (174 codes) and one has trailing spaces. → Codes are trimmed and upper-cased. A code can have several descriptions; the most frequent one is used.
- **Country names:** EIRE, RSA and USA are renamed Ireland, South Africa and United States. "Unspecified" is kept.
- **Repeated lines on one invoice** (11,812 lines, £54k, 0.3% of revenue) are kept. They are the same item added more than once, with different quantities in some cases, not duplicated records.
- **December 2011 has 9 days of data.** It is marked partial and left out of trends, seasonality and retention.

## Approach

1. **SQL** (`sql/`, run in order):
   - Load the raw files as text.
   - `stg_lines` removes the sheet overlap, standardizes codes and countries, and labels each line (product, postage, fee, adjustment, test, voucher).
   - `order_corrections` matches cancellations to the sales they reverse. `v_sales` and `v_returns` follow.
   - A star schema: `dim_date`, `dim_product`, `dim_country`, `dim_customer`, `fact_invoice` and `fact_product_month`.
   - KPI views cover monthly and country KPIs, the top 20 products, repeat purchase, and a product return scorecard that flags products to review.
   - The build script checks row counts, the overlap, the one-to-one corrections and revenue reconciliation, and that no key is orphaned.
2. **Python** (`notebooks/retail_customer_analysis.ipynb`):
   - **RFM:** recency, frequency and monetary quintiles, and five segments.
   - **Cohort retention:** a matrix by month of first purchase.
   - **Basket analysis:** pair support, confidence and lift for the top 50 products.
   - **Returns review:** which flagged products are still on sale, and which accounts drive returns.
   - **Seasonality:** a monthly index (month ÷ average month × 100) against the two Canadian tables.
3. **Power BI** (`powerbi/retail_customer_value.pbix`): star schema over the exported tables, DAX measures, and three pages: sales and products, customers (segments and retention), and returns.

## Key findings

**1. A quarter of customers bring 70% of revenue, and £1.5M of past revenue sits with customers who have stopped buying.**

- **Champions:** 1,467 customers, 25% of the base, with **70% of revenue**. Their median is 10 invoices, and their last order was a median of 17 days before the data ends.
- **At risk:** 828 customers who used to order regularly but haven't ordered for a median of **374 days**. They brought **£1.50M (9% of revenue)**. They also return the most: **4.2%** of what they bought, or 2.8% without one account.
- **Orders are wholesale-sized:** the median invoice is £302 with 16 lines. Invoices over £1,000 are 8.6% of orders but 43% of revenue.

![RFM segments](notebooks/figures/rfm_segments.png)

**2. About one in five new customers buys again in any given month. Christmas-season customers come back half as often, and the retailer peaks a month before Canadian retail.**

- **Retention of new cohorts:** 20.9% buy in month 1, and **18.4% in month 12**. Over the whole period, 72% of customers ordered more than once.
- **Christmas-season customers:** those first won from September to December 2010 bought in only **10.9%** of later months (months 2 to 10), against **20.6%** for customers won earlier in 2010. They come back the next autumn: 19-25% at month 12.
- **Seasonality:** the retailer's sales peak in **November at 183** (100 = an average month). Canadian retail in the same years peaks in December at 113. Canadian online retail in 2023-2025 is closer in shape, peaking at about 130 in both November and December.

![Cohort retention](notebooks/figures/cohort_retention.png)

![Seasonality against Canadian retail](notebooks/figures/seasonality.png)

**3. Returns are 1.9% of revenue, and they are concentrated in a few accounts and products.**

- **Accounts:** six accounts hold **22% of all returned value**. In Spain (13.2% return rate), Denmark and France, one customer makes up 78-95% of the country's returns.
- **Products:** of the products still on sale, **36 have returns spread across many customers**, £31k above the average rate.
  - The **Regency cakestand**, the best seller (£329k), is returned at **4.4%, 2.3 times the average**, by 186 different customers.
  - The red retrospot cake stand (5.7%) and the 9-piece retrospot baking set (8.7%) follow the same pattern.
- **Single-buyer products:** 54 more are driven by one buyer, such as the fairy cake flannel, where one customer is 99% of returns.
- **Cherry lights:** these had the largest product return problem (36% of their value returned), but 88% of those returns came in May and June 2010, after sales stopped. They need no action now.

![Products to review for returns](notebooks/figures/returns_review.png)

**Also:** customers buy ranges, not single items. The strongest product pairs are variants of one product: the red retrospot and Suki Charlotte bags (lift 10.7), two wooden frame finishes (10.6), and a cluster of six lunch-bag designs (lift 7-8).

## Power BI dashboard

**Page 1: Sales and products.** Revenue, invoices and basket size; revenue by month; seasonality against Canadian retail; top products and countries; products bought together.

![Sales and products](powerbi/screenshots/sales_products.png)

**Page 2: Customers.** RFM segments and their share of revenue, cohort retention, and new vs returning customers by month.

![Customers: segments and retention](powerbi/screenshots/customers.png)

**Page 3: Returns.** Return value and rate, monthly return rate, return rate by country, and the products to review.

![Returns](powerbi/screenshots/returns.png)

## Recommendation

**Win back the At-risk segment, re-contact Christmas buyers before their next season, and fix three products.**

- **Win back:** the 333 At-risk customers with a monetary score of 4 or 5. They hold **£1.16M of past revenue**, 77% of the segment's. Ask about returns when contacting them, since this segment returns the most.
- **Retain:** Champions and Loyal customers, 46% of the base and 84% of revenue. Flag any Champion whose gap since their last order is well past their usual gap.
- **Time the follow-up:** contact customers first won in September to December again in **August and September**, ahead of their next season, not in January. Have peak stock and staffing in place by October.
- **Review products:** check packaging, transit damage and descriptions for the **Regency cakestand, the red retrospot cake stand and the 9-piece retrospot baking set**, which together returned £22.1k, £13.7k above the average rate. The full list of 36 is in `product_returns.csv`.
- **Talk to accounts:** discuss the **single-buyer returns** with the accounts behind them. Two accounts returned about three quarters of what they bought.
- **Sell ranges:** show the rest of the range beside each product, and test sets for the Charlotte bags, lunch bags and picture frames.

**Assumptions:**

- Revenue stands in for value, because there is no margin data.
- A returned item is assumed to cost the business its sale value.
- The win-back and set ideas are untested. Run each as a controlled test before rolling it out.

## Limitations and next steps

- **No cost, margin or promotion data.** Product and customer value is measured in revenue, and the effect of promotions can't be separated.
- **The returns data has no reason codes.** "Product issue" and "single buyer" are inferred from how returns are spread across customers.
- **The order-correction rule is a judgement call:** an exact match within 24 hours. A wider window would move some returns into corrections.
- **13% of revenue has no customer ID,** so customer measures cover 87% of revenue.
- **Other measurement limits:**
  - The December 2009 cohort includes existing customers.
  - RFM scores are relative to this customer base.
  - Basket lift shows association, not cause.
- **Not Canadian, and from 2009-2011.** The Canadian tables are context for seasonal shape, not a benchmark.
- **Next steps:**
  - Test the win-back offer on half of the shortlist, and compare repeat orders after 90 days.
  - Track the three flagged products' return rates after any packaging change.
  - Add promotion-lift analysis if the 84.51° Complete Journey data is confirmed as publishable.
  - Write the one-page memo (`memo.pdf`).

## How to run it

Needs Python 3.11+ (built on 3.12.10) and about 700 MB of disk: the raw files are about 250 MB, and the database is about 420 MB. Power BI Desktop runs on Windows only.

```bash
python -m venv .venv
.venv\Scripts\activate            # macOS/Linux: source .venv/bin/activate
pip install -r requirements.txt

python scripts/download_data.py   # fetch the three sources, convert the workbook to CSV (checksums in MANIFEST.json)
python scripts/build_database.py  # SQLite load, SQL views, checks, Power BI exports
jupyter nbconvert --to notebook --execute --inplace notebooks/retail_customer_analysis.ipynb
```

Or open the notebook in Jupyter and run all cells. Then open `powerbi/retail_customer_value.pbix` in Power BI Desktop to see the report.

The large tables in `data/processed/` (`fact_invoice.csv`, `fact_product_month.csv`, `dim_customer.csv`, `dim_product.csv`, `product_returns.csv`, `rfm_customers.csv`) are not stored in the repo: the two scripts and the notebook recreate them. Every step can be re-run safely, and the results are deterministic.

The UCI file is fixed. The Statistics Canada tables are live: a later download may add months to 20-10-0056-01 or revise past values, which could shift the Canadian seasonality figures slightly. `MANIFEST.json` records the files used here (retrieved 12 December 2026).

## Repo layout

```
retail-customer-value-returns/
  README.md
  requirements.txt
  scripts/
    download_data.py              fetch + checksum the sources, workbook to CSV
    build_database.py             load to SQLite, run sql/, check, export
  data/
    raw/                          MANIFEST.json only (the downloads themselves are git-ignored)
    processed/                    summary tables: KPIs, segments, cohorts, pairs, seasonality
                                  (the large tables are git-ignored and rebuilt by the scripts)
    retail.db                     SQLite database (git-ignored, rebuilt by the script)
  sql/
    01_staging.sql                sheet overlap, codes, countries, line types, Canadian series
    02_sales_returns.sql          order corrections, v_sales, v_returns, exclusions
    03_dimensions.sql             dim_date, dim_product, dim_country, dim_customer
    04_facts.sql                  fact_invoice, fact_product_month
    05_kpis.sql                   monthly, country, product and repeat-purchase KPIs
  notebooks/
    retail_customer_analysis.ipynb  RFM, cohorts, basket pairs, returns, seasonality
    figures/                      charts used in this README
  powerbi/
    retail_customer_value.pbix    the Power BI report (data included, opens without running the scripts)
    screenshots/                  images of the three report pages
    theme.json                    report colours, matching the notebook charts
```
