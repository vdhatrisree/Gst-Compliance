"""
Phase 25 - Provider-Neutral GSP Adapter Interface + Quicko Sandbox Adapter + Offline Mock Adapter.
Read-only operations only:
  - verify_gstin
  - fetch_gstr2b
  - fetch_filing_status
  - eway_bill_status
"""

from __future__ import annotations

import time
import uuid
from abc import ABC, abstractmethod
from collections import deque
from typing import Any

import httpx


class TokenRevokedError(PermissionError):
    """Raised when the taxpayer has revoked the GSP API token on the GST portal."""


class RateLimiter:
    def __init__(self, max_calls: int = 10, window_s: float = 60.0) -> None:
        self.max_calls = max_calls
        self.window_s = window_s
        self.hits: deque[float] = deque()

    def acquire(self) -> None:
        now = time.monotonic()
        while self.hits and (now - self.hits[0]) > self.window_s:
            self.hits.popleft()
        if len(self.hits) >= self.max_calls:
            raise RuntimeError("GSP client rate limit exceeded")
        self.hits.append(now)


class GspAdapter(ABC):
    provider_name: str

    @abstractmethod
    def verify_gstin(self, gstin: str) -> dict[str, Any]: ...

    @abstractmethod
    def fetch_gstr2b(self, gstin: str, return_period: str) -> list[dict[str, Any]]: ...

    @abstractmethod
    def fetch_filing_status(self, gstin: str, financial_year: str) -> list[dict[str, Any]]: ...

    @abstractmethod
    def eway_bill_status(self, ewb_number: str) -> dict[str, Any]: ...


class MockGspAdapter(GspAdapter):
    """Offline fixture adapter for deterministic tests and demos."""

    provider_name = "mock"

    def __init__(self) -> None:
        self.audit_events: list[dict[str, Any]] = []

    def _log(self, op: str, decision: str = "ALLOWED") -> str:
        req_id = f"mock-{uuid.uuid4().hex[:10]}"
        self.audit_events.append(
            {
                "provider": self.provider_name,
                "operation": op,
                "request_id": req_id,
                "decision": decision,
            }
        )
        return req_id

    def verify_gstin(self, gstin: str) -> dict[str, Any]:
        req_id = self._log("verify_gstin")
        return {
            "request_id": req_id,
            "gstin": gstin,
            "legal_name": "Demo Enterprise Pvt Ltd",
            "status": "Active",
        }

    def fetch_gstr2b(self, gstin: str, return_period: str) -> list[dict[str, Any]]:
        self._log("fetch_gstr2b")
        return [
            {
                "entry_id": "2B_MOCK_1",
                "supplier_gstin": "29ABCDE1234F1ZW",
                "invoice_number": "INV001",
                "invoice_date": "2026-09-02",
                "return_period": return_period,
                "total_tax": 1800.0,
                "itc_available": 1800.0,
                "ims_action": "NO_ACTION",
            },
            {
                "entry_id": "2B_MOCK_2",
                "supplier_gstin": "29ABCDE1234F1ZW",
                "invoice_number": "INV-003",
                "invoice_date": "2026-09-06",
                "return_period": return_period,
                "total_tax": 4000.0,
                "itc_available": 4000.0,
                "ims_action": "ACCEPTED",
            },
        ]

    def fetch_filing_status(self, gstin: str, financial_year: str) -> list[dict[str, Any]]:
        self._log("fetch_filing_status")
        return [
            {"return_type": "GSTR-1", "period": "September 2026", "status": "Filed"},
            {"return_type": "GSTR-3B", "period": "September 2026", "status": "Filed"},
        ]

    def eway_bill_status(self, ewb_number: str) -> dict[str, Any]:
        self._log("eway_bill_status")
        return {"ewb_number": ewb_number, "status": "Active", "valid_until": "2026-09-12T23:59:59Z"}


class QuickoSandboxAdapter(GspAdapter):
    """Real Quicko Sandbox HTTP adapter with rate limiting, retries, and revoked-token handling."""

    provider_name = "quicko_sandbox"

    def __init__(
        self,
        base_url: str,
        api_key: str,
        access_token: str,
        transport: httpx.BaseTransport | None = None,
    ) -> None:
        self.base_url = base_url.rstrip("/")
        self.api_key = api_key
        self.access_token = access_token
        self.limiter = RateLimiter(max_calls=20, window_s=60.0)
        self.audit_events: list[dict[str, Any]] = []
        self._client = httpx.Client(timeout=15.0, transport=transport)

    def _call(self, op: str, path: str, params: dict[str, Any]) -> dict[str, Any]:
        self.limiter.acquire()
        req_id = f"qk-{uuid.uuid4().hex[:10]}"
        delay = 0.05
        last_res: httpx.Response | None = None

        for attempt in range(3):
            res = self._client.get(
                f"{self.base_url}{path}",
                params=params,
                headers={
                    "x-api-key": self.api_key,
                    "Authorization": f"Bearer {self.access_token}",
                    "x-request-id": req_id,
                },
            )
            last_res = res
            if res.status_code == 401:
                self.audit_events.append(
                    {"provider": self.provider_name, "operation": op, "request_id": req_id, "decision": "DENIED"}
                )
                raise TokenRevokedError("GSP portal token was revoked or expired (HTTP 401)")
            if res.status_code not in (429, 500, 502, 503, 504):
                res.raise_for_status()
                self.audit_events.append(
                    {"provider": self.provider_name, "operation": op, "request_id": req_id, "decision": "ALLOWED"}
                )
                return res.json()
            if attempt < 2:
                time.sleep(delay)
                delay *= 2

        assert last_res is not None
        last_res.raise_for_status()
        return {}

    def verify_gstin(self, gstin: str) -> dict[str, Any]:
        return self._call("verify_gstin", "/taxpayers/gstin", {"gstin": gstin})

    def fetch_gstr2b(self, gstin: str, return_period: str) -> list[dict[str, Any]]:
        data = self._call("fetch_gstr2b", "/gstr/2b", {"gstin": gstin, "period": return_period})
        return data.get("entries", [])

    def fetch_filing_status(self, gstin: str, financial_year: str) -> list[dict[str, Any]]:
        data = self._call("fetch_filing_status", "/gstr/status", {"gstin": gstin, "fy": financial_year})
        return data.get("filings", [])

    def eway_bill_status(self, ewb_number: str) -> dict[str, Any]:
        return self._call("eway_bill_status", "/ewb/status", {"ewbNo": ewb_number})

