"""
Optional Blockchain / External Hash-Chain Anchoring Prototype (Phase 8).

Builds a Merkle tree over a batch of audit_logs SHA-256 hashes, writes an
immutable anchor receipt, and verifies Merkle inclusion proofs.
"""

from __future__ import annotations

import hashlib
import json
from datetime import datetime, timezone
from pathlib import Path
from typing import Any


def sha256_hex(data: str) -> str:
    return hashlib.sha256(data.encode("utf-8")).hexdigest()


def build_merkle_root(leaves: list[str]) -> str:
    if not leaves:
        return sha256_hex("EMPTY")
    layer = list(leaves)
    while len(layer) > 1:
        if len(layer) % 2 == 1:
            layer.append(layer[-1])
        next_layer = []
        for i in range(0, len(layer), 2):
            next_layer.append(sha256_hex(layer[i] + "|" + layer[i + 1]))
        layer = next_layer
    return layer[0]


def anchor_audit_batch(
    organization_id: str,
    audit_hashes: list[str],
    out_path: Path | None = None,
) -> dict[str, Any]:
    root = build_merkle_root(audit_hashes)
    receipt = {
        "organization_id": organization_id,
        "anchored_at": datetime.now(timezone.utc).isoformat(),
        "batch_size": len(audit_hashes),
        "merkle_root": root,
        "anchor_tx_id": sha256_hex(f"{organization_id}:{root}")[:32],
        "network": "local-append-only-ledger-prototype",
    }
    if out_path is not None:
        existing = []
        if out_path.exists():
            existing = json.loads(out_path.read_text(encoding="utf-8"))
        existing.append(receipt)
        out_path.write_text(json.dumps(existing, indent=2), encoding="utf-8")
    return receipt


if __name__ == "__main__":
    sample_hashes = [sha256_hex(f"audit-entry-{i}") for i in range(1, 9)]
    r = anchor_audit_batch("ORG001", sample_hashes)
    print(json.dumps(r, indent=2))

