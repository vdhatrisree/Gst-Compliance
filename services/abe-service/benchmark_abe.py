"""
Benchmark BSW07 CP-ABE encryption & decryption time vs attribute count (2..10).
"""

from __future__ import annotations

import json
import secrets
import time
from pathlib import Path

from cpabe_bsw07 import BSW07Authority


def run_scaling_benchmark() -> list[dict[str, float | int]]:
    auth = BSW07Authority()
    dek = secrets.token_bytes(32)
    rows: list[dict[str, float | int]] = []

    for n_attrs in (2, 4, 6, 8, 10):
        attrs = [f"attr:A{i}" for i in range(1, n_attrs + 1)]
        policy = " AND ".join(attrs)
        sk = auth.keygen("BENCH_USER", attrs)

        t0 = time.perf_counter()
        env = auth.encrypt_dek(dek, policy)
        enc_ms = (time.perf_counter() - t0) * 1000.0

        t1 = time.perf_counter()
        recovered = auth.decrypt_dek(env, sk)
        dec_ms = (time.perf_counter() - t1) * 1000.0
        assert recovered == dek

        rows.append(
            {
                "attributes": n_attrs,
                "encrypt_ms": round(enc_ms, 2),
                "decrypt_ms": round(dec_ms, 2),
            }
        )
    return rows


if __name__ == "__main__":
    results = run_scaling_benchmark()
    out = Path(__file__).with_name("abe_benchmark_results.json")
    out.write_text(json.dumps(results, indent=2), encoding="utf-8")
    print(json.dumps(results, indent=2))

