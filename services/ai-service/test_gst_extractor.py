"""
Unit tests for Phase 17 GST field validator & PDF extractor.
"""

from __future__ import annotations

from gst_extractor import (
    extract_gst_fields,
    make_valid_gstin,
    validate_gst_fields,
)
from eval_gst_extraction import _build_pdf_bytes


def test_gstin_checksum_and_tax_sum_validation():
    good_gstin = make_valid_gstin("29ABCDE1234F1Z")
    good = {
        "gstin": good_gstin,
        "return_type": "GSTR-3B",
        "tax_period": "September 2026",
        "taxable_value": 100000,
        "cgst": 9000,
        "sgst": 9000,
        "igst": 0,
        "total_tax": 18000,
        "filing_date": "2026-10-20",
    }
    assert validate_gst_fields(good) == []

    # Bad checksum digit
    bad_gstin = good_gstin[:14] + ("A" if good_gstin[14] != "A" else "B")
    assert "INVALID_GSTIN_CHECKSUM" in validate_gst_fields({**good, "gstin": bad_gstin})

    # Tax sum mismatch
    assert "TAX_SUM_MISMATCH" in validate_gst_fields({**good, "total_tax": 19000})


def test_pdf_extraction_clean_and_rotated():
    gt = {
        "gstin": make_valid_gstin("27PQRSX5678L1Z"),
        "return_type": "GSTR-1",
        "tax_period": "August 2026",
        "taxable_value": 150000.0,
        "cgst": 13500.0,
        "sgst": 13500.0,
        "igst": 0.0,
        "total_tax": 27000.0,
        "filing_date": "2026-09-11",
    }
    for variant in ("clean", "messy", "rotated"):
        pdf_bytes = _build_pdf_bytes(gt, variant)
        res = extract_gst_fields(pdf_bytes, use_ollama=False)
        assert res["validation_flags"] == []
        assert res["extracted_json"]["gstin"] == gt["gstin"]
        assert res["extracted_json"]["total_tax"] == gt["total_tax"]

