#!/usr/bin/env python3
"""
setup_database.py
─────────────────────────────────────────────────────────────────────────────
Generates a realistic SQLite database for fintech customer behaviour analysis.
Simulates 1,000 customers across multiple cohorts with transaction history,
product adoption, and churn signals representative of a neobank (Monzo/Revolut).

Usage:
    python setup_database.py

Output:
    fintech_customers.db   — SQLite database (~25 MB)

Tables:
    customers           customer demographics, plan, acquisition channel, churn
    transactions        individual debit/credit events with merchant and category
    products            product catalogue (savings, lending, insurance, etc.)
    product_adoptions   which customers hold which products and when they adopted
    support_events      customer-service interactions used as churn signal proxies
"""

import sqlite3
import random
import os
from datetime import date, timedelta

random.seed(42)

DB_PATH = "fintech_customers.db"
ANALYSIS_DATE = date(2025, 3, 1)   # "today" reference point for all recency calcs

# ─── Schema ───────────────────────────────────────────────────────────────────

SCHEMA = """
CREATE TABLE IF NOT EXISTS customers (
    customer_id           INTEGER PRIMARY KEY,
    first_name            TEXT    NOT NULL,
    last_name             TEXT    NOT NULL,
    email                 TEXT    NOT NULL UNIQUE,
    age                   INTEGER NOT NULL,
    country               TEXT    NOT NULL,
    city                  TEXT    NOT NULL,
    acquisition_channel   TEXT    NOT NULL,
    plan_type             TEXT    NOT NULL,
    signup_date           TEXT    NOT NULL,
    is_churned            INTEGER NOT NULL DEFAULT 0,
    churn_date            TEXT,
    monthly_income_band   TEXT    NOT NULL
);

CREATE TABLE IF NOT EXISTS transactions (
    transaction_id    INTEGER PRIMARY KEY AUTOINCREMENT,
    customer_id       INTEGER NOT NULL,
    transaction_date  TEXT    NOT NULL,
    amount            REAL    NOT NULL,
    currency          TEXT    NOT NULL DEFAULT 'GBP',
    category          TEXT    NOT NULL,
    merchant_name     TEXT    NOT NULL,
    transaction_type  TEXT    NOT NULL,
    FOREIGN KEY (customer_id) REFERENCES customers(customer_id)
);

CREATE TABLE IF NOT EXISTS products (
    product_id        INTEGER PRIMARY KEY,
    product_name      TEXT    NOT NULL,
    product_category  TEXT    NOT NULL,
    monthly_fee       REAL    NOT NULL DEFAULT 0.0,
    description       TEXT
);

CREATE TABLE IF NOT EXISTS product_adoptions (
    adoption_id       INTEGER PRIMARY KEY AUTOINCREMENT,
    customer_id       INTEGER NOT NULL,
    product_id        INTEGER NOT NULL,
    adoption_date     TEXT    NOT NULL,
    is_active         INTEGER NOT NULL DEFAULT 1,
    cancellation_date TEXT,
    FOREIGN KEY (customer_id) REFERENCES customers(customer_id),
    FOREIGN KEY (product_id)  REFERENCES products(product_id)
);

CREATE TABLE IF NOT EXISTS support_events (
    event_id          INTEGER PRIMARY KEY AUTOINCREMENT,
    customer_id       INTEGER NOT NULL,
    event_date        TEXT    NOT NULL,
    event_type        TEXT    NOT NULL,
    is_resolved       INTEGER NOT NULL DEFAULT 1,
    resolution_days   INTEGER,
    FOREIGN KEY (customer_id) REFERENCES customers(customer_id)
);

CREATE INDEX IF NOT EXISTS idx_tx_customer   ON transactions(customer_id);
CREATE INDEX IF NOT EXISTS idx_tx_date       ON transactions(transaction_date);
CREATE INDEX IF NOT EXISTS idx_adopt_cust    ON product_adoptions(customer_id);
CREATE INDEX IF NOT EXISTS idx_support_cust  ON support_events(customer_id);
"""

# ─── Reference data ───────────────────────────────────────────────────────────

FIRST_NAMES = [
    "Oliver", "Amelia", "George", "Isla", "Harry", "Sophia", "Jack", "Grace",
    "Leo", "Lily", "Noah", "Ava", "Charlie", "Mia", "Alfie", "Ella",
    "Freddie", "Poppy", "Oscar", "Daisy", "Luca", "Emma", "Theo", "Chloe",
    "Max", "Charlotte", "Sebastian", "Hannah", "William", "Zoe",
    "Ethan", "Scarlett", "Lucas", "Imogen", "Jamie", "Freya", "Ravi", "Priya",
    "Arjun", "Aisha", "Mohammed", "Fatima", "Chen", "Mei", "Lars", "Ingrid",
]

LAST_NAMES = [
    "Smith", "Jones", "Williams", "Taylor", "Davies", "Evans", "Wilson",
    "Thomas", "Roberts", "Johnson", "Lewis", "Walker", "Robinson", "Wood",
    "Thompson", "White", "Watson", "Jackson", "Wright", "Green", "Harris",
    "Cooper", "King", "Lee", "Martin", "Clarke", "Scott", "Turner", "Hill",
    "Moore", "Patel", "Singh", "Ahmed", "Khan", "Sharma", "Nguyen", "Chen",
    "Müller", "Schmidt", "Fischer", "Weber", "Schneider", "Meyer",
]

CITIES = {
    "GB": ["London", "Manchester", "Birmingham", "Leeds", "Glasgow", "Edinburgh",
           "Bristol", "Liverpool", "Sheffield", "Cambridge"],
    "DE": ["Berlin", "Munich", "Hamburg", "Frankfurt", "Cologne", "Stuttgart", "Düsseldorf"],
    "FR": ["Paris", "Lyon", "Marseille", "Toulouse", "Nice", "Bordeaux", "Nantes"],
    "ES": ["Madrid", "Barcelona", "Valencia", "Seville", "Bilbao", "Málaga"],
    "NL": ["Amsterdam", "Rotterdam", "The Hague", "Utrecht", "Eindhoven"],
}

PLAN_WEIGHTS      = [("basic", 0.60), ("premium", 0.30), ("metal", 0.10)]
CHANNEL_WEIGHTS   = [("organic", 0.35), ("referral", 0.25), ("paid_social", 0.25), ("paid_search", 0.15)]
COUNTRY_WEIGHTS   = [("GB", 0.60), ("DE", 0.15), ("FR", 0.10), ("ES", 0.08), ("NL", 0.07)]
INCOME_WEIGHTS    = [("<£25k", 0.18), ("£25k–40k", 0.30), ("£40k–60k", 0.28), ("£60k–80k", 0.14), (">£80k", 0.10)]

# Base churn rates; modified by acquisition channel below
CHURN_RATES = {"basic": 0.255, "premium": 0.118, "metal": 0.042}
CHANNEL_CHURN_MOD = {"organic": 0.90, "referral": 0.75, "paid_social": 1.10, "paid_search": 1.25}

# Transactions per month (mean, std) by plan type
TX_PER_MONTH = {"basic": (13, 5), "premium": (23, 7), "metal": (36, 9)}

# Amount multiplier by plan (metal/premium customers spend more per transaction)
PLAN_AMOUNT_MUL = {"basic": (1.0, 0.0), "premium": (1.25, 0.15), "metal": (1.60, 0.20)}

# ─── Transaction categories ───────────────────────────────────────────────────

CATEGORIES = {
    "Groceries": {
        "merchants": ["Tesco", "Sainsbury's", "Lidl", "ALDI", "Waitrose", "M&S Food", "Co-op", "Asda"],
        "amount": (43, 18), "weight": 0.22,
    },
    "Transport": {
        "merchants": ["TfL", "Uber", "Trainline", "National Rail", "GoAhead", "Arriva", "Bolt"],
        "amount": (25, 14), "weight": 0.15,
    },
    "Dining": {
        "merchants": ["Deliveroo", "Just Eat", "Wagamama", "McDonald's", "Pret a Manger",
                      "Costa Coffee", "Nando's", "Greggs", "Pizza Express", "Itsu"],
        "amount": (29, 17), "weight": 0.14,
    },
    "Entertainment": {
        "merchants": ["Netflix", "Spotify", "Disney+", "Sky TV", "Amazon Prime", "Apple TV+", "Xbox Game Pass"],
        "amount": (12, 5), "weight": 0.10,
    },
    "Shopping": {
        "merchants": ["Amazon", "ASOS", "H&M", "Zara", "Argos", "John Lewis", "Next", "eBay", "Uniqlo"],
        "amount": (60, 48), "weight": 0.13,
    },
    "Bills": {
        "merchants": ["British Gas", "Thames Water", "EDF Energy", "Virgin Media",
                      "Vodafone", "BT Broadband", "O2", "Three"],
        "amount": (87, 40), "weight": 0.10,
    },
    "Health": {
        "merchants": ["Boots", "LloydsPharmacy", "BUPA", "Nuffield Health", "Superdrug", "Gym Group"],
        "amount": (25, 20), "weight": 0.05,
    },
    "Travel": {
        "merchants": ["Booking.com", "Airbnb", "EasyJet", "Ryanair", "TUI",
                      "Expedia", "British Airways", "Eurostar"],
        "amount": (225, 145), "weight": 0.06,
    },
    "Transfers": {
        "merchants": ["Bank Transfer", "Standing Order", "Direct Debit", "BACS Payment"],
        "amount": (460, 360), "weight": 0.05,
    },
}

CATEGORY_NAMES   = list(CATEGORIES.keys())
CATEGORY_WEIGHTS = [CATEGORIES[c]["weight"] for c in CATEGORY_NAMES]

# ─── Products ─────────────────────────────────────────────────────────────────

PRODUCTS = [
    (1,  "Savings Pot",       "savings",    0.00,  "Instant-access savings with competitive AER"),
    (2,  "Personal Loan",     "lending",    0.00,  "Flexible loans from £1,000 to £25,000"),
    (3,  "Travel Insurance",  "insurance",  4.99,  "Worldwide cover with medical and cancellation"),
    (4,  "Stock Trading",     "investment", 2.99,  "Commission-free equities and ETFs"),
    (5,  "Crypto Exchange",   "investment", 0.00,  "50+ cryptocurrencies with real-time pricing"),
    (6,  "Business Account",  "business",   9.99,  "Dedicated SME current account with invoicing"),
    (7,  "Junior Account",    "family",     0.00,  "Under-18 account with parental spending controls"),
    (8,  "Cashback Card",     "rewards",    0.00,  "Up to 5% cashback at partner retailers"),
    (9,  "Premium Plan",      "plan",       9.99,  "Unlimited overseas ATM, priority support, metal card"),
    (10, "Metal Plan",        "plan",      14.99,  "Everything in Premium plus lounge access and concierge"),
]

# Adoption probability by (product_id, plan_type)
PRODUCT_ADOPTION = {
    1:  {"basic": 0.36, "premium": 0.62, "metal": 0.78},  # Savings Pot
    2:  {"basic": 0.08, "premium": 0.18, "metal": 0.24},  # Personal Loan
    3:  {"basic": 0.12, "premium": 0.32, "metal": 0.58},  # Travel Insurance
    4:  {"basic": 0.07, "premium": 0.22, "metal": 0.42},  # Stock Trading
    5:  {"basic": 0.05, "premium": 0.13, "metal": 0.26},  # Crypto Exchange
    6:  {"basic": 0.02, "premium": 0.06, "metal": 0.13},  # Business Account
    7:  {"basic": 0.05, "premium": 0.08, "metal": 0.10},  # Junior Account
    8:  {"basic": 0.22, "premium": 0.42, "metal": 0.68},  # Cashback Card
    9:  {"basic": 0.00, "premium": 1.00, "metal": 0.00},  # Premium Plan — all premium
    10: {"basic": 0.00, "premium": 0.00, "metal": 1.00},  # Metal Plan   — all metal
}

SUPPORT_EVENT_TYPES = ["billing_inquiry", "technical_issue", "complaint", "account_query", "cancel_request"]
SUPPORT_WEIGHTS     = [0.30, 0.25, 0.20, 0.18, 0.07]

# ─── Helpers ──────────────────────────────────────────────────────────────────

def weighted_choice(choices):
    """Select a value from [(value, weight), ...] list."""
    values, weights = zip(*choices)
    r, cumulative = random.random() * sum(weights), 0
    for v, w in zip(values, weights):
        cumulative += w
        if r <= cumulative:
            return v
    return values[-1]


def random_date(start: date, end: date) -> date:
    delta = (end - start).days
    if delta <= 0:
        return start
    return start + timedelta(days=random.randint(0, delta))


def clamp_gauss(mu, sigma, lo, hi):
    return max(lo, min(hi, int(random.gauss(mu, sigma))))


# ─── Data generators ──────────────────────────────────────────────────────────

def generate_customers(n: int = 1000) -> list[dict]:
    customers, used_emails = [], set()

    for i in range(1, n + 1):
        first = random.choice(FIRST_NAMES)
        last  = random.choice(LAST_NAMES)

        base  = f"{first.lower()}.{last.lower()}"
        email = f"{base}@example.com"
        if email in used_emails:
            email = f"{base}{i}@example.com"
        used_emails.add(email)

        age     = clamp_gauss(32, 9, 18, 65)
        country = weighted_choice(COUNTRY_WEIGHTS)
        city    = random.choice(CITIES[country])
        channel = weighted_choice(CHANNEL_WEIGHTS)
        plan    = weighted_choice(PLAN_WEIGHTS)
        income  = weighted_choice(INCOME_WEIGHTS)

        # Growth trajectory: more signups in later years
        year   = random.choices([2022, 2023, 2024], weights=[18, 35, 47])[0]
        signup = random_date(date(year, 1, 1), date(year, 12, 31))

        # Churn probability — plan × channel modifiers
        churn_prob = CHURN_RATES[plan] * CHANNEL_CHURN_MOD[channel]
        is_churned = 1 if random.random() < churn_prob else 0
        churn_date = None

        if is_churned:
            tenure_days = (ANALYSIS_DATE - signup).days
            if tenure_days > 45:
                days_to_churn = random.randint(45, max(45, int(tenure_days * 0.88)))
                churn_date = (signup + timedelta(days=days_to_churn)).isoformat()
            else:
                is_churned = 0  # too new to have churned yet

        customers.append({
            "customer_id":         i,
            "first_name":          first,
            "last_name":           last,
            "email":               email,
            "age":                 age,
            "country":             country,
            "city":                city,
            "acquisition_channel": channel,
            "plan_type":           plan,
            "signup_date":         signup.isoformat(),
            "is_churned":          is_churned,
            "churn_date":          churn_date,
            "monthly_income_band": income,
        })

    return customers


def generate_transactions(customers: list[dict]) -> list[tuple]:
    transactions = []

    for cust in customers:
        plan       = cust["plan_type"]
        signup     = date.fromisoformat(cust["signup_date"])
        is_churned = cust["is_churned"]
        churn_dt   = date.fromisoformat(cust["churn_date"]) if cust["churn_date"] else None
        active_end = churn_dt if (is_churned and churn_dt) else ANALYSIS_DATE

        months_active = max(1, int((active_end - signup).days / 30.44))
        mean_tx, std_tx = TX_PER_MONTH[plan]
        mul_mean, mul_std = PLAN_AMOUNT_MUL[plan]

        for month_idx in range(months_active):
            month_start = signup + timedelta(days=int(month_idx * 30.44))
            month_end   = min(month_start + timedelta(days=29), active_end - timedelta(days=1))

            if month_start >= active_end:
                break

            n_tx = max(0, int(random.gauss(mean_tx, std_tx)))

            # Activity decay in final months for churned customers
            if is_churned and churn_dt:
                months_remaining = (churn_dt - month_start).days / 30.44
                if months_remaining < 3:
                    decay = max(0.05, months_remaining / 3.0)
                    n_tx  = max(0, int(n_tx * decay))

            for _ in range(n_tx):
                tx_date = random_date(month_start, month_end)

                category = random.choices(CATEGORY_NAMES, weights=CATEGORY_WEIGHTS)[0]
                cat      = CATEGORIES[category]
                merchant = random.choice(cat["merchants"])

                base_amt = max(0.50, random.gauss(*cat["amount"]))
                mul      = max(0.5, random.gauss(mul_mean, mul_std))
                amount   = round(base_amt * mul, 2)

                tx_type = "credit" if (category == "Transfers" and random.random() < 0.18) else "debit"

                transactions.append((
                    cust["customer_id"],
                    tx_date.isoformat(),
                    amount,
                    "GBP",
                    category,
                    merchant,
                    tx_type,
                ))

    return transactions


def generate_product_adoptions(customers: list[dict]) -> list[tuple]:
    adoptions = []

    for cust in customers:
        plan       = cust["plan_type"]
        signup     = date.fromisoformat(cust["signup_date"])
        is_churned = cust["is_churned"]
        churn_dt   = date.fromisoformat(cust["churn_date"]) if cust["churn_date"] else None
        active_end = churn_dt if (is_churned and churn_dt) else ANALYSIS_DATE

        for product_id, rates in PRODUCT_ADOPTION.items():
            adopt_prob = rates[plan]
            if random.random() >= adopt_prob:
                continue

            tenure_days = (active_end - signup).days
            if tenure_days < 10:
                continue

            days_to_adopt = random.randint(7, max(7, int(tenure_days * 0.92)))
            adoption_date = signup + timedelta(days=days_to_adopt)

            if adoption_date >= active_end:
                continue

            is_active         = 1
            cancellation_date = None

            # Plan-type products (9=premium, 10=metal) are never cancelled independently
            if product_id not in (9, 10):
                cancel_prob = {"basic": 0.32, "premium": 0.22, "metal": 0.12}[plan]
                if random.random() < cancel_prob:
                    days_remaining = (active_end - adoption_date).days
                    if days_remaining > 35:
                        cancel_offset     = random.randint(30, days_remaining)
                        cancellation_date = (adoption_date + timedelta(days=cancel_offset)).isoformat()
                        is_active         = 0

            adoptions.append((
                cust["customer_id"],
                product_id,
                adoption_date.isoformat(),
                is_active,
                cancellation_date,
            ))

    return adoptions


def generate_support_events(customers: list[dict]) -> list[tuple]:
    events = []

    for cust in customers:
        signup     = date.fromisoformat(cust["signup_date"])
        is_churned = cust["is_churned"]
        churn_dt   = date.fromisoformat(cust["churn_date"]) if cust["churn_date"] else None
        active_end = churn_dt if (is_churned and churn_dt) else ANALYSIS_DATE

        # ~22% of active customers raise at least one ticket; churned customers skew higher
        base_event_prob = 0.22
        if is_churned:
            base_event_prob = 0.55

        if random.random() >= base_event_prob:
            continue

        n_events = random.choices([1, 2, 3, 4, 5], weights=[0.50, 0.28, 0.13, 0.06, 0.03])[0]

        for _ in range(n_events):
            tenure_days = (active_end - signup).days
            if tenure_days < 1:
                continue

            event_date      = random_date(signup, active_end)
            event_type      = random.choices(SUPPORT_EVENT_TYPES, weights=SUPPORT_WEIGHTS)[0]
            is_resolved     = 1 if random.random() < 0.88 else 0
            resolution_days = random.randint(1, 12) if is_resolved else None

            events.append((
                cust["customer_id"],
                event_date.isoformat(),
                event_type,
                is_resolved,
                resolution_days,
            ))

    return events


# ─── Main ─────────────────────────────────────────────────────────────────────

def main():
    if os.path.exists(DB_PATH):
        os.remove(DB_PATH)
        print(f"Removed existing database: {DB_PATH}")

    conn = sqlite3.connect(DB_PATH)
    conn.executescript(SCHEMA)
    print("Schema created.")

    # ── Customers ──
    print("Generating customers...")
    customers = generate_customers(1000)
    conn.executemany(
        """
        INSERT INTO customers
            (customer_id, first_name, last_name, email, age, country, city,
             acquisition_channel, plan_type, signup_date, is_churned, churn_date,
             monthly_income_band)
        VALUES
            (:customer_id, :first_name, :last_name, :email, :age, :country, :city,
             :acquisition_channel, :plan_type, :signup_date, :is_churned, :churn_date,
             :monthly_income_band)
        """,
        customers,
    )
    print(f"  Inserted {len(customers):,} customers")

    # ── Products ──
    conn.executemany(
        "INSERT INTO products (product_id, product_name, product_category, monthly_fee, description) "
        "VALUES (?, ?, ?, ?, ?)",
        PRODUCTS,
    )

    # ── Transactions ──
    print("Generating transactions (this may take a few seconds)...")
    transactions = generate_transactions(customers)
    conn.executemany(
        "INSERT INTO transactions "
        "(customer_id, transaction_date, amount, currency, category, merchant_name, transaction_type) "
        "VALUES (?, ?, ?, ?, ?, ?, ?)",
        transactions,
    )
    print(f"  Inserted {len(transactions):,} transactions")

    # ── Product adoptions ──
    print("Generating product adoptions...")
    adoptions = generate_product_adoptions(customers)
    conn.executemany(
        "INSERT INTO product_adoptions "
        "(customer_id, product_id, adoption_date, is_active, cancellation_date) "
        "VALUES (?, ?, ?, ?, ?)",
        adoptions,
    )
    print(f"  Inserted {len(adoptions):,} product adoptions")

    # ── Support events ──
    print("Generating support events...")
    events = generate_support_events(customers)
    conn.executemany(
        "INSERT INTO support_events "
        "(customer_id, event_date, event_type, is_resolved, resolution_days) "
        "VALUES (?, ?, ?, ?, ?)",
        events,
    )
    print(f"  Inserted {len(events):,} support events")

    conn.commit()

    # ── Summary ──
    print("\n── Database Summary ──────────────────────────────────────────────")
    for tbl in ["customers", "transactions", "product_adoptions", "support_events"]:
        n = conn.execute(f"SELECT COUNT(*) FROM {tbl}").fetchone()[0]
        print(f"  {tbl:<25} {n:>8,} rows")

    churned = conn.execute("SELECT COUNT(*) FROM customers WHERE is_churned = 1").fetchone()[0]
    print(f"\n  Churned customers:        {churned:>5,}  ({churned / 10:.1f}%)")

    print("\n  Plan distribution:")
    for plan, cnt in conn.execute(
        "SELECT plan_type, COUNT(*) FROM customers GROUP BY plan_type ORDER BY COUNT(*) DESC"
    ).fetchall():
        print(f"    {plan:<10}  {cnt:>5,}  ({cnt/10:.0f}%)")

    print("\n  Acquisition channels:")
    for ch, cnt in conn.execute(
        "SELECT acquisition_channel, COUNT(*) FROM customers "
        "GROUP BY acquisition_channel ORDER BY COUNT(*) DESC"
    ).fetchall():
        print(f"    {ch:<14}  {cnt:>5,}  ({cnt/10:.0f}%)")

    print("\n  Countries:")
    for co, cnt in conn.execute(
        "SELECT country, COUNT(*) FROM customers GROUP BY country ORDER BY COUNT(*) DESC"
    ).fetchall():
        print(f"    {co:<6}  {cnt:>5,}")

    conn.close()
    print(f"\nDatabase ready: {DB_PATH}")


if __name__ == "__main__":
    main()
