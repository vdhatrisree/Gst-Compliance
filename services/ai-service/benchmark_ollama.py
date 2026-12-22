"""
Phase 16 - Benchmark local Ollama embedding & chat models on CPU.
"""

from __future__ import annotations

import json
import time
from pathlib import Path

import httpx

OLLAMA_URL = "http://127.0.0.1:11434"
EMBED_MODEL = "nomic-embed-text"
CHAT_MODELS = ["qwen3:4b-instruct", "qwen2.5:3b", "qwen2.5:7b"]


def bench_embed() -> dict[str, object]:
    sample = "GST Return GSTR-3B for September 2026: Total tax payable INR 36,000, due 20-Oct-2026."
    with httpx.Client(timeout=120.0) as client:
        t0 = time.perf_counter()
        res = client.post(
            f"{OLLAMA_URL}/api/embed",
            json={"model": EMBED_MODEL, "input": sample},
        )
        ms = round((time.perf_counter() - t0) * 1000.0, 2)
        res.raise_for_status()
        data = res.json()
        dims = len(data["embeddings"][0])
    return {"model": EMBED_MODEL, "dims": dims, "latency_ms": ms}


def bench_chat(model: str) -> dict[str, object]:
    prompt = "Summarize in one sentence: GSTR-3B due date is 20th of the following month."
    with httpx.Client(timeout=180.0) as client:
        t0 = time.perf_counter()
        res = client.post(
            f"{OLLAMA_URL}/api/generate",
            json={
                "model": model,
                "prompt": prompt,
                "stream": False,
                "options": {"num_predict": 60},
            },
        )
        wall_ms = round((time.perf_counter() - t0) * 1000.0, 2)
        res.raise_for_status()
        data = res.json()
        eval_count = data.get("eval_count", 0)
        eval_dur_s = max(data.get("eval_duration", 1) / 1e9, 1e-6)
        tok_per_sec = round(eval_count / eval_dur_s, 2)
    return {
        "model": model,
        "wall_ms": wall_ms,
        "tokens_generated": eval_count,
        "tokens_per_sec": tok_per_sec,
    }


if __name__ == "__main__":
    out = {
        "embedding": bench_embed(),
        "chat": [bench_chat(m) for m in CHAT_MODELS],
    }
    Path(__file__).with_name("ollama_benchmark.json").write_text(
        json.dumps(out, indent=2), encoding="utf-8"
    )
    print(json.dumps(out, indent=2))

