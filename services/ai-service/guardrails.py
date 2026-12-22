"""
Phase 19 - Compliance Assistant Guardrails, Deterministic Calculators, and Rate Limiter.
"""

from __future__ import annotations

import re
import time
from collections import defaultdict, deque
from typing import Any

from fastapi import HTTPException

ALLOWED_TOOLS = {
    "upcoming_expiries",
    "overdue_filings",
    "tax_totals",
    "renewal_status",
    "gst_exposure",
    "itc_at_risk",
    "expiring_eway_bills",
}

ORG_ID_PATTERN = re.compile(r"\bORG\d{3,}\b", re.IGNORECASE)
DOC_ID_PATTERN = re.compile(r"\bD(?:TEST|OC)?\d{2,}\b", re.IGNORECASE)


class SlidingWindowRateLimiter:
    def __init__(self, max_requests: int = 20, window_seconds: int = 60) -> None:
        self.max_requests = max_requests
        self.window_seconds = window_seconds
        self._hits: dict[str, deque[float]] = defaultdict(deque)

    def check(self, key: str) -> None:
        now = time.monotonic()
        q = self._hits[key]
        while q and (now - q[0]) > self.window_seconds:
            q.popleft()
        if len(q) >= self.max_requests:
            raise HTTPException(
                status_code=429,
                detail=f"Rate limit exceeded ({self.max_requests} requests/{self.window_seconds}s)",
            )
        q.append(now)


def compute_gst_penalty(
    days_overdue: int,
    tax_due: float = 0.0,
    is_nil_return: bool = False,
) -> dict[str, float | int]:
    """Deterministic Indian GST late-fee + 18% p.a. interest calculation in code."""
    d = max(0, int(days_overdue))
    daily_fee = 20.0 if is_nil_return else 50.0
    late_fee = min(d * daily_fee, 10_000.0)
    interest = round(max(0.0, tax_due) * 0.18 * (d / 365.0), 2)
    return {
        "days_overdue": d,
        "late_fee_inr": late_fee,
        "interest_inr": interest,
        "total_penalty_inr": round(late_fee + interest, 2),
    }


def validate_tool_call(
    tool_name: str,
    tool_args: dict[str, Any],
    caller_org: str,
) -> dict[str, Any]:
    if tool_name not in ALLOWED_TOOLS:
        raise HTTPException(status_code=400, detail=f"Tool {tool_name!r} is not in allowlist")

    if "organization_id" in tool_args and tool_args["organization_id"] != caller_org:
        raise HTTPException(
            status_code=403,
            detail=f"Cross-organization tool argument rejected ({tool_args['organization_id']} != {caller_org})",
        )

    if tool_name == "upcoming_expiries":
        days = int(tool_args.get("days", 60))
        if not (1 <= days <= 365):
            raise HTTPException(status_code=400, detail="days must be between 1 and 365")
        return {"days": days}

    if tool_name == "tax_totals":
        fy = tool_args.get("financial_year")
        if fy is not None and not re.match(r"^20\d{2}-\d{2}$", str(fy)):
            raise HTTPException(status_code=400, detail="financial_year must match YYYY-YY")
        return {"financial_year": fy}

    return {}


def select_tool_for_question(question: str) -> tuple[str, dict[str, Any]] | None:
    q = question.lower()
    if any(k in q for k in ("eway", "e-way", "transit")):
        return ("expiring_eway_bills", {"hours": 24})
    if any(k in q for k in ("itc at risk", "2b", "reconcil", "mismatch")):
        return ("itc_at_risk", {})
    if any(k in q for k in ("exposure", "late fee", "interest", "penalty", "fine")):
        return ("gst_exposure", {})
    if any(k in q for k in ("expir", "due soon", "upcoming")):
        return ("upcoming_expiries", {"days": 60})
    if any(k in q for k in ("overdue", "late")):
        return ("overdue_filings", {})
    if any(k in q for k in ("tax total", "cgst", "sgst", "igst", "total tax")):
        return ("tax_totals", {})
    if any(k in q for k in ("renewal", "escalat")):
        return ("renewal_status", {})
    return None


def validate_assistant_output(
    answer: str,
    allowed_org: str,
    allowed_doc_ids: set[str],
) -> tuple[str, list[str]]:
    """Reject/redact any organization or document IDs not in the caller's allowed set."""
    violations: list[str] = []

    def _check_org(m: re.Match[str]) -> str:
        val = m.group(0).upper()
        if val != allowed_org.upper():
            violations.append(f"unauthorized_org:{val}")
            return "[REDACTED_ORG]"
        return m.group(0)

    def _check_doc(m: re.Match[str]) -> str:
        val = m.group(0).upper()
        if val not in {d.upper() for d in allowed_doc_ids}:
            violations.append(f"unauthorized_doc:{val}")
            return "[REDACTED_DOC]"
        return m.group(0)

    cleaned = ORG_ID_PATTERN.sub(_check_org, answer)
    cleaned = DOC_ID_PATTERN.sub(_check_doc, cleaned)
    return cleaned, violations

