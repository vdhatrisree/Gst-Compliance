"""
Phase 23 - Planted-Mismatch Synthetic Dataset Test + Precision/Recall Report.
"""

from __future__ import annotations

import json
from datetime import date
from pathlib import Path

from reconciler import (
    export_results_csv,
    import_gstr2b_json,
    import_purchase_csv,
    reconcile_2b_vs_books,
)


def test_planted_mismatches_precision_and_recall():
    books_csv = "\n".join([
        "invoice_id,supplier_gstin,invoice_number,invoice_date,tax_period,total_tax,itc_claimed",
        "BK1,29ABCDE1234F1ZW,INV/001,2026-09-02,September 2026,1800,1800",        # exact/norm match
        "BK2,29ABCDE1234F1ZW,inv 0002,2026-09-05,September 2026,3600,3600",       # normalized match (case/space/zeros)
        "BK3,29ABCDE1234F1ZW,INV-003,2026-09-06,September 2026,5000,5000",        # amount_mismatch (2B has 4000)
        "BK4,29ABCDE1234F1ZW,INV-004,2026-09-08,September 2026,2000,2000",        # in_books_only
        "BK5,29ABCDE1234F1ZW,INV/001,2026-09-02,September 2026,1800,1800",        # duplicate
        "BK6,29ABCDE1234F1ZW,INV-006,2026-09-10,September 2026,1200,1200",        # wrong_period (2B in October 2026)
    ])
    gstr2b_json = json.dumps([
        {"entry_id": "2B1", "supplier_gstin": "29ABCDE1234F1ZW", "invoice_number": "INV001", "invoice_date": "2026-09-02", "return_period": "September 2026", "total_tax": 1800, "ims_action": "NO_ACTION"},
        {"entry_id": "2B2", "supplier_gstin": "29ABCDE1234F1ZW", "invoice_number": "INV-2", "invoice_date": "2026-09-05", "return_period": "September 2026", "total_tax": 3600, "ims_action": "ACCEPTED"},
        {"entry_id": "2B3", "supplier_gstin": "29ABCDE1234F1ZW", "invoice_number": "INV-003", "invoice_date": "2026-09-06", "return_period": "September 2026", "total_tax": 4000, "ims_action": "NO_ACTION", "ims_changed_after_draft": True},
        {"entry_id": "2B6", "supplier_gstin": "29ABCDE1234F1ZW", "invoice_number": "INV-006", "invoice_date": "2026-09-10", "return_period": "October 2026", "total_tax": 1200, "ims_action": "NO_ACTION"},
        {"entry_id": "2B7", "supplier_gstin": "29ABCDE1234F1ZW", "invoice_number": "INV-007", "invoice_date": "2026-09-12", "return_period": "September 2026", "total_tax": 900, "ims_action": "NO_ACTION"},  # in_2b_only
    ])

    books, _ = import_purchase_csv(books_csv)
    g2b, _ = import_gstr2b_json(gstr2b_json)

    # 3B claims 15,400 while eligible 2B in Sep 2026 = 1800 + 3600 + 4000 + 900 = 10,300 -> 5,100 at risk
    report = reconcile_2b_vs_books(
        books, g2b, target_period="September 2026",
        gstr3b_claimed_itc=15400.0, tolerance_inr=1.0, claim_date=date(2026, 10, 20),
    )

    expected_by_id = {
        "BK1": "matched",
        "BK2": "matched",
        "BK3": "amount_mismatch",
        "BK4": "in_books_only",
        "BK5": "duplicate",
        "BK6": "wrong_period",
        "2B7": "in_2b_only",
    }
    actual_by_id = {}
    for r in report["results"]:
        key = r["purchase_invoice_id"] or r["gstr2b_entry_id"]
        actual_by_id[key] = r["category"]

    tp = sum(1 for k, v in expected_by_id.items() if actual_by_id.get(k) == v)
    precision = tp / len(actual_by_id)
    recall = tp / len(expected_by_id)

    assert precision == 1.0
    assert recall == 1.0
    assert report["itc_at_risk"] == 5100.0

    csv_out = export_results_csv(report)
    assert "amount_mismatch" in csv_out
    assert "IMS action changed after 14th draft" in csv_out

    docs_dir = Path(__file__).resolve().parents[2] / "docs"
    (docs_dir / "phase23_reconciliation_metrics.json").write_text(
        json.dumps(
            {
                "planted_cases": len(expected_by_id),
                "precision": precision,
                "recall": recall,
                "itc_at_risk_inr": report["itc_at_risk"],
                "summary_counts": report["summary_counts"],
            },
            indent=2,
        ),
        encoding="utf-8",
    )

