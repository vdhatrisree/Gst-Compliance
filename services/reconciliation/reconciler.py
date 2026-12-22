"""
Phase 23 - GSTR-2B & GSTR-3B Reconciliation Engine.
- Imports GSTR-2B JSON and Purchase Register CSV (validated + SHA-256 hashed).
- Normalizes invoice numbers (case, spaces, separators, leading zeros).
- Classifies: matched, amount_mismatch, in_2b_only, in_books_only, duplicate, wrong_period.
- Respects IMS actions (NO_ACTION treated as accepted on 14th-of-month draft; warns on post-draft change).
- Checks ITC claiming time limit (Nov 30 of following FY).
- Computes ITC at risk (GSTR-3B claimed vs GSTR-2B eligible) and exports CSV.
"""

from __future__ import annotations

import csv
import hashlib
import io
import json
import re
from collections import Counter
from datetime import date, datetime
from typing import Any


def normalize_invoice_no(inv: str) -> str:
    s = re.sub(r"[^A-Z0-9]", "", inv.strip().upper())
    # Strip leading zeros at start or immediately after letters (e.g. INV0002 -> INV2)
    s = re.sub(r"(?:^|(?<=[A-Z]))0+(?=\d)", "", s)
    return s


def import_gstr2b_json(raw_json: str) -> tuple[list[dict[str, Any]], str]:
    src_hash = hashlib.sha256(raw_json.encode("utf-8")).hexdigest()
    data = json.loads(raw_json)
    if not isinstance(data, list):
        raise ValueError("GSTR-2B JSON must be a list of invoice objects")
    entries = []
    for idx, row in enumerate(data):
        entries.append(
            {
                "entry_id": row.get("entry_id") or f"G2B_{idx+1}",
                "supplier_gstin": str(row["supplier_gstin"]).strip().upper(),
                "invoice_number": str(row["invoice_number"]).strip(),
                "invoice_date": str(row["invoice_date"]).strip(),
                "return_period": str(row["return_period"]).strip(),
                "total_tax": float(row["total_tax"]),
                "itc_available": float(row.get("itc_available", row["total_tax"])),
                "ims_action": str(row.get("ims_action", "NO_ACTION")).upper(),
                "ims_changed_after_draft": bool(row.get("ims_changed_after_draft", False)),
                "source_hash": src_hash,
            }
        )
    return entries, src_hash


def import_purchase_csv(raw_csv: str) -> tuple[list[dict[str, Any]], str]:
    src_hash = hashlib.sha256(raw_csv.encode("utf-8")).hexdigest()
    reader = csv.DictReader(io.StringIO(raw_csv))
    books = []
    for idx, row in enumerate(reader):
        books.append(
            {
                "invoice_id": row.get("invoice_id") or f"BK_{idx+1}",
                "supplier_gstin": str(row["supplier_gstin"]).strip().upper(),
                "invoice_number": str(row["invoice_number"]).strip(),
                "invoice_date": str(row["invoice_date"]).strip(),
                "tax_period": str(row["tax_period"]).strip(),
                "total_tax": float(row["total_tax"]),
                "itc_claimed": float(row.get("itc_claimed", row["total_tax"])),
                "source_hash": src_hash,
            }
        )
    return books, src_hash


def itc_time_limit_cutoff(invoice_date_str: str, cutoff_month: int = 11, cutoff_day: int = 30) -> date:
    inv_dt = datetime.strptime(invoice_date_str, "%Y-%m-%d").date()
    # Indian FY: Apr..Mar. If inv_dt is Apr-Dec of year Y, FY is Y-(Y+1), cutoff is Nov 30 of Y+1.
    # If inv_dt is Jan-Mar of year Y, FY is (Y-1)-Y, cutoff is Nov 30 of Y.
    cutoff_year = inv_dt.year + 1 if inv_dt.month >= 4 else inv_dt.year
    return date(cutoff_year, cutoff_month, cutoff_day)


def reconcile_2b_vs_books(
    books: list[dict[str, Any]],
    gstr2b: list[dict[str, Any]],
    target_period: str,
    gstr3b_claimed_itc: float,
    tolerance_inr: float = 1.0,
    claim_date: date | None = None,
) -> dict[str, Any]:
    claim_dt = claim_date or date(2026, 10, 20)
    results: list[dict[str, Any]] = []

    # Detect duplicates in books on (supplier_gstin, normalized_invoice_no)
    book_key_counts = Counter(
        (b["supplier_gstin"], normalize_invoice_no(b["invoice_number"])) for b in books
    )
    seen_book_keys: set[tuple[str, str]] = set()
    used_2b_ids: set[str] = set()

    # Index 2B by (supplier_gstin, normalized_invoice_no)
    g2b_by_norm: dict[tuple[str, str], list[dict[str, Any]]] = {}
    for e in gstr2b:
        k = (e["supplier_gstin"], normalize_invoice_no(e["invoice_number"]))
        g2b_by_norm.setdefault(k, []).append(e)

    for b in books:
        k = (b["supplier_gstin"], normalize_invoice_no(b["invoice_number"]))
        if book_key_counts[k] > 1 and k in seen_book_keys:
            results.append(
                {
                    "purchase_invoice_id": b["invoice_id"],
                    "gstr2b_entry_id": None,
                    "category": "duplicate",
                    "itc_at_risk": round(b["itc_claimed"], 2),
                    "ims_warning": None,
                    "time_limit_warning": None,
                    "details": f"Duplicate book invoice {b['invoice_number']} from {b['supplier_gstin']}",
                }
            )
            continue
        seen_book_keys.add(k)

        cutoff = itc_time_limit_cutoff(b["invoice_date"])
        tl_warn = (
            f"Claim date {claim_dt} exceeds Sec 16(4) cutoff {cutoff}"
            if claim_dt > cutoff
            else None
        )

        candidates = g2b_by_norm.get(k, [])
        if not candidates:
            results.append(
                {
                    "purchase_invoice_id": b["invoice_id"],
                    "gstr2b_entry_id": None,
                    "category": "in_books_only",
                    "itc_at_risk": round(b["itc_claimed"], 2),
                    "ims_warning": None,
                    "time_limit_warning": tl_warn,
                    "details": f"Not found in GSTR-2B ({b['supplier_gstin']} / {b['invoice_number']})",
                }
            )
            continue

        # Pick first unused 2B entry
        e = next((c for c in candidates if c["entry_id"] not in used_2b_ids), candidates[0])
        used_2b_ids.add(e["entry_id"])

        ims_warn = None
        if e.get("ims_changed_after_draft", False):
            ims_warn = f"IMS action changed after 14th draft ({e['ims_action']})"
        elif e["ims_action"] in ("REJECTED", "PENDING"):
            ims_warn = f"IMS action is {e['ims_action']} (ITC blocked)"

        if e["return_period"].lower() != target_period.lower():
            results.append(
                {
                    "purchase_invoice_id": b["invoice_id"],
                    "gstr2b_entry_id": e["entry_id"],
                    "category": "wrong_period",
                    "itc_at_risk": round(b["itc_claimed"], 2),
                    "ims_warning": ims_warn,
                    "time_limit_warning": tl_warn,
                    "details": f"Books period {b['tax_period']} vs 2B period {e['return_period']}",
                }
            )
        elif abs(b["total_tax"] - e["total_tax"]) > tolerance_inr:
            risk = round(max(0.0, b["itc_claimed"] - e["itc_available"]), 2)
            results.append(
                {
                    "purchase_invoice_id": b["invoice_id"],
                    "gstr2b_entry_id": e["entry_id"],
                    "category": "amount_mismatch",
                    "itc_at_risk": risk if risk > 0 else round(abs(b["total_tax"] - e["total_tax"]), 2),
                    "ims_warning": ims_warn,
                    "time_limit_warning": tl_warn,
                    "details": f"Books tax {b['total_tax']} vs 2B tax {e['total_tax']}",
                }
            )
        else:
            risk = round(b["itc_claimed"], 2) if e["ims_action"] in ("REJECTED", "PENDING") else 0.0
            results.append(
                {
                    "purchase_invoice_id": b["invoice_id"],
                    "gstr2b_entry_id": e["entry_id"],
                    "category": "matched",
                    "itc_at_risk": risk,
                    "ims_warning": ims_warn,
                    "time_limit_warning": tl_warn,
                    "details": f"Matched ({b['invoice_number']} <-> {e['invoice_number']})",
                }
            )

    # Remaining 2B entries not in books
    for e in gstr2b:
        if e["entry_id"] not in used_2b_ids:
            results.append(
                {
                    "purchase_invoice_id": None,
                    "gstr2b_entry_id": e["entry_id"],
                    "category": "in_2b_only",
                    "itc_at_risk": 0.0,
                    "ims_warning": (
                        f"IMS action changed after draft ({e['ims_action']})"
                        if e.get("ims_changed_after_draft", False)
                        else None
                    ),
                    "time_limit_warning": None,
                    "details": f"Present in GSTR-2B only ({e['supplier_gstin']} / {e['invoice_number']})",
                }
            )

    eligible_2b = sum(
        e["itc_available"]
        for e in gstr2b
        if e["return_period"].lower() == target_period.lower()
        and e["ims_action"] in ("ACCEPTED", "NO_ACTION")
    )
    summary_itc_at_risk = round(max(0.0, gstr3b_claimed_itc - eligible_2b), 2)
    counts = dict(Counter(r["category"] for r in results))

    return {
        "tax_period": target_period,
        "total_2b_eligible_itc": round(eligible_2b, 2),
        "total_3b_claimed_itc": round(gstr3b_claimed_itc, 2),
        "itc_at_risk": summary_itc_at_risk,
        "summary_counts": counts,
        "results": results,
    }


def export_results_csv(report: dict[str, Any]) -> str:
    buf = io.StringIO()
    writer = csv.writer(buf)
    writer.writerow([
        "purchase_invoice_id",
        "gstr2b_entry_id",
        "category",
        "itc_at_risk",
        "ims_warning",
        "time_limit_warning",
        "details",
    ])
    for r in report["results"]:
        writer.writerow([
            r["purchase_invoice_id"] or "",
            r["gstr2b_entry_id"] or "",
            r["category"],
            r["itc_at_risk"],
            r["ims_warning"] or "",
            r["time_limit_warning"] or "",
            r["details"],
        ])
    return buf.getvalue()
