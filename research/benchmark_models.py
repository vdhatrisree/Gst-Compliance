"""
Comparative Benchmark (Phase 8):
1. RBAC only
2. RBAC + ABAC (Deny-wins + scope + period)
3. RBAC + ABAC + CP-ABE (policy-tree decryption + HMAC verification)
"""

from __future__ import annotations

import json
import time
from pathlib import Path
from typing import Any

from cpabe_prototype import CPABEAuthority, decrypt_document

RBAC_BASELINE = {
    "Admin": {"READ", "DOWNLOAD", "UPLOAD", "APPROVE", "SHARE", "DELETE"},
    "Compliance Officer": {"READ", "DOWNLOAD", "UPLOAD", "APPROVE", "SHARE"},
    "Finance Manager": {"READ", "DOWNLOAD", "UPLOAD", "APPROVE"},
    "Accountant": {"READ", "DOWNLOAD", "UPLOAD"},
    "HR Manager": {"READ", "DOWNLOAD"},
    "Auditor": {"READ", "DOWNLOAD"},
}

ABAC_DENY_RULES = {
    ("Finance Manager", "License", "Confidential", "READ"),
    ("HR Manager", "License", "Confidential", "READ"),
}


def check_rbac(role: str, action: str) -> bool:
    return action in RBAC_BASELINE.get(role, set())


def check_rbac_abac(
    user_org: str,
    doc_org: str,
    role: str,
    doc_type: str,
    classification: str,
    action: str,
) -> bool:
    if user_org != doc_org:
        return False
    if (role, doc_type, classification, action) in ABAC_DENY_RULES:
        return False
    return check_rbac(role, action)


def run_benchmark(iterations: int = 500) -> dict[str, Any]:
    auth = CPABEAuthority()
    policy = "(org:ORG001 AND (role:Admin OR role:Compliance_Officer))"
    user_keys = auth.keygen("DEMO002", ["org:ORG001", "role:Compliance_Officer"])
    payload = b"Sample GST Compliance PDF Content " * 256  # ~8 KB
    envelope = auth.encrypt_document(payload, policy)

    # 1. RBAC only
    t0 = time.perf_counter()
    for _ in range(iterations):
        check_rbac("Compliance Officer", "READ")
    rbac_ms = ((time.perf_counter() - t0) * 1000) / iterations

    # 2. RBAC + ABAC
    t0 = time.perf_counter()
    for _ in range(iterations):
        check_rbac_abac("ORG001", "ORG001", "Compliance Officer", "License", "Confidential", "READ")
    abac_ms = ((time.perf_counter() - t0) * 1000) / iterations

    # 3. RBAC + ABAC + CP-ABE (decrypt)
    t0 = time.perf_counter()
    for _ in range(iterations):
        if check_rbac_abac("ORG001", "ORG001", "Compliance Officer", "License", "Confidential", "READ"):
            decrypt_document(envelope, user_keys)
    cpabe_ms = ((time.perf_counter() - t0) * 1000) / iterations

    # Keygen & Encrypt latencies
    t0 = time.perf_counter()
    for _ in range(iterations):
        auth.keygen("DEMO002", ["org:ORG001", "role:Compliance_Officer"])
    keygen_ms = ((time.perf_counter() - t0) * 1000) / iterations

    t0 = time.perf_counter()
    for _ in range(iterations):
        auth.encrypt_document(payload, policy)
    encrypt_ms = ((time.perf_counter() - t0) * 1000) / iterations

    results = {
        "iterations": iterations,
        "payload_bytes": len(payload),
        "rbac_only_avg_ms": round(rbac_ms, 5),
        "rbac_abac_avg_ms": round(abac_ms, 5),
        "rbac_abac_cpabe_decrypt_avg_ms": round(cpabe_ms, 5),
        "cpabe_keygen_avg_ms": round(keygen_ms, 5),
        "cpabe_encrypt_avg_ms": round(encrypt_ms, 5),
    }
    return results


if __name__ == "__main__":
    res = run_benchmark(500)
    out = Path(__file__).with_name("benchmark_results.json")
    out.write_text(json.dumps(res, indent=2), encoding="utf-8")
    print(json.dumps(res, indent=2))

