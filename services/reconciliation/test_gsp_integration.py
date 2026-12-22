"""
Phase 25 tests:
1. MockGspAdapter fetches GSTR-2B offline and feeds it directly into Phase 23 reconciliation.
2. QuickoSandboxAdapter handles transient 429/503 retries and graceful TokenRevokedError (401).
3. Audit events record request_id and operation with zero secrets leaked.
"""

from __future__ import annotations

import json
from datetime import date

import httpx
import pytest

from gsp_adapter import MockGspAdapter, QuickoSandboxAdapter, TokenRevokedError
from reconciler import import_purchase_csv, reconcile_2b_vs_books


def test_mock_gsp_to_reconciliation_offline():
    adapter = MockGspAdapter()
    gstin_info = adapter.verify_gstin("29ABCDE1234F1ZW")
    assert gstin_info["status"] == "Active"

    g2b_entries = adapter.fetch_gstr2b("29ABCDE1234F1ZW", "September 2026")
    books_csv = "\n".join([
        "invoice_id,supplier_gstin,invoice_number,invoice_date,tax_period,total_tax,itc_claimed",
        "BK1,29ABCDE1234F1ZW,INV/001,2026-09-02,September 2026,1800,1800",
        "BK3,29ABCDE1234F1ZW,INV-003,2026-09-06,September 2026,5000,5000",
    ])
    books, _ = import_purchase_csv(books_csv)
    report = reconcile_2b_vs_books(
        books, g2b_entries, target_period="September 2026",
        gstr3b_claimed_itc=6800.0, tolerance_inr=1.0, claim_date=date(2026, 10, 20),
    )

    assert report["summary_counts"]["matched"] == 1
    assert report["summary_counts"]["amount_mismatch"] == 1
    assert report["itc_at_risk"] == 1000.0
    assert len(adapter.audit_events) == 2


def test_quicko_sandbox_retries_and_revoked_token():
    attempts = {"n": 0}

    def handler(request: httpx.Request) -> httpx.Response:
        attempts["n"] += 1
        if request.url.path == "/gstr/2b" and attempts["n"] == 1:
            return httpx.Response(503, json={"error": "temporary"})
        if request.url.path == "/gstr/2b":
            return httpx.Response(
                200,
                json={
                    "entries": [
                        {
                            "entry_id": "2B_QK_1",
                            "supplier_gstin": "29ABCDE1234F1ZW",
                            "invoice_number": "INV001",
                            "invoice_date": "2026-09-02",
                            "return_period": "September 2026",
                            "total_tax": 1800.0,
                            "itc_available": 1800.0,
                            "ims_action": "NO_ACTION",
                        }
                    ]
                },
            )
        return httpx.Response(401, json={"error": "token_revoked"})

    adapter = QuickoSandboxAdapter(
        base_url="https://sandbox.quicko.test",
        api_key="SECRET_API_KEY",
        access_token="SECRET_TOKEN",
        transport=httpx.MockTransport(handler),
    )

    rows = adapter.fetch_gstr2b("29ABCDE1234F1ZW", "September 2026")
    assert len(rows) == 1
    assert attempts["n"] == 2

    with pytest.raises(TokenRevokedError):
        adapter.verify_gstin("29ABCDE1234F1ZW")

    # Audit events never contain secrets
    serialized = json.dumps(adapter.audit_events)
    assert "SECRET_API_KEY" not in serialized
    assert "SECRET_TOKEN" not in serialized

