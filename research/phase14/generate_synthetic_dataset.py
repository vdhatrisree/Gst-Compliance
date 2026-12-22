"""
Phase 14 - Synthetic Dataset Generator (100k to 1M documents) stored on D:\Downloads.
"""

from __future__ import annotations

import argparse
import csv
import time
from pathlib import Path

ORGS = [f"ORG{i:03d}" for i in range(1, 51)]
DOC_TYPES = ["GST Return", "GST Certificate", "License", "Certificate", "Audit Evidence"]
CLASSIFICATIONS = ["Public", "Internal", "Confidential"]
STATUSES = ["Active", "Filed", "Pending Review", "Expired"]
OWNERS = [f"U{i:03d}" for i in range(1, 201)]


def generate_dataset(out_path: Path, num_rows: int = 100_000) -> dict[str, object]:
    out_path.parent.mkdir(parents=True, exist_ok=True)
    t0 = time.perf_counter()

    with out_path.open("w", newline="", encoding="utf-8") as f:
        writer = csv.writer(f)
        writer.writerow([
            "document_id",
            "organization_id",
            "document_type",
            "classification",
            "owner_user_id",
            "status",
            "filing_period",
        ])
        for i in range(num_rows):
            org = ORGS[i % len(ORGS)]
            dt = DOC_TYPES[i % len(DOC_TYPES)]
            cls = CLASSIFICATIONS[(i // len(DOC_TYPES)) % len(CLASSIFICATIONS)]
            owner = OWNERS[i % len(OWNERS)]
            st = STATUSES[i % len(STATUSES)]
            writer.writerow([f"SYN{i:07d}", org, dt, cls, owner, st, "September 2026"])

    elapsed = round(time.perf_counter() - t0, 3)
    size_mb = round(out_path.stat().st_size / (1024 * 1024), 2)
    return {
        "path": str(out_path),
        "rows": num_rows,
        "size_mb": size_mb,
        "generation_sec": elapsed,
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Generate 100k-1M synthetic documents CSV on D:")
    parser.add_argument("--rows", type=int, default=100_000)
    parser.add_argument(
        "--out",
        type=Path,
        default=Path(r"D:\Downloads\gst_synthetic_100k.csv"),
    )
    args = parser.parse_args()
    info = generate_dataset(args.out, args.rows)
    print(info)

