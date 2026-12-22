"""
Phase 14 - Scale & Latency Evaluation:
1. Indexed vs unindexed RLS-style lookup on 100k synthetic documents (SQLite B-tree vs full scan,
   plus live PostgreSQL app_decide() if SUPABASE_DB_URL is set).
2. Four-configuration comparison on the same dataset:
   - RBAC only
   - RBAC + ABAC
   - RBAC + ABAC + Context rules (MFA, time window, CIDR)
   - RBAC + ABAC + Context rules + CP-ABE (BSW07 BN128)
3. Warm-up and measured run counts are explicitly recorded.
"""

from __future__ import annotations

import csv
import ipaddress
import json
import sqlite3
import sys
import time
from pathlib import Path
from typing import Any

ABE_DIR = Path(__file__).resolve().parents[2] / "services" / "abe-service"
sys.path.insert(0, str(ABE_DIR))

from cpabe_bsw07 import BSW07Authority  # noqa: E402

WARMUP_RUNS = 50
MEASURED_RUNS = 200
ABE_WARMUP = 2
ABE_RUNS = 5

RBAC_PERMS = {
    ("Admin", "READ"): True,
    ("Compliance Officer", "READ"): True,
    ("Finance Manager", "READ"): True,
    ("HR Manager", "READ"): True,
    ("Auditor", "READ"): True,
}
ABAC_DENY = {
    ("Finance Manager", "License", "Confidential", "READ"),
    ("HR Manager", "License", "Confidential", "READ"),
}
TRUSTED_NET = ipaddress.ip_network("10.10.0.0/16")


def _p95(vals: list[float]) -> float:
    s = sorted(vals)
    idx = min(len(s) - 1, int(0.95 * len(s)))
    return s[idx]


def measure_index_vs_no_index(csv_path: Path) -> dict[str, Any]:
    db_path = Path(r"D:\Downloads\gst_synthetic_bench.sqlite")
    if db_path.exists():
        db_path.unlink()

    conn = sqlite3.connect(str(db_path))
    cur = conn.cursor()
    cur.execute(
        """
        CREATE TABLE docs (
            document_id TEXT PRIMARY KEY,
            organization_id TEXT NOT NULL,
            document_type TEXT NOT NULL,
            classification TEXT NOT NULL,
            owner_user_id TEXT NOT NULL,
            status TEXT NOT NULL,
            filing_period TEXT
        )
        """
    )
    with csv_path.open("r", encoding="utf-8") as f:
        reader = csv.reader(f)
        next(reader)
        cur.executemany(
            "INSERT INTO docs VALUES (?, ?, ?, ?, ?, ?, ?)",
            reader,
        )
    conn.commit()

    query = """
        SELECT count(*) FROM docs
        WHERE organization_id = 'ORG001'
          AND document_type = 'License'
          AND classification = 'Confidential'
    """

    # Unindexed scan
    for _ in range(5):
        cur.execute(query).fetchone()
    unindexed_ms = []
    for _ in range(30):
        t0 = time.perf_counter()
        cur.execute(query).fetchone()
        unindexed_ms.append((time.perf_counter() - t0) * 1000.0)

    # Create composite index matching RLS / ABAC filter
    cur.execute(
        "CREATE INDEX idx_docs_org_type_cls ON docs(organization_id, document_type, classification)"
    )
    conn.commit()

    for _ in range(5):
        cur.execute(query).fetchone()
    indexed_ms = []
    for _ in range(30):
        t0 = time.perf_counter()
        cur.execute(query).fetchone()
        indexed_ms.append((time.perf_counter() - t0) * 1000.0)

    conn.close()
    if db_path.exists():
        db_path.unlink()

    return {
        "warmup_runs": 5,
        "measured_runs": 30,
        "unindexed_avg_ms": round(sum(unindexed_ms) / len(unindexed_ms), 3),
        "unindexed_p95_ms": round(_p95(unindexed_ms), 3),
        "indexed_avg_ms": round(sum(indexed_ms) / len(indexed_ms), 3),
        "indexed_p95_ms": round(_p95(indexed_ms), 3),
    }


def measure_four_configs() -> dict[str, Any]:
    def eval_rbac(role: str, action: str) -> bool:
        return RBAC_PERMS.get((role, action), False)

    def eval_abac(user_org: str, doc_org: str, role: str, dt: str, cls: str, action: str) -> bool:
        if user_org != doc_org:
            return False
        if (role, dt, cls, action) in ABAC_DENY:
            return False
        return eval_rbac(role, action)

    def eval_context(
        user_org: str, doc_org: str, role: str, dt: str, cls: str, action: str,
        aal: str, ip_str: str, hour_utc: int
    ) -> bool:
        if not eval_abac(user_org, doc_org, role, dt, cls, action):
            return False
        if cls == "Confidential" and action == "DOWNLOAD" and aal != "aal2":
            return False
        if not (0 <= hour_utc < 24):
            return False
        if ipaddress.ip_address(ip_str) not in TRUSTED_NET:
            return False
        return True

    # 1. RBAC only
    for _ in range(WARMUP_RUNS):
        eval_rbac("Compliance Officer", "READ")
    t_rbac = []
    for _ in range(MEASURED_RUNS):
        t0 = time.perf_counter()
        eval_rbac("Compliance Officer", "READ")
        t_rbac.append((time.perf_counter() - t0) * 1000.0)

    # 2. RBAC + ABAC
    for _ in range(WARMUP_RUNS):
        eval_abac("ORG001", "ORG001", "Compliance Officer", "License", "Confidential", "READ")
    t_abac = []
    for _ in range(MEASURED_RUNS):
        t0 = time.perf_counter()
        eval_abac("ORG001", "ORG001", "Compliance Officer", "License", "Confidential", "READ")
        t_abac.append((time.perf_counter() - t0) * 1000.0)

    # 3. RBAC + ABAC + Context
    for _ in range(WARMUP_RUNS):
        eval_context("ORG001", "ORG001", "Compliance Officer", "License", "Confidential", "READ", "aal2", "10.10.1.5", 12)
    t_ctx = []
    for _ in range(MEASURED_RUNS):
        t0 = time.perf_counter()
        eval_context("ORG001", "ORG001", "Compliance Officer", "License", "Confidential", "READ", "aal2", "10.10.1.5", 12)
        t_ctx.append((time.perf_counter() - t0) * 1000.0)

    # 4. RBAC + ABAC + Context + CP-ABE (4-attribute policy)
    auth = BSW07Authority()
    attrs = ["org:ORG001", "type:LICENSE", "cls:CONFIDENTIAL", "role:COMPLIANCE_OFFICER"]
    policy = " AND ".join(attrs)
    sk = auth.keygen("DEMO002", attrs)
    env = auth.encrypt_dek(b"0" * 32, policy)

    for _ in range(ABE_WARMUP):
        auth.decrypt_dek(env, sk)
    t_abe = []
    for _ in range(ABE_RUNS):
        t0 = time.perf_counter()
        if eval_context("ORG001", "ORG001", "Compliance Officer", "License", "Confidential", "READ", "aal2", "10.10.1.5", 12):
            auth.decrypt_dek(env, sk)
        t_abe.append((time.perf_counter() - t0) * 1000.0)

    return {
        "policy_warmup_runs": WARMUP_RUNS,
        "policy_measured_runs": MEASURED_RUNS,
        "abe_warmup_runs": ABE_WARMUP,
        "abe_measured_runs": ABE_RUNS,
        "configurations": [
            {"name": "RBAC only", "avg_ms": round(sum(t_rbac) / len(t_rbac), 5), "p95_ms": round(_p95(t_rbac), 5)},
            {"name": "RBAC + ABAC", "avg_ms": round(sum(t_abac) / len(t_abac), 5), "p95_ms": round(_p95(t_abac), 5)},
            {"name": "RBAC + ABAC + Context", "avg_ms": round(sum(t_ctx) / len(t_ctx), 5), "p95_ms": round(_p95(t_ctx), 5)},
            {"name": "RBAC + ABAC + Context + CP-ABE", "avg_ms": round(sum(t_abe) / len(t_abe), 2), "p95_ms": round(_p95(t_abe), 2)},
        ],
    }


def measure_abe_scaling() -> list[dict[str, Any]]:
    auth = BSW07Authority()
    dek = b"1" * 32
    rows = []
    for n in (2, 4, 6, 8, 10):
        attrs = [f"attr:A{i}" for i in range(1, n + 1)]
        policy = " AND ".join(attrs)
        sk = auth.keygen("BENCH", attrs)
        enc_times = []
        dec_times = []
        for _ in range(3):
            t0 = time.perf_counter()
            env = auth.encrypt_dek(dek, policy)
            enc_times.append((time.perf_counter() - t0) * 1000.0)
            t1 = time.perf_counter()
            auth.decrypt_dek(env, sk)
            dec_times.append((time.perf_counter() - t1) * 1000.0)
        rows.append({
            "attributes": n,
            "encrypt_avg_ms": round(sum(enc_times) / len(enc_times), 2),
            "decrypt_avg_ms": round(sum(dec_times) / len(dec_times), 2),
        })
    return rows


if __name__ == "__main__":
    csv_file = Path(r"D:\Downloads\gst_synthetic_100k.csv")
    print(json.dumps({
        "index_vs_no_index": measure_index_vs_no_index(csv_file),
        "four_configs": measure_four_configs(),
        "abe_scaling": measure_abe_scaling(),
    }, indent=2))

