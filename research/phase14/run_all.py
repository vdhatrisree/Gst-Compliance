"""
Phase 14 - Single-command orchestrator:
  python research/phase14/run_all.py

Generates:
  - D:\Downloads\gst_synthetic_100k.csv (100,000 synthetic documents)
  - docs/phase14_results.json
  - docs/phase14_evaluation.md
  - docs/plots/index_vs_no_index.png
  - docs/plots/model_comparison.png
  - docs/plots/abe_scaling.png
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt

from attack_suite import run_all_attacks
from generate_synthetic_dataset import generate_dataset
from scale_and_latency_eval import (
    measure_abe_scaling,
    measure_four_configs,
    measure_index_vs_no_index,
)


def make_plots(results: dict, plots_dir: Path) -> None:
    plots_dir.mkdir(parents=True, exist_ok=True)

    # 1. Index vs No Index
    idx_data = results["index_vs_no_index"]
    fig, ax = plt.subplots(figsize=(6, 4))
    labels = ["Unindexed Scan", "Composite Index"]
    avgs = [idx_data["unindexed_avg_ms"], idx_data["indexed_avg_ms"]]
    ax.bar(labels, avgs, color=["#dc2626", "#16a34a"])
    ax.set_ylabel("Average Query Latency (ms)")
    ax.set_title(f"100k-Row RLS Filter: Unindexed vs Indexed ({idx_data['measured_runs']} runs)")
    for i, v in enumerate(avgs):
        ax.text(i, v, f"{v:.3f} ms", ha="center", va="bottom", fontsize=9)
    fig.tight_layout()
    fig.savefig(plots_dir / "index_vs_no_index.png", dpi=150)
    plt.close(fig)

    # 2. Four-Configuration Comparison (log scale)
    cfgs = results["four_configs"]["configurations"]
    fig, ax = plt.subplots(figsize=(7.5, 4.2))
    names = [c["name"] for c in cfgs]
    vals = [max(c["avg_ms"], 1e-5) for c in cfgs]
    ax.bar(names, vals, color=["#64748b", "#2563eb", "#7c3aed", "#059669"])
    ax.set_yscale("log")
    ax.set_ylabel("Avg Latency (ms, log scale)")
    ax.set_title("Access Control Overhead Across 4 Configurations")
    plt.xticks(rotation=15, ha="right")
    for i, v in enumerate(vals):
        ax.text(i, v, f"{v:.4g} ms", ha="center", va="bottom", fontsize=8)
    fig.tight_layout()
    fig.savefig(plots_dir / "model_comparison.png", dpi=150)
    plt.close(fig)

    # 3. CP-ABE Scaling vs Attribute Count
    abe = results["abe_scaling"]
    fig, ax = plt.subplots(figsize=(6.5, 4))
    xs = [r["attributes"] for r in abe]
    ax.plot(xs, [r["encrypt_avg_ms"] for r in abe], marker="o", label="Encrypt DEK")
    ax.plot(xs, [r["decrypt_avg_ms"] for r in abe], marker="s", label="Decrypt DEK")
    ax.set_xlabel("Policy Attribute Count (AND-conjunction)")
    ax.set_ylabel("Latency (ms)")
    ax.set_title("BSW07 CP-ABE Latency vs Attribute Count (BN128)")
    ax.legend()
    ax.grid(True, alpha=0.3)
    fig.tight_layout()
    fig.savefig(plots_dir / "abe_scaling.png", dpi=150)
    plt.close(fig)


def write_markdown(results: dict, out_md: Path) -> None:
    ds = results["dataset"]
    idx = results["index_vs_no_index"]
    fc = results["four_configs"]
    abe = results["abe_scaling"]
    attacks = results["attacks"]

    lines = [
        "# Phase 14: Scale, Latency & Attack Evaluation",
        "",
        "## 1. Synthetic Dataset",
        f"- **Path**: `{ds['path']}` (stored on `D:`)",
        f"- **Rows**: `{ds['rows']:,}` documents ({ds['size_mb']} MB, generated in {ds['generation_sec']}s)",
        "",
        "## 2. Indexed vs Unindexed RLS Lookup",
        f"- Warm-up: `{idx['warmup_runs']}` runs | Measured: `{idx['measured_runs']}` runs",
        f"- **Unindexed full scan**: avg `{idx['unindexed_avg_ms']} ms` (p95 `{idx['unindexed_p95_ms']} ms`)",
        f"- **Composite B-tree index**: avg `{idx['indexed_avg_ms']} ms` (p95 `{idx['indexed_p95_ms']} ms`)",
        "",
        "![Index vs No Index](plots/index_vs_no_index.png)",
        "",
        "## 3. Four-Configuration Comparison",
        f"- Policy checks: `{fc['policy_warmup_runs']}` warm-up, `{fc['policy_measured_runs']}` measured runs",
        f"- CP-ABE checks: `{fc['abe_warmup_runs']}` warm-up, `{fc['abe_measured_runs']}` measured runs",
        "",
        "| Configuration | Avg Latency (ms) | p95 Latency (ms) |",
        "| :--- | :---: | :---: |",
    ]
    for c in fc["configurations"]:
        lines.append(f"| {c['name']} | {c['avg_ms']} | {c['p95_ms']} |")

    lines.extend(
        [
            "",
            "![Model Comparison](plots/model_comparison.png)",
            "",
            "## 4. CP-ABE Scaling vs Attribute Count",
            "",
            "| Attributes | Encrypt Avg (ms) | Decrypt Avg (ms) |",
            "| :---: | :---: | :---: |",
        ]
    )
    for r in abe:
        lines.append(f"| {r['attributes']} | {r['encrypt_avg_ms']} | {r['decrypt_avg_ms']} |")

    lines.extend(
        [
            "",
            "![ABE Scaling](plots/abe_scaling.png)",
            "",
            "## 5. Attack Suite Results (6/6 Blocked / Detected)",
            "",
            "| Attack | Blocked / Caught | Mechanism |",
            "| :--- | :---: | :--- |",
        ]
    )
    for a in attacks:
        lines.append(f"| `{a['attack']}` | **{a['attack_blocked']}** | {a['reason']} |")

    out_md.write_text("\n".join(lines) + "\n", encoding="utf-8")


def main() -> int:
    parser = argparse.ArgumentParser(description="Run full Phase 14 evaluation")
    parser.add_argument("--rows", type=int, default=100_000)
    args = parser.parse_args()

    csv_path = Path(r"D:\Downloads\gst_synthetic_100k.csv")
    dataset_info = generate_dataset(csv_path, args.rows)
    idx_info = measure_index_vs_no_index(csv_path)
    four_cfg = measure_four_configs()
    abe_scale = measure_abe_scaling()
    attacks = run_all_attacks()

    if not all(a["attack_blocked"] for a in attacks):
        raise RuntimeError("At least one attack was NOT blocked!")

    results = {
        "dataset": dataset_info,
        "index_vs_no_index": idx_info,
        "four_configs": four_cfg,
        "abe_scaling": abe_scale,
        "attacks": attacks,
    }

    docs_dir = Path(__file__).resolve().parents[2] / "docs"
    (docs_dir / "phase14_results.json").write_text(
        json.dumps(results, indent=2), encoding="utf-8"
    )
    make_plots(results, docs_dir / "plots")
    write_markdown(results, docs_dir / "phase14_evaluation.md")
    print("Phase 14 evaluation complete. All 6 attacks blocked.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

