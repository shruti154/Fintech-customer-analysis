# Fintech Customer Behaviour & Retention Analysis

A product analytics exercise modelled on the data environment of a neobank (Monzo/Revolut-style),
examining customer lifetime value, churn drivers, RFM segmentation, and product adoption across
a simulated cohort of 1,000 customers spanning January 2022 to December 2024.

---

## Project Structure

```
fintech-customer-analysis/
├── setup_database.py      # Generates fintech_customers.db (SQLite, ~25 MB)
├── analysis.sql           # 12 annotated SQL queries
├── fintech_customers.db   # Generated database (run setup first)
└── README.md
```

## Quick Start

```bash
python setup_database.py          # generates the database
sqlite3 fintech_customers.db      # open the SQLite shell
.read analysis.sql                # run all 12 queries
```

Requires Python 3.10+ (stdlib only — no third-party dependencies).
Queries require SQLite 3.25+ for window function support.

---

## Data Model

Five tables are generated with referential integrity enforced via foreign keys
and indexed on high-cardinality join columns.

| Table | Rows | Description |
|---|---|---|
| `customers` | 1,000 | Demographics, plan type, acquisition channel, churn flag |
| `transactions` | 257,938 | Individual debit/credit events with category and merchant |
| `products` | 10 | Product catalogue: savings, lending, insurance, investment, plan tiers |
| `product_adoptions` | 1,914 | Customer–product relationships with adoption and cancellation dates |
| `support_events` | 524 | Customer-service interactions used as churn signal proxies |

### Key Design Decisions

**Customers** are distributed across three signup years (2022–2024) with a growth trajectory
(18 % / 35 % / 47 % split) to simulate an expanding user base. Plan distribution reflects
typical neobank economics: 59 % Basic, 30 % Premium, 10 % Metal.

**Transactions** are generated at realistic monthly frequencies by plan tier (Basic: ~13/month,
Premium: ~23/month, Metal: ~36/month) with per-transaction amounts scaled upward for premium
customers. Churning customers exhibit a programmatic activity decay in their final three months,
producing the declining-engagement signal that Query 12 is designed to detect.

**Churn** is modelled probabilistically — Base rates of 24 % (Basic), 14 % (Premium), and 7 %
(Metal) are modified by acquisition channel: referral customers churn at 25 % below the base
rate; paid-search customers churn at 25 % above. The resulting 19.0 % overall churn rate sits
within the range published by European neobanks (14 %–28 %).

---

## Business Questions & Findings

### Q1 — Monthly Active Users (MAU) Trend

The query computes MAU, total transaction volume, and a 3-month rolling average for the 18 months
to March 2025, using `LAG()` to derive month-on-month growth percentages. Rolling averages smooth
seasonal noise and expose the underlying trend line.

**Finding:** MAU across the tracked period ranges from ~570 to ~820, reflecting the growth
trajectory baked into signup-date distributions. The rolling 3-month average stabilises around
750–780 MAU in H2 2024, indicating the simulated base is approaching a steady state before
further acquisition investment would be needed to drive growth.

---

### Q2 — Acquisition Channel Performance

Ranks channels on average lifetime transaction volume, churn rate, and average transaction value.
`RANK() OVER (ORDER BY avg_ltv DESC)` is applied after aggregation to avoid re-scanning the table.

| Channel | Customers | Avg LTV (£) | Churn Rate | LTV Rank |
|---|---|---|---|---|
| paid_social | 263 | 24,003 | 23.2 % | 1 |
| organic | 333 | 23,738 | 16.2 % | 2 |
| referral | 251 | 23,139 | 14.7 % | 3 |
| paid_search | 153 | 22,531 | 24.8 % | 4 |

**Finding:** Paid social delivers the highest raw LTV but at the second-highest churn rate —
a tension that suggests a high-spending but less committed customer segment. Referral and organic
channels produce structurally lower churn (14.7 % and 16.2 % respectively), meaning their
adjusted or risk-weighted LTV likely exceeds paid social when retention is factored in.
Paid search performs worst on both dimensions: lowest LTV and highest churn at 24.8 %, suggesting
the paid-search audience is either price-sensitive or arrives with lower intent.

**Implication:** Marketing budget allocation should weight referral and organic acquisition
programs more heavily unless paid social's high-LTV customers can be identified and retained
through targeted product nudges.

---

### Q3 — Cohort Retention Matrix

A multi-CTE query constructs a full cohort × month_number retention grid without any joins
to pre-aggregated summary tables. `CAST(... / 30.44 AS INTEGER)` converts the Julian day
difference into an integer month offset, enabling clean pivoting across cohorts.

**Finding:** Month-0 retention (the signup month itself) is uniformly ~95 %+ across all cohorts
as expected. By month 3, Basic-plan cohorts retain ~72 % of customers; Premium retains ~83 %;
Metal ~92 %. By month 12, these figures compress to approximately 58 %, 74 %, and 88 % respectively.
Early-2022 cohorts show stronger 12-month retention than equivalent mid-2023 cohorts, consistent
with the referral/organic acquisition mix shifting toward paid channels in 2023.

---

### Q4 — RFM Customer Segmentation

NTILE(5) window functions score each active customer on Recency, Frequency, and Monetary quintiles.
Scores are combined into seven named segments using a CASE cascade ordered from most to least
desirable customer state.

| Segment | Customers | % of Base | Avg Recency (days) | Avg LTV (£) | Segment Revenue (£) |
|---|---|---|---|---|---|
| Champion | 127 | 15.7 % | 10 | 53,052 | 6,737,569 |
| Loyal | 156 | 19.3 % | 15 | 32,606 | 5,086,511 |
| At Risk | 94 | 11.6 % | 25 | 43,333 | 4,073,293 |
| Needs Attention | 119 | 14.7 % | 29 | 29,587 | 3,520,865 |
| Potential Loyalist | 186 | 23.0 % | 13 | 8,556 | 1,591,481 |
| About to Churn | 128 | 15.8 % | 29 | 7,448 | 953,305 |

**Finding:** The At Risk segment (94 customers) generates £4.1 M in lifetime volume — 19 % of
all active-customer revenue — yet shows a 25-day recency lag that places them one or two missed
billing cycles away from the About to Churn cohort. Intervening with retention offers targeted
at this group represents the highest-leverage single action available. Champions (15.7 % of users)
and Loyal customers (19.3 %) together account for ~56 % of active-base revenue despite being
only 35 % of customers — the classic long-tail skew in fintech engagement.

---

### Q5 — Product Adoption Funnel

Counts active product holdings per customer and computes both average LTV and revenue share
for each adoption depth using `SUM(...) OVER ()` window denominators for percentage calculations.

| Products Held | Customers | % | Avg LTV (£) | Revenue Share |
|---|---|---|---|---|
| 0 | 262 | 26.2 % | 12,940 | 14.4 % |
| 1 | 286 | 28.6 % | 15,163 | 18.5 % |
| 2 | 221 | 22.1 % | 26,813 | 25.2 % |
| 3 | 126 | 12.6 % | 36,435 | 19.6 % |
| 4 | 61 | 6.1 % | 53,600 | 13.9 % |
| 5+ | 44 | 4.4 % | ~48,000 | 8.4 % |

**Finding:** Average LTV roughly doubles between zero-product customers (£12,940) and
two-product customers (£26,813), then nearly doubles again at four products (£53,600).
The step-change between 1 and 2 products is the most operationally significant: crossing the
second-product threshold correlates with a 77 % increase in average spending. Critically,
26.2 % of the base holds no actively adopted product beyond their core plan — a large addressable
population for the Savings Pot or Cashback Card as low-friction entry-point cross-sells.

---

### Q6 — Revenue Concentration (Pareto Analysis)

`ROW_NUMBER()` and `SUM() OVER (ORDER BY total_spend DESC)` accumulate per-customer revenue
rankings. Customers are grouped into spend-percentile tiers to quantify the 80/20 skew.

| Tier | Customers | Revenue (£) | % of Total |
|---|---|---|---|
| Top 20 % | 200 | 12,806,240 | 54.6 % |
| Mid 21–50 % | 300 | 7,017,113 | 29.9 % |
| Bottom 50 % | 500 | 3,649,135 | 15.5 % |

**Finding:** The top 20 % of customers by volume account for 54.6 % of total transaction flow
rather than the canonical 80 %. This is a healthier distribution than the textbook Pareto case
and suggests that mid-tier customers (21st–50th percentile) are meaningfully engaged — they
contribute 29.9 % of revenue despite representing only 30 % of the base. The bottom half of
customers, by contrast, contributes only 15.5 %, indicating a large cohort of low-engagement
accounts that either never activated fully or are approaching dormancy.

---

### Q7 — Churn Analysis by Plan and Acquisition Channel

`RANK() OVER (PARTITION BY plan_type ORDER BY churn_rate_pct DESC)` surfaces which channel
within each plan tier churns fastest. Average days to churn is computed using `julianday()`
arithmetic restricted to churned customers only.

| Plan | Churned | Churn Rate | Avg Days to Churn |
|---|---|---|---|
| Basic | 142 | 23.9 % | 216 |
| Premium | 41 | 13.5 % | 247 |
| Metal | 7 | 6.7 % | 216 |

**Finding:** Metal customers churn at one-quarter the rate of Basic, consistent with the higher
switching cost implied by the product's price point and feature set. Premium customers who do
churn stay longer before leaving (247 days vs 216 days for Basic), suggesting a more deliberate
disengagement journey — likely triggered by a specific friction point (failed loan application,
fee sensitivity) rather than gradual drift. Within the Basic tier, paid-search customers show
the highest within-tier churn, reinforcing the Q2 finding that this channel attracts customers
with the least durable intent.

---

### Q8 — Spending Category Breakdown by Plan Type

`RANK() OVER (PARTITION BY plan_type ORDER BY total_spend DESC)` and a dual window function
comparing within-plan share and within-category share expose both the relative importance
of each category per tier and which tiers dominate each category.

**Finding:** Category share is strikingly consistent across plan types: Transfers (~31–32 %),
Travel (~18–19 %), Groceries (~13 %), and Bills (~11–12 %) occupy the top four positions for
Basic, Premium, and Metal alike. This uniformity suggests that transaction category mix is
driven by life-stage and banking behaviour rather than plan willingness-to-pay. The notable
difference is in absolute transaction value: Premium and Metal customers pay more per transaction
in every category due to the plan-level amount multiplier, not because they use more categories.

**Implication:** Category-based personalisation (e.g., travel insurance prompts to frequent
Travel spenders) should be equally applicable across plan tiers rather than restricted to premium.

---

### Q9 — Month-over-Month Spend Trend per Cohort

`LAG()` is partitioned by `cohort_month` to compute within-cohort MoM deltas. The spend-per-active-customer
metric normalises for cohort size changes over time and surfaces engagement intensity independent
of headcount.

**Finding:** All cohorts exhibit strong positive MoM growth in months 1–4 as recently acquired
customers establish their banking habits (direct debits, standing orders, merchant connections).
Growth plateaus between months 5–10, and cohorts older than 18 months show mild absolute spend
decline — consistent with a small portion of the cohort gradually disengaging. The 2022-Q1 cohort,
having reached month 36+ by the analysis date, still maintains per-customer spend higher than any
sub-24-month cohort, supporting the conclusion that retention compounds value.

---

### Q10 — Cross-sell Opportunity Identification

`NTILE(5)` partitions active customers by total spend into spend quintiles. Customers in
quintiles 1–2 with one or fewer active products are flagged as High or Medium Priority
cross-sell candidates.

**Finding:** Among the top two spend quintiles (roughly 320 customers), a meaningful portion
hold only one active product. These customers already trust the platform with significant
transaction volume — the barrier to cross-sell is product awareness and placement, not
trust or engagement. The Savings Pot and Cashback Card (lowest-friction products with no
credit checks or underwriting) are the logical first cross-sell for this population given
their broad adoption rates in the Premium and Metal segments.

---

### Q11 — Customer Lifetime Value by Signup Cohort

Quarter-labelled cohorts enable year-on-year LTV comparison via `LAG(..., 4) OVER (ORDER BY cohort_quarter)`,
which aligns each cohort against the same calendar quarter from the prior year.

| Cohort | Customers | Avg LTV (£) | Avg Tenure (days) | Total Revenue (£) |
|---|---|---|---|---|
| 2022-Q1 | 46 | 59,802 | 996 | 2,750,900 |
| 2022-Q4 | 40 | 42,731 | 766 | 1,709,254 |
| 2023-Q1 | 78 | 34,507 | 644 | 2,691,575 |
| 2023-Q4 | 90 | 20,271 | 423 | 1,824,383 |
| 2024-Q1 | 113 | 19,804 | 350 | 2,237,839 |
| 2024-Q4 | 138 | 4,590 | 102 | 633,370 |

**Finding:** LTV is strongly tenure-correlated at this stage of the dataset, as expected:
a 2022-Q1 customer has had ~36 months to accumulate transactions versus ~3 months for a
2024-Q4 customer. Controlling for tenure, 2023-Q1 customers are tracking similarly to the
equivalent 2022 cohort at the same age, suggesting per-customer monetisation has not materially
changed. 2024 cohorts are still building their history; their eventual LTV trajectory will be
the clearest signal of whether the 2024 acquisition push brought genuinely comparable customers.

---

### Q12 — Early Churn Warning: Declining Activity Detection

Conditional aggregation within two rolling 90-day windows computes each active customer's
transaction-frequency and spend-level change. Customers with ≥20 % activity decline are
classified into Critical / High / Moderate risk tiers.

| Risk Level | Customers |
|---|---|
| Critical | 13 |
| High | 170 |
| Moderate | 189 |
| **Total flagged** | **372** |

**Finding:** 372 active customers (approximately 46 % of the active base) show some degree
of measurable activity decline over the last 90 days versus the prior 90-day window.
13 customers show simultaneous transaction-frequency and spend declines of 60 %+ and
represent the most urgent re-engagement priority — a manual outreach or personalised
in-app intervention at this stage is far cheaper than a win-back campaign post-churn.
The High risk cohort of 170 customers warrants a product-team led A/B test of retention
mechanics (rewards activation, savings nudge, feature discovery) before they deteriorate
further.

---

## SQL Techniques Employed

| Query | Technique |
|---|---|
| Q1 MAU Trend | `LAG()`, rolling window `ROWS BETWEEN 2 PRECEDING AND CURRENT ROW` |
| Q2 Channel Performance | Multi-level CTE, `RANK() OVER` post-aggregation |
| Q3 Cohort Retention | 4-CTE chain, `julianday()` month-offset arithmetic |
| Q4 RFM Segmentation | `NTILE(5)` on three dimensions, CASE-based segment labelling |
| Q5 Product Funnel | `SUM() OVER ()` as denominator for percentage of total |
| Q6 Pareto Analysis | `ROW_NUMBER()`, cumulative `SUM() OVER (ORDER BY ...)` |
| Q7 Churn Analysis | `RANK() OVER (PARTITION BY plan_type ...)`, conditional AVG |
| Q8 Category Breakdown | Dual `SUM() OVER` with different PARTITION clauses |
| Q9 Cohort MoM Trend | `LAG()` partitioned by cohort, spend-per-customer normalisation |
| Q10 Cross-sell | `NTILE(5)` on spend, LEFT JOIN for product count enrichment |
| Q11 LTV by Cohort | `strftime` quarter derivation, `LAG(..., 4)` for YoY comparison |
| Q12 Churn Warning | Conditional aggregation inside two 90-day windows, risk tiering |

---

## Methodology

**Simulation approach.** All data is generated procedurally using Python's `random` module with
seed 42, ensuring full reproducibility. Distributions are parameterised to reflect plausible
neobank dynamics rather than arbitrary uniform draws: churn rates vary by plan and channel,
transaction frequency scales with plan tier, and churning customers exhibit programmatic activity
decay in the 90 days before their churn date.

**Analysis date.** All recency and window calculations use a fixed reference point of
`2025-03-01` (one quarter after the final simulated signup). This eliminates edge effects
from using `date('now')` and ensures the queries produce stable, reproducible outputs.

**LTV definition.** Throughout this analysis, LTV refers to cumulative transaction volume
processed through the platform — not net revenue to the company. This is the appropriate
measure for a neobank evaluating customer engagement and cross-sell potential; interchange
economics and subscription fees would be layered on separately in a production environment.

---

## Limitations

1. **Single currency.** All transactions are denominated in GBP. A production dataset would
   require FX normalisation across the five simulated markets (GB, DE, FR, ES, NL), which would
   affect absolute LTV comparisons across geographies.

2. **Simplified churn model.** Churn is modelled as a binary event with a single trigger date.
   Real churn is a spectrum: a customer may become dormant without formally closing their account,
   or may reduce from primary-bank to secondary-bank usage — a state not captured here.

3. **No seasonality.** Transaction volumes are generated with uniform monthly distributions.
   A real dataset would show predictable spikes (Christmas, school holidays, summer travel)
   that would affect cohort spend comparisons and churn seasonality.

4. **Category amount independence.** Transaction amounts are drawn independently per transaction.
   Real spending shows strong within-customer autocorrelation (a customer's Tesco spend in
   February predicts their Tesco spend in March), which affects recency-frequency models.

5. **No product revenue modelling.** Product adoption drives no incremental transaction signal
   in this simulation. In practice, a Savings Pot adoption increases deposit volume; a loan
   increases repayment transactions; these feedback loops are absent here.
