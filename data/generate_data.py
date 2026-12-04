#!/usr/bin/env python3
"""Deterministic synthetic data for the DCM + dbt demo (owner: neither tool).

Writes CSV batches that sql/load/load_batch.sql copies into the DCM-defined RAW tables:

  data/batch_1/customers.csv      500 guests                       (initial contract)
  data/batch_1/ticket_sales.csv   winter sales, 2025-12-01..2026-02-28
  data/batch_2/customers.csv      540 guests + LOYALTY_TIER        (after the Step 3 DCM change)
  data/batch_2/ticket_sales.csv   March 2026 sales
  data/bad/customers.csv          batch_2 + a duplicate CUSTOMER_ID + a 'DIAMOND' tier (F4)
  data/CHECKSUMS.sha256           sha256 of every CSV; regeneration must match byte for byte

Everything is fictional: names come from short fixed lists, emails use example.* domains
(RFC 2606), and phone numbers use 555-0100..555-0199 (reserved for fiction). Ticket types and
prices come from the seed dbt/seeds/ticket_types.csv. Standard library only.

Usage: python3 data/generate_data.py [--out data] [--seed 20251201] [--write-checksums]

Regenerating never rewrites CHECKSUMS.sha256 unless --write-checksums is passed, so
`cd data && shasum -a 256 -c CHECKSUMS.sha256` proves the regenerated files are identical.
"""

from __future__ import annotations

import argparse
import csv
import datetime as dt
import hashlib
import random
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SEED_CSV = ROOT / "dbt" / "seeds" / "ticket_types.csv"

PERSONA_DISTRIBUTION = {
    "local_pass_holder": 0.15,
    "weekend_warrior": 0.25,
    "vacation_family": 0.30,
    "day_tripper": 0.20,
    "expert_skier": 0.05,
    "group_corporate": 0.03,
    "beginner": 0.02,
}

# Ticket preferences per persona (winter ticket types only; summer types are never sold here).
PERSONA_TICKETS = {
    "local_pass_holder": {"TKT008": 5, "TKT009": 3, "TKT014": 3, "TKT017": 2, "TKT001": 1},
    "weekend_warrior": {"TKT001": 6, "TKT004": 2, "TKT017": 2, "TKT005": 1},
    "vacation_family": {"TKT005": 4, "TKT006": 3, "TKT002": 3, "TKT015": 2, "TKT007": 1},
    "day_tripper": {"TKT001": 5, "TKT004": 3, "TKT003": 1, "TKT002": 1},
    "expert_skier": {"TKT008": 4, "TKT007": 2, "TKT001": 2},
    "group_corporate": {"TKT015": 4, "TKT005": 2, "TKT001": 2},
    "beginner": {"TKT016": 6, "TKT004": 2},
}
PERSONA_PURCHASE_WEIGHT = {
    "local_pass_holder": 3, "weekend_warrior": 4, "vacation_family": 2, "day_tripper": 2,
    "expert_skier": 3, "group_corporate": 2, "beginner": 1,
}
PERSONA_QUANTITY = {
    "vacation_family": (2, 5), "group_corporate": (4, 10), "local_pass_holder": (1, 2),
}
LOYALTY_BY_PERSONA = {  # LOYALTY_TIER arrives in batch_2 (the Step 3 contract change)
    "local_pass_holder": {"PLATINUM": 3, "GOLD": 4, "SILVER": 2},
    "expert_skier": {"PLATINUM": 4, "GOLD": 3, "SILVER": 1},
    "weekend_warrior": {"GOLD": 3, "SILVER": 4, "BRONZE": 2},
    "vacation_family": {"SILVER": 3, "BRONZE": 4, "GOLD": 1},
    "day_tripper": {"BRONZE": 5, "SILVER": 2},
    "group_corporate": {"GOLD": 2, "SILVER": 3, "BRONZE": 2},
    "beginner": {"BRONZE": 6},
}

FIRST_NAMES = ["Avery", "Blake", "Casey", "Devon", "Emerson", "Finley", "Harper", "Jordan", "Kai",
               "Logan", "Morgan", "Noel", "Parker", "Quinn", "Reese", "Rowan", "Sage", "Skyler",
               "Taylor", "Wren"]
LAST_NAMES = ["Alder", "Birch", "Cedar", "Dune", "Elm", "Fjord", "Glacier", "Hollow", "Ridge",
              "Juniper", "Knoll", "Larch", "Meadow", "North", "Oak", "Pine", "Quarry", "Rivers",
              "Summit", "Timber"]
EMAIL_DOMAINS = ["example.com", "example.org", "example.net", "mail.example"]
STATES = {"CO": 30, "CA": 14, "TX": 12, "UT": 8, "NY": 7, "WA": 6, "IL": 6, "AZ": 6, "FL": 6, "MN": 5}
AREA_CODES = {"CO": "303", "CA": "415", "TX": "512", "UT": "801", "NY": "212", "WA": "206",
              "IL": "312", "AZ": "602", "FL": "305", "MN": "612"}
CHANNELS = {"online": 6, "ticket_window": 3, "partner": 1}

CUSTOMER_COLUMNS = ["CUSTOMER_ID", "FIRST_NAME", "LAST_NAME", "EMAIL", "PHONE", "CUSTOMER_SEGMENT",
                    "HOME_STATE", "SIGNUP_DATE"]
SALES_COLUMNS = ["SALE_ID", "CUSTOMER_ID", "TICKET_TYPE_ID", "PURCHASE_DATE", "VISIT_DATE", "QUANTITY",
                 "UNIT_PRICE", "PURCHASE_AMOUNT", "SALES_CHANNEL"]


def pick(rng: random.Random, weights: dict) -> str:
    keys = list(weights)
    return rng.choices(keys, weights=[weights[k] for k in keys], k=1)[0]


def load_prices() -> dict[str, int]:
    with SEED_CSV.open(newline="") as handle:
        return {row["ticket_type_id"]: int(row["price"]) for row in csv.DictReader(handle)}


def make_customers(rng: random.Random, start: int, count: int) -> list[dict]:
    customers = []
    signup_start = dt.date(2023, 1, 1)
    for n in range(start, start + count):
        first, last = rng.choice(FIRST_NAMES), rng.choice(LAST_NAMES)
        state = pick(rng, STATES)
        persona = pick(rng, PERSONA_DISTRIBUTION)
        customers.append({
            "CUSTOMER_ID": f"C{n:05d}",
            "FIRST_NAME": first,
            "LAST_NAME": last,
            "EMAIL": f"{first.lower()}.{last.lower()}{n}@{rng.choice(EMAIL_DOMAINS)}",
            "PHONE": f"{AREA_CODES[state]}-555-01{rng.randint(0, 99):02d}",
            "CUSTOMER_SEGMENT": persona,
            "HOME_STATE": state,
            "SIGNUP_DATE": (signup_start + dt.timedelta(days=rng.randint(0, 1063))).isoformat(),
        })
    return customers


def make_sales(rng: random.Random, customers: list[dict], prices: dict[str, int], first_id: int,
               start: dt.date, end: dt.date, count: int) -> list[dict]:
    weights = [PERSONA_PURCHASE_WEIGHT[c["CUSTOMER_SEGMENT"]] for c in customers]
    days = (end - start).days
    sales = []
    for i in range(count):
        customer = rng.choices(customers, weights=weights, k=1)[0]
        persona = customer["CUSTOMER_SEGMENT"]
        ticket = pick(rng, PERSONA_TICKETS[persona])
        low, high = PERSONA_QUANTITY.get(persona, (1, 3))
        quantity = rng.randint(low, high)
        purchased = start + dt.timedelta(days=rng.randint(0, days))
        visit = min(purchased + dt.timedelta(days=rng.randint(0, 21)), end + dt.timedelta(days=30))
        price = prices[ticket]
        sales.append({
            "SALE_ID": f"S{first_id + i:07d}",
            "CUSTOMER_ID": customer["CUSTOMER_ID"],
            "TICKET_TYPE_ID": ticket,
            "PURCHASE_DATE": purchased.isoformat(),
            "VISIT_DATE": visit.isoformat(),
            "QUANTITY": quantity,
            "UNIT_PRICE": f"{price:.2f}",
            "PURCHASE_AMOUNT": f"{price * quantity:.2f}",
            "SALES_CHANNEL": pick(rng, CHANNELS),
        })
    sales.sort(key=lambda s: (s["PURCHASE_DATE"], s["SALE_ID"]))
    return sales


def write_csv(path: Path, columns: list[str], rows: list[dict]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=columns, lineterminator="\n")
        writer.writeheader()
        writer.writerows(rows)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--out", type=Path, default=ROOT / "data")
    parser.add_argument("--seed", type=int, default=20251201)
    parser.add_argument("--write-checksums", action="store_true",
                        help="(re)write CHECKSUMS.sha256; only when the data is meant to change")
    args = parser.parse_args()

    rng = random.Random(args.seed)
    prices = load_prices()

    # Batch 1: the initial contract (no LOYALTY_TIER yet).
    customers = make_customers(rng, 1, 500)
    winter = make_sales(rng, customers, prices, 1, dt.date(2025, 12, 1), dt.date(2026, 2, 28), 6000)
    write_csv(args.out / "batch_1" / "customers.csv", CUSTOMER_COLUMNS, customers)
    write_csv(args.out / "batch_1" / "ticket_sales.csv", SALES_COLUMNS, winter)

    # Batch 2: 40 new guests, and every guest now carries LOYALTY_TIER (added at the END).
    customers_v2 = [dict(c) for c in customers] + make_customers(rng, 501, 40)
    for customer in customers_v2:
        customer["LOYALTY_TIER"] = pick(rng, LOYALTY_BY_PERSONA[customer["CUSTOMER_SEGMENT"]])
    march = make_sales(rng, customers_v2, prices, 6001, dt.date(2026, 3, 1), dt.date(2026, 3, 31), 2000)
    write_csv(args.out / "batch_2" / "customers.csv", CUSTOMER_COLUMNS + ["LOYALTY_TIER"], customers_v2)
    write_csv(args.out / "batch_2" / "ticket_sales.csv", SALES_COLUMNS, march)

    # Bad batch (F4): one duplicated business key and one tier outside the accepted values.
    bad = [dict(c) for c in customers_v2]
    duplicate = dict(bad[6])
    duplicate["EMAIL"] = duplicate["EMAIL"].replace("@", ".dup@")
    bad.append(duplicate)
    bad[41]["LOYALTY_TIER"] = "DIAMOND"
    write_csv(args.out / "bad" / "customers.csv", CUSTOMER_COLUMNS + ["LOYALTY_TIER"], bad)

    files = sorted(p.relative_to(args.out).as_posix() for p in args.out.glob("*/*.csv"))
    if args.write_checksums:
        with (args.out / "CHECKSUMS.sha256").open("w", newline="") as handle:
            for rel in files:
                digest = hashlib.sha256((args.out / rel).read_bytes()).hexdigest()
                handle.write(f"{digest}  {rel}\n")
    for rel in files:
        rows = sum(1 for _ in (args.out / rel).open()) - 1
        print(f"wrote {rel:<26} {rows:>6} rows")


if __name__ == "__main__":
    main()
