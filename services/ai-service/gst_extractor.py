"""
Phase 17 - GST Return PDF Text/OCR Extraction + Strict Code-Level Validation.
"""

from __future__ import annotations

import json
import os
import re
from datetime import datetime
from typing import Any

import fitz  # PyMuPDF
import httpx

GSTIN_CHARSET = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ"
GSTIN_REGEX = re.compile(r"^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$")
VALID_RETURN_TYPES = {"GSTR-1", "GSTR-3B", "GSTR-9", "GSTR-2B"}
MONTH_NAMES = (
    "January|February|March|April|May|June|July|August|September|October|November|December"
)
PERIOD_REGEX = re.compile(rf"^({MONTH_NAMES})\s+20[2-3][0-9]$", re.IGNORECASE)


def gstin_checksum_char(first14: str) -> str:
    """Compute official GSTIN 15th check digit using base-36 weighted mod-36."""
    total = 0
    for idx, ch in enumerate(first14):
        code = GSTIN_CHARSET.index(ch)
        factor = 1 if idx % 2 == 0 else 2
        prod = code * factor
        total += (prod // 36) + (prod % 36)
    rem = total % 36
    check_val = (36 - rem) % 36
    return GSTIN_CHARSET[check_val]


def make_valid_gstin(first14: str) -> str:
    return first14 + gstin_checksum_char(first14)


def validate_gst_fields(data: dict[str, Any]) -> list[str]:
    flags: list[str] = []

    gstin = str(data.get("gstin") or "").strip().upper()
    if len(gstin) != 15 or not GSTIN_REGEX.match(gstin):
        flags.append("INVALID_GSTIN_FORMAT")
    elif gstin[14] != gstin_checksum_char(gstin[:14]):
        flags.append("INVALID_GSTIN_CHECKSUM")

    ret_type = str(data.get("return_type") or "").strip().upper()
    if ret_type not in VALID_RETURN_TYPES:
        flags.append("INVALID_RETURN_TYPE")

    period = str(data.get("tax_period") or "").strip()
    if not PERIOD_REGEX.match(period):
        flags.append("IMPLAUSIBLE_TAX_PERIOD")

    filing_date = str(data.get("filing_date") or "").strip()
    try:
        dt = datetime.strptime(filing_date, "%Y-%m-%d").date()
        if dt.year < 2017 or dt.year > 2035:
            flags.append("IMPLAUSIBLE_FILING_DATE")
    except ValueError:
        flags.append("INVALID_FILING_DATE")

    try:
        taxable = float(data.get("taxable_value", 0))
        cgst = float(data.get("cgst", 0))
        sgst = float(data.get("sgst", 0))
        igst = float(data.get("igst", 0))
        total = float(data.get("total_tax", 0))
        if taxable < 0 or cgst < 0 or sgst < 0 or igst < 0 or total < 0:
            flags.append("NEGATIVE_AMOUNT")
        if abs((cgst + sgst + igst) - total) > 0.01:
            flags.append("TAX_SUM_MISMATCH")
    except (TypeError, ValueError):
        flags.append("INVALID_NUMERIC_AMOUNT")

    return flags


def extract_text_from_pdf(pdf_bytes: bytes) -> tuple[str, list[int]]:
    """Extract text via PyMuPDF; use Tesseract OCR if a page has < 20 chars."""
    doc = fitz.open(stream=pdf_bytes, filetype="pdf")
    pages_text: list[str] = []
    ocr_pages: list[int] = []

    for page_idx, page in enumerate(doc, start=1):
        txt = page.get_text("text").strip()
        if len(txt) < 20:
            ocr_txt = _ocr_page(page)
            if ocr_txt:
                txt = ocr_txt
                ocr_pages.append(page_idx)
        pages_text.append(txt)

    return "\n".join(pages_text), ocr_pages


def _ocr_page(page: fitz.Page) -> str:
    try:
        import io
        import pytesseract
        from PIL import Image

        tess_cmd = os.environ.get("TESSERACT_CMD", r"D:\Tesseract-OCR\tesseract.exe")
        if os.path.exists(tess_cmd):
            pytesseract.pytesseract.tesseract_cmd = tess_cmd

        pix = page.get_pixmap(dpi=150)
        img = Image.open(io.BytesIO(pix.tobytes("png")))
        return pytesseract.image_to_string(img).strip()
    except Exception:
        return ""


def _regex_extract_gst(text: str) -> dict[str, Any]:
    def _num(pattern: str) -> float:
        m = re.search(pattern, text, re.IGNORECASE)
        if not m:
            return 0.0
        return float(m.group(1).replace(",", ""))

    gstin_m = re.search(r"\b([0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z])\b", text)
    ret_m = re.search(r"\b(GSTR-1|GSTR-3B|GSTR-9|GSTR-2B)\b", text, re.IGNORECASE)
    per_m = re.search(
        rf"(?:Tax\s*Period|Period)\s*[:\-]?\s*(({MONTH_NAMES})\s+20[2-3][0-9])",
        text,
        re.IGNORECASE,
    )
    date_m = re.search(
        r"(?:Filing\s*Date|Date\s*of\s*Filing)\s*[:\-]?\s*(\d{4}-\d{2}-\d{2})",
        text,
        re.IGNORECASE,
    )

    return {
        "gstin": gstin_m.group(1).upper() if gstin_m else "",
        "return_type": ret_m.group(1).upper() if ret_m else "",
        "tax_period": per_m.group(1) if per_m else "",
        "taxable_value": _num(r"Taxable\s*Value\s*[:\-]?\s*(?:INR|Rs\.?)?\s*([\d,]+(?:\.\d+)?)"),
        "cgst": _num(r"CGST\s*[:\-]?\s*(?:INR|Rs\.?)?\s*([\d,]+(?:\.\d+)?)"),
        "sgst": _num(r"SGST\s*[:\-]?\s*(?:INR|Rs\.?)?\s*([\d,]+(?:\.\d+)?)"),
        "igst": _num(r"IGST\s*[:\-]?\s*(?:INR|Rs\.?)?\s*([\d,]+(?:\.\d+)?)"),
        "total_tax": _num(r"Total\s*Tax\s*[:\-]?\s*(?:INR|Rs\.?)?\s*([\d,]+(?:\.\d+)?)"),
        "filing_date": date_m.group(1) if date_m else "",
    }


def extract_gst_fields(pdf_bytes: bytes, use_ollama: bool = True) -> dict[str, Any]:
    text, ocr_pages = extract_text_from_pdf(pdf_bytes)
    extracted: dict[str, Any] | None = None

    if use_ollama and text.strip():
        ollama_url = os.environ.get("OLLAMA_URL", "http://127.0.0.1:11434")
        model = os.environ.get("AI_CHAT_MODEL", "qwen3:4b-instruct")
        prompt = (
            "Extract GST return fields as strict JSON with keys: "
            "gstin, return_type, tax_period, taxable_value, cgst, sgst, igst, total_tax, filing_date (YYYY-MM-DD). "
            "Return ONLY JSON.\n\nTEXT:\n" + text[:12000]
        )
        try:
            with httpx.Client(timeout=60.0) as client:
                res = client.post(
                    f"{ollama_url}/api/generate",
                    json={"model": model, "prompt": prompt, "format": "json", "stream": False},
                )
                if res.status_code == 200:
                    extracted = json.loads(res.json().get("response", "{}"))
        except Exception:
            extracted = None

    if not extracted or not isinstance(extracted, dict):
        extracted = _regex_extract_gst(text)

    flags = validate_gst_fields(extracted)
    confidence = max(0.1, round(1.0 - 0.18 * len(flags) - (0.05 if ocr_pages else 0.0), 3))
    return {
        "extracted_json": extracted,
        "validation_flags": flags,
        "confidence": confidence,
        "ocr_pages": ocr_pages,
        "status": "pending_review",
    }

