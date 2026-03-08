-- ═══════════════════════════════════════════════════════════════════════════
-- FINTECH CUSTOMER BEHAVIOUR & RETENTION ANALYSIS
-- Database : fintech_customers.db  |  Engine: SQLite 3.25+
-- Analysis date reference: 2025-03-01
-- ═══════════════════════════════════════════════════════════════════════════
--
-- Run individual queries with:
--   sqlite3 fintech_customers.db < analysis.sql
-- Or paste individual blocks into DB Browser for SQLite / DBeaver.
-- ═══════════════════════════════════════════════════════════════════════════


-- ─────────────────────────────────────────────────────────────────────────────
-- Q1  Monthly Active Users (MAU) Trend
--     How many unique customers transacted each month over the past 18 months,
--     and how is growth trending month-over-month?
-- ─────────────────────────────────────────────────────────────────────────────

WITH monthly_mau AS (
    SELECT
        strftime('%Y-%m', transaction_date)   AS month,
        COUNT(DISTINCT customer_id)           AS mau,
        COUNT(transaction_id)                 AS total_transactions,
        ROUND(SUM(amount), 2)                 AS total_volume_gbp
    FROM transactions
    WHERE transaction_date >= '2023-09-01'
    GROUP BY strftime('%Y-%m', transaction_date)
)
SELECT
    month,
    mau,
    total_transactions,
    total_volume_gbp,
    LAG(mau) OVER (ORDER BY month)                               AS prev_mau,
    ROUND(
        100.0 * (mau - LAG(mau) OVER (ORDER BY month))
        / NULLIF(LAG(mau) OVER (ORDER BY month), 0),
    1)                                                           AS mau_growth_pct,
    ROUND(
        AVG(CAST(mau AS REAL)) OVER (
            ORDER BY month ROWS BETWEEN 2 PRECEDING AND CURRENT ROW
        ),
    0)                                                           AS rolling_3m_avg_mau
FROM monthly_mau
ORDER BY month;


-- ─────────────────────────────────────────────────────────────────────────────
-- Q2  Acquisition Channel Performance
--     Which channel delivers the most valuable, loyal customers when comparing
--     LTV, churn rate, and average transaction value?
-- ─────────────────────────────────────────────────────────────────────────────

WITH customer_spend AS (
    SELECT
        c.customer_id,
        c.acquisition_channel,
        c.plan_type,
        c.is_churned,
        c.signup_date,
        COALESCE(SUM(t.amount), 0)        AS total_spend,
        COUNT(t.transaction_id)           AS tx_count,
        MAX(t.transaction_date)           AS last_tx_date,
        CAST(
            julianday(COALESCE(c.churn_date, '2025-03-01'))
            - julianday(c.signup_date)
        AS INTEGER)                       AS tenure_days
    FROM customers c
    LEFT JOIN transactions t ON c.customer_id = t.customer_id
    GROUP BY c.customer_id, c.acquisition_channel, c.plan_type,
             c.is_churned, c.signup_date, c.churn_date
)
SELECT
    acquisition_channel,
    COUNT(*)                                                     AS total_customers,
    SUM(is_churned)                                              AS churned,
    ROUND(100.0 * SUM(is_churned) / COUNT(*), 1)                AS churn_rate_pct,
    ROUND(AVG(total_spend), 2)                                   AS avg_ltv_gbp,
    ROUND(AVG(tx_count), 1)                                      AS avg_transactions,
    ROUND(
        AVG(CASE WHEN tx_count > 0 THEN total_spend / tx_count END),
    2)                                                           AS avg_tx_value_gbp,
    ROUND(AVG(tenure_days), 0)                                   AS avg_tenure_days,
    RANK() OVER (ORDER BY AVG(total_spend) DESC)                 AS ltv_rank
FROM customer_spend
GROUP BY acquisition_channel
ORDER BY avg_ltv_gbp DESC;


-- ─────────────────────────────────────────────────────────────────────────────
-- Q3  Cohort Retention Matrix
--     For each monthly signup cohort, what percentage of customers remain
--     active (i.e. made at least one transaction) at months 1, 3, 6, and 12?
-- ─────────────────────────────────────────────────────────────────────────────

WITH signup_cohorts AS (
    SELECT
        customer_id,
        strftime('%Y-%m', signup_date)    AS cohort_month
    FROM customers
    WHERE signup_date <= '2024-03-31'   -- cohorts with at least 12 months of potential history
),
monthly_activity AS (
    SELECT DISTINCT
        customer_id,
        strftime('%Y-%m', transaction_date) AS active_month
    FROM transactions
),
cohort_activity AS (
    SELECT
        sc.cohort_month,
        sc.customer_id,
        CAST(
            (julianday(ma.active_month || '-01') - julianday(sc.cohort_month || '-01'))
            / 30.44
        AS INTEGER)                       AS month_number
    FROM signup_cohorts sc
    JOIN monthly_activity ma ON sc.customer_id = ma.customer_id
),
cohort_sizes AS (
    SELECT
        cohort_month,
        COUNT(DISTINCT customer_id)       AS cohort_size
    FROM signup_cohorts
    GROUP BY cohort_month
)
SELECT
    ca.cohort_month,
    cs.cohort_size,
    ca.month_number,
    COUNT(DISTINCT ca.customer_id)                               AS retained_customers,
    ROUND(
        100.0 * COUNT(DISTINCT ca.customer_id) / cs.cohort_size,
    1)                                                           AS retention_pct
FROM cohort_activity ca
JOIN cohort_sizes cs ON ca.cohort_month = cs.cohort_month
WHERE ca.month_number BETWEEN 0 AND 12
GROUP BY ca.cohort_month, cs.cohort_size, ca.month_number
ORDER BY ca.cohort_month, ca.month_number;


-- ─────────────────────────────────────────────────────────────────────────────
-- Q4  RFM Customer Segmentation
--     Score every active customer on Recency, Frequency, and Monetary value
--     and classify them into actionable retention segments.
-- ─────────────────────────────────────────────────────────────────────────────

WITH rfm_raw AS (
    SELECT
        c.customer_id,
        c.plan_type,
        c.acquisition_channel,
        CAST(
            julianday('2025-03-01') - julianday(MAX(t.transaction_date))
        AS INTEGER)                       AS recency_days,
        COUNT(t.transaction_id)           AS frequency,
        ROUND(SUM(t.amount), 2)           AS monetary
    FROM customers c
    JOIN transactions t ON c.customer_id = t.customer_id
    WHERE c.is_churned = 0
    GROUP BY c.customer_id, c.plan_type, c.acquisition_channel
),
rfm_scores AS (
    SELECT
        *,
        -- Lower recency = more recent = higher score (quintile 5 = best)
        NTILE(5) OVER (ORDER BY recency_days DESC)  AS r_score,
        NTILE(5) OVER (ORDER BY frequency ASC)      AS f_score,
        NTILE(5) OVER (ORDER BY monetary ASC)       AS m_score
    FROM rfm_raw
),
rfm_segments AS (
    SELECT
        *,
        r_score + f_score + m_score AS rfm_total,
        CASE
            WHEN r_score >= 4 AND f_score >= 4 AND m_score >= 4 THEN 'Champion'
            WHEN r_score >= 3 AND f_score >= 3 AND m_score >= 3 THEN 'Loyal'
            WHEN r_score >= 3 AND f_score <= 2                  THEN 'Potential Loyalist'
            WHEN r_score >= 4 AND f_score <= 2                  THEN 'New Customer'
            WHEN r_score = 2  AND f_score >= 3                  THEN 'At Risk'
            WHEN r_score <= 2 AND f_score <= 2 AND m_score <= 2 THEN 'About to Churn'
            ELSE 'Needs Attention'
        END AS segment
    FROM rfm_scores
)
SELECT
    segment,
    COUNT(*)                              AS customer_count,
    ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 1) AS pct_of_active_base,
    ROUND(AVG(recency_days), 0)           AS avg_recency_days,
    ROUND(AVG(frequency), 0)             AS avg_transactions,
    ROUND(AVG(monetary), 2)              AS avg_lifetime_spend_gbp,
    ROUND(SUM(monetary), 2)              AS total_segment_revenue_gbp
FROM rfm_segments
GROUP BY segment
ORDER BY total_segment_revenue_gbp DESC;


-- ─────────────────────────────────────────────────────────────────────────────
-- Q5  Product Adoption Funnel & Revenue by Product Depth
--     Does holding more products correlate with higher spend?
--     What is the revenue contribution of single-product vs multi-product customers?
-- ─────────────────────────────────────────────────────────────────────────────

WITH active_product_counts AS (
    SELECT
        customer_id,
        COUNT(DISTINCT product_id)        AS product_count
    FROM product_adoptions
    WHERE is_active = 1
    GROUP BY customer_id
),
customer_spend AS (
    SELECT
        customer_id,
        ROUND(SUM(amount), 2)             AS total_spend
    FROM transactions
    GROUP BY customer_id
),
combined AS (
    SELECT
        c.customer_id,
        c.plan_type,
        COALESCE(apc.product_count, 0)    AS product_count,
        COALESCE(cs.total_spend, 0)       AS total_spend
    FROM customers c
    LEFT JOIN active_product_counts apc ON c.customer_id = apc.customer_id
    LEFT JOIN customer_spend cs         ON c.customer_id = cs.customer_id
)
SELECT
    product_count,
    COUNT(*)                                                     AS customers,
    ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 1)          AS pct_of_customers,
    ROUND(AVG(total_spend), 2)                                   AS avg_lifetime_spend_gbp,
    ROUND(SUM(total_spend), 2)                                   AS total_revenue_gbp,
    ROUND(100.0 * SUM(total_spend) / SUM(SUM(total_spend)) OVER (), 1) AS pct_of_total_revenue
FROM combined
GROUP BY product_count
ORDER BY product_count;


-- ─────────────────────────────────────────────────────────────────────────────
-- Q6  Revenue Concentration — Pareto Analysis
--     Do the top 20% of customers generate ~80% of revenue?
--     Break down revenue share by customer spend percentile tier.
-- ─────────────────────────────────────────────────────────────────────────────

WITH customer_revenue AS (
    SELECT
        customer_id,
        ROUND(SUM(amount), 2)             AS total_spend
    FROM transactions
    GROUP BY customer_id
),
ranked AS (
    SELECT
        customer_id,
        total_spend,
        ROW_NUMBER() OVER (ORDER BY total_spend DESC)           AS revenue_rank,
        COUNT(*)      OVER ()                                   AS total_customers,
        SUM(total_spend) OVER ()                                AS grand_total
    FROM customer_revenue
),
with_percentile AS (
    SELECT
        customer_id,
        total_spend,
        revenue_rank,
        total_customers,
        grand_total,
        ROUND(100.0 * revenue_rank / total_customers, 1)        AS customer_pct_rank,
        SUM(total_spend) OVER (ORDER BY total_spend DESC)       AS cumulative_revenue
    FROM ranked
)
SELECT
    CASE
        WHEN customer_pct_rank <= 10 THEN '01 — Top 10%'
        WHEN customer_pct_rank <= 20 THEN '02 — Top 11–20%'
        WHEN customer_pct_rank <= 40 THEN '03 — Top 21–40%'
        WHEN customer_pct_rank <= 60 THEN '04 — Middle 41–60%'
        WHEN customer_pct_rank <= 80 THEN '05 — Lower 61–80%'
        ELSE                              '06 — Bottom 20%'
    END                                                          AS customer_tier,
    COUNT(*)                                                     AS customers,
    ROUND(SUM(total_spend), 2)                                   AS tier_revenue_gbp,
    ROUND(100.0 * SUM(total_spend) / MAX(grand_total), 1)        AS pct_of_total_revenue,
    ROUND(AVG(total_spend), 2)                                   AS avg_spend_gbp,
    ROUND(MIN(total_spend), 2)                                   AS min_spend_gbp,
    ROUND(MAX(total_spend), 2)                                   AS max_spend_gbp
FROM with_percentile
GROUP BY customer_tier
ORDER BY customer_tier;


-- ─────────────────────────────────────────────────────────────────────────────
-- Q7  Churn Analysis by Plan Type and Acquisition Channel
--     Where does churn concentrate? How quickly does it happen, and do certain
--     plan × channel combinations show structurally higher attrition?
-- ─────────────────────────────────────────────────────────────────────────────

WITH churn_detail AS (
    SELECT
        plan_type,
        acquisition_channel,
        COUNT(*)                                                 AS total_customers,
        SUM(is_churned)                                          AS churned,
        ROUND(100.0 * SUM(is_churned) / COUNT(*), 1)            AS churn_rate_pct,
        ROUND(AVG(
            CASE WHEN is_churned = 1 AND churn_date IS NOT NULL
                 THEN julianday(churn_date) - julianday(signup_date)
            END
        ), 0)                                                    AS avg_days_to_churn,
        ROUND(AVG(
            CASE WHEN is_churned = 0
                 THEN julianday('2025-03-01') - julianday(signup_date)
            END
        ), 0)                                                    AS avg_active_tenure_days
    FROM customers
    GROUP BY plan_type, acquisition_channel
)
SELECT
    plan_type,
    acquisition_channel,
    total_customers,
    churned,
    churn_rate_pct,
    avg_days_to_churn,
    avg_active_tenure_days,
    RANK() OVER (PARTITION BY plan_type ORDER BY churn_rate_pct DESC) AS churn_rank_within_plan
FROM churn_detail
ORDER BY plan_type, churn_rate_pct DESC;


-- ─────────────────────────────────────────────────────────────────────────────
-- Q8  Spending Category Breakdown by Plan Type
--     Do premium and metal customers spend proportionally more in high-value
--     categories (Travel, Dining) vs basic customers?
-- ─────────────────────────────────────────────────────────────────────────────

WITH category_plan AS (
    SELECT
        c.plan_type,
        t.category,
        ROUND(SUM(t.amount), 2)           AS total_spend,
        COUNT(t.transaction_id)           AS tx_count,
        ROUND(AVG(t.amount), 2)           AS avg_tx_value_gbp
    FROM transactions t
    JOIN customers c ON t.customer_id = c.customer_id
    GROUP BY c.plan_type, t.category
)
SELECT
    plan_type,
    RANK() OVER (PARTITION BY plan_type ORDER BY total_spend DESC)  AS spend_rank,
    category,
    total_spend,
    tx_count,
    avg_tx_value_gbp,
    ROUND(
        100.0 * total_spend / SUM(total_spend) OVER (PARTITION BY plan_type),
    1)                                                               AS pct_of_plan_spend,
    ROUND(
        total_spend / SUM(total_spend) OVER (PARTITION BY category) * 100.0,
    1)                                                               AS pct_of_category_total
FROM category_plan
ORDER BY plan_type, spend_rank;


-- ─────────────────────────────────────────────────────────────────────────────
-- Q9  Month-over-Month Spend Trend per Signup Cohort
--     Which cohorts show sustained spending growth and which plateau or decline?
--     Uses LAG to compute month-on-month deltas within each cohort.
-- ─────────────────────────────────────────────────────────────────────────────

WITH cohort_monthly AS (
    SELECT
        strftime('%Y-%m', c.signup_date)       AS cohort_month,
        strftime('%Y-%m', t.transaction_date)  AS activity_month,
        ROUND(SUM(t.amount), 2)                AS monthly_spend,
        COUNT(DISTINCT t.customer_id)          AS active_customers,
        COUNT(t.transaction_id)                AS tx_count
    FROM transactions t
    JOIN customers c ON t.customer_id = c.customer_id
    WHERE strftime('%Y-%m', c.signup_date) <= '2024-03'
    GROUP BY cohort_month, activity_month
),
with_lag AS (
    SELECT
        *,
        ROUND(monthly_spend / NULLIF(active_customers, 0), 2)  AS spend_per_active_customer,
        LAG(monthly_spend) OVER (
            PARTITION BY cohort_month ORDER BY activity_month
        )                                                        AS prev_month_spend,
        LAG(active_customers) OVER (
            PARTITION BY cohort_month ORDER BY activity_month
        )                                                        AS prev_active_customers
    FROM cohort_monthly
)
SELECT
    cohort_month,
    activity_month,
    active_customers,
    monthly_spend,
    spend_per_active_customer,
    ROUND(
        100.0 * (monthly_spend - prev_month_spend)
        / NULLIF(prev_month_spend, 0),
    1)                                                           AS spend_mom_pct,
    ROUND(
        100.0 * (active_customers - prev_active_customers)
        / NULLIF(prev_active_customers, 0),
    1)                                                           AS customer_mom_pct
FROM with_lag
ORDER BY cohort_month, activity_month;


-- ─────────────────────────────────────────────────────────────────────────────
-- Q10 Cross-sell Opportunity Identification
--     High-spending active customers with low product depth are the clearest
--     cross-sell candidates. Flag them by priority tier.
-- ─────────────────────────────────────────────────────────────────────────────

WITH customer_metrics AS (
    SELECT
        c.customer_id,
        c.plan_type,
        c.acquisition_channel,
        c.signup_date,
        ROUND(SUM(t.amount), 2)                                  AS total_spend,
        COUNT(t.transaction_id)                                  AS tx_count,
        CAST(
            julianday('2025-03-01') - julianday(MAX(t.transaction_date))
        AS INTEGER)                                              AS days_since_last_tx
    FROM customers c
    JOIN transactions t ON c.customer_id = t.customer_id
    WHERE c.is_churned = 0
    GROUP BY c.customer_id, c.plan_type, c.acquisition_channel, c.signup_date
),
product_counts AS (
    SELECT
        customer_id,
        COUNT(DISTINCT product_id)        AS active_products
    FROM product_adoptions
    WHERE is_active = 1
    GROUP BY customer_id
),
enriched AS (
    SELECT
        cm.*,
        COALESCE(pc.active_products, 0)   AS active_products,
        NTILE(5) OVER (ORDER BY cm.total_spend DESC) AS spend_quintile
    FROM customer_metrics cm
    LEFT JOIN product_counts pc ON cm.customer_id = pc.customer_id
)
SELECT
    customer_id,
    plan_type,
    acquisition_channel,
    total_spend,
    tx_count,
    active_products,
    days_since_last_tx,
    spend_quintile,
    CASE
        WHEN spend_quintile = 1 AND active_products <= 1  THEN 'High Priority'
        WHEN spend_quintile <= 2 AND active_products <= 2 THEN 'Medium Priority'
        WHEN active_products = 0                          THEN 'No Product Adoption'
        ELSE 'Monitor'
    END AS cross_sell_priority
FROM enriched
WHERE spend_quintile <= 2 OR active_products = 0
ORDER BY total_spend DESC, active_products ASC
LIMIT 60;


-- ─────────────────────────────────────────────────────────────────────────────
-- Q11 Customer Lifetime Value by Signup Cohort (Quarterly)
--     How does average LTV differ across quarterly cohorts, and which cohorts
--     are tracking ahead of or behind prior-year cohorts at the same tenure?
-- ─────────────────────────────────────────────────────────────────────────────

WITH customer_ltv AS (
    SELECT
        c.customer_id,
        c.plan_type,
        c.is_churned,
        -- Derive signup quarter label: "2023-Q2"
        strftime('%Y', c.signup_date) || '-Q' ||
            CASE strftime('%m', c.signup_date)
                WHEN '01' THEN '1' WHEN '02' THEN '1' WHEN '03' THEN '1'
                WHEN '04' THEN '2' WHEN '05' THEN '2' WHEN '06' THEN '2'
                WHEN '07' THEN '3' WHEN '08' THEN '3' WHEN '09' THEN '3'
                ELSE '4'
            END                                                  AS cohort_quarter,
        ROUND(SUM(t.amount), 2)                                  AS lifetime_spend,
        COUNT(t.transaction_id)                                  AS total_tx,
        CAST(
            julianday(COALESCE(c.churn_date, '2025-03-01'))
            - julianday(c.signup_date)
        AS INTEGER)                                              AS tenure_days
    FROM customers c
    LEFT JOIN transactions t ON c.customer_id = t.customer_id
    GROUP BY c.customer_id, c.plan_type, c.is_churned,
             cohort_quarter, c.churn_date, c.signup_date
)
SELECT
    cohort_quarter,
    COUNT(*)                              AS cohort_size,
    SUM(is_churned)                       AS churned_count,
    ROUND(100.0 * SUM(is_churned) / COUNT(*), 1) AS churn_rate_pct,
    ROUND(AVG(lifetime_spend), 2)         AS avg_ltv_gbp,
    ROUND(MIN(lifetime_spend), 2)         AS min_ltv_gbp,
    ROUND(MAX(lifetime_spend), 2)         AS max_ltv_gbp,
    ROUND(AVG(total_tx), 1)               AS avg_transactions,
    ROUND(AVG(tenure_days), 0)            AS avg_tenure_days,
    ROUND(SUM(lifetime_spend), 2)         AS cohort_total_revenue_gbp,
    -- Compare avg LTV to the cohort from 4 quarters earlier
    LAG(ROUND(AVG(lifetime_spend), 2), 4) OVER (ORDER BY cohort_quarter) AS ltv_year_ago_cohort,
    ROUND(
        100.0 * (AVG(lifetime_spend) - LAG(AVG(lifetime_spend), 4) OVER (ORDER BY cohort_quarter))
        / NULLIF(LAG(AVG(lifetime_spend), 4) OVER (ORDER BY cohort_quarter), 0),
    1)                                    AS ltv_yoy_delta_pct
FROM customer_ltv
GROUP BY cohort_quarter
ORDER BY cohort_quarter;


-- ─────────────────────────────────────────────────────────────────────────────
-- Q12 Early Churn Warning — Declining Activity Detection
--     Flag active customers whose transaction frequency and spend have dropped
--     materially in the last 90 days vs the prior 90-day baseline.
--     These are candidates for re-engagement campaigns before they churn.
-- ─────────────────────────────────────────────────────────────────────────────

WITH activity_windows AS (
    SELECT
        customer_id,
        -- Last 90 days
        COUNT(CASE
            WHEN transaction_date >= date('2025-03-01', '-90 days')
            THEN 1 END)                                          AS tx_last_90d,
        ROUND(SUM(CASE
            WHEN transaction_date >= date('2025-03-01', '-90 days')
            THEN amount END), 2)                                 AS spend_last_90d,
        -- Prior 90 days (91–180 days ago)
        COUNT(CASE
            WHEN transaction_date BETWEEN date('2025-03-01', '-180 days')
                                      AND date('2025-03-01', '-91 days')
            THEN 1 END)                                          AS tx_prior_90d,
        ROUND(SUM(CASE
            WHEN transaction_date BETWEEN date('2025-03-01', '-180 days')
                                      AND date('2025-03-01', '-91 days')
            THEN amount END), 2)                                 AS spend_prior_90d
    FROM transactions
    GROUP BY customer_id
),
risk_scored AS (
    SELECT
        aw.customer_id,
        c.plan_type,
        c.acquisition_channel,
        aw.tx_last_90d,
        aw.tx_prior_90d,
        aw.spend_last_90d,
        aw.spend_prior_90d,
        CASE WHEN aw.tx_prior_90d > 0
             THEN ROUND(100.0 * (aw.tx_last_90d - aw.tx_prior_90d) / aw.tx_prior_90d, 1)
             ELSE NULL
        END                                                      AS tx_change_pct,
        CASE WHEN aw.spend_prior_90d > 0
             THEN ROUND(100.0 * (aw.spend_last_90d - aw.spend_prior_90d) / aw.spend_prior_90d, 1)
             ELSE NULL
        END                                                      AS spend_change_pct
    FROM activity_windows aw
    JOIN customers c ON aw.customer_id = c.customer_id
    WHERE c.is_churned = 0
      AND aw.tx_prior_90d > 0
)
SELECT
    customer_id,
    plan_type,
    acquisition_channel,
    tx_last_90d,
    tx_prior_90d,
    tx_change_pct,
    spend_last_90d,
    spend_prior_90d,
    spend_change_pct,
    CASE
        WHEN tx_change_pct <= -60 AND spend_change_pct <= -60 THEN 'Critical'
        WHEN tx_change_pct <= -40 OR  spend_change_pct <= -50 THEN 'High'
        WHEN tx_change_pct <= -20 OR  spend_change_pct <= -30 THEN 'Moderate'
        ELSE 'Watch'
    END                                                          AS churn_risk_level
FROM risk_scored
WHERE tx_change_pct <= -20 OR spend_change_pct <= -30
ORDER BY tx_change_pct ASC, spend_change_pct ASC
LIMIT 100;
