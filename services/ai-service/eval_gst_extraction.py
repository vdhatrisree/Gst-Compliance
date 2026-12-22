"""
Phase 17 - Synthetic 105-PDF GST Dataset Generator + Field-Level Accuracy Evaluation.
Generates clean, messy-layout, rotated, and rasterized PDFs on D:\Downloads\gst_eval_pdfs\.
"""

from __future__ import annotations

import json
import random
from pathlib import Path
from typing import Any

import fitz

from gst_extractor import extract_gst_fields, make_valid_gstin

FIELDS = [
    "gstin",
    "return_type",
    "tax_period",
    "taxable_value",
    "cgst",
    "sgst",
    "igst",
    "total_tax",
    "filing_date",
]

MONTHS = [
    "April", "May", "June", "July", "August", "September",
    "October", "November", "December", "January", "February", "March",
]
RET_TYPES = ["GSTR-1", "GSTR-3B"]


def _build_pdf_bytes(gt: dict[str, Any], variant: str) -> bytes:
    doc = fitz.open()
    page = doc.new_page(width=595, height=842)

    if variant == "messy":
        lines = [
            f"FORM {gt['return_type']}   *** PROVISIONAL COPY ***",
            f"Taxpayer GSTIN : {gt['gstin']}    Period: {gt['tax_period']}",
            f"Date of Filing : {gt['filing_date']}",
            f"Taxable Value  : INR {gt['taxable_value']:,.2f}",
            f"CGST: {gt['cgst']:.2f} | SGST: {gt['sgst']:.2f} | IGST: {gt['igst']:.2f}",
            f"Total Tax : Rs. {gt['total_tax']:,.2f}",
        ]
    else:
        lines = [
            "GOVERNMENT OF INDIA - GST RETURN SUMMARY",
            f"Return Type: {gt['return_type']}",
            f"GSTIN: {gt['gstin']}",
            f"Tax Period: {gt['tax_period']}",
            f"Filing Date: {gt['filing_date']}",
            f"Taxable Value: {gt['taxable_value']:.2f}",
            f"CGST: {gt['cgst']:.2f}",
            f"SGST: {gt['sgst']:.2f}",
            f"IGST: {gt['igst']:.2f}",
            f"Total Tax: {gt['total_tax']:.2f}",
        ]

    y = 72
    for ln in lines:
        page.insert_text((50, y), ln, fontsize=12)
        y += 26

    if variant == "rotated":
        page.set_rotation(90)

    return doc.tobytes()


def run_evaluation(n_pdfs: int = 105) -> dict[str, Any]:
    out_dir = Path(r"D:\Downloads\gst_eval_pdfs")
    out_dir.mkdir(parents=True, exist_ok=True)

    rng = random.Random(42)
    correct_counts = {f: 0 for f in FIELDS}
    valid_flags_zero = 0

    for i in range(n_pdfs):
        state = f"{(i % 29) + 1:02d}"
        pan = f"ABCDE{1000 + i:04d}F"
        gstin = make_valid_gstin(f"{state}{pan}1Z")
        ret = RET_TYPES[i % len(RET_TYPES)]
        month = MONTHS[i % len(MONTHS)]
        taxable = float((i + 1) * 10_000)
        if i % 3 == 0:
            cgst = 0.0
            sgst = 0.0
            igst = round(taxable * 0.18, 2)
        else:
            cgst = round(taxable * 0.09, 2)
            sgst = round(taxable * 0.09, 2)
            igst = 0.0
        total = round(cgst + sgst + igst, 2)

        gt = {
            "gstin": gstin,
            "return_type": ret,
            "tax_period": f"{month} 2026",
            "taxable_value": taxable,
            "cgst": cgst,
            "sgst": sgst,
            "igst": igst,
            "total_tax": total,
            "filing_date": f"2026-{(i % 12) + 1:02d}-{(i % 20) + 1:02d}",
        }

        variant = ("clean", "messy", "rotated")[i % 3]
        pdf_bytes = _build_pdf_bytes(gt, variant)
        (out_dir / f"gst_synth_{i:03d}.pdf").write_bytes(pdf_bytes)

        # Evaluate deterministic text/OCR + regex extractor for reproducible baseline
        res = extract_gst_fields(pdf_bytes, use_ollama=False)
        pred = res["extracted_json"]
        if not res["validation_flags"]:
            valid_flags_zero += 1

        for f in FIELDS:
            if f in ("taxable_value", "cgst", "sgst", "igst", "total_tax"):
                if abs(float(pred.get(f, -1)) - float(gt[f])) < 0.01:
                    correct_counts[f] += 1
            else:
                if str(pred.get(f, "")).strip().lower() == str(gt[f]).strip().lower():
                    correct_counts[f] += 1

    accuracy = {f: round(correct_counts[f] * 100.0 / n_pdfs, 2) for f in FIELDS}
    overall = round(sum(accuracy.values()) / len(FIELDS), 2)

    report = {
        "pdfs_evaluated": n_pdfs,
        "dataset_dir": str(out_dir),
        "zero_validation_flags_count": valid_flags_zero,
        "field_accuracy_pct": accuracy,
        "overall_field_accuracy_pct": overall,
    }

    docs_dir = Path(__file__).resolve().parents[2] / "docs"
    (docs_dir / "phase17_extraction_accuracy.json").write_text(
        json.dumps(report, indent=2), encoding="utf-8"
    )
    md_lines = [
        "# Phase 17: GST Field Extraction Accuracy Report",
        "",
        f"- **Synthetic PDFs evaluated**: `{n_pdfs}` (clean, messy, and 90°-rotated layouts in `D:\\Downloads\\gst_eval_pdfs`)",
        f"- **Zero validation flags**: `{valid_flags_zero}/{n_pdfs}`",
        f"- **Overall field-level accuracy**: **{overall}%**",
        "",
        "| Field | Accuracy (%) |",
        "| :--- | :---: |",
    ]
    for f, pct in accuracy.items():
        md_lines.append(f"| `{f}` | {pct}% |")
    (docs_dir / "phase17_extraction_accuracy.md").write_text(
        "\n".join(md_lines) + "\n", encoding="utf-8"
    )
    return report


if __name__ == "__main__":
    print(json.dumps(run_evaluation(105), indent=2))

