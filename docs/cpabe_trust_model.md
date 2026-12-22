# Phase 12: Hybrid CP-ABE Core — Library Spike, Trust Model & Benchmark

## 1. Library Spike & Selection
- **`rabe` (Rust / Python bindings)**: Checked PyPI and local toolchain (`cargo` / `rustc` are not installed on Windows, and `rabe` has no prebuilt Python wheel on PyPI).
- **Charm-Crypto (WSL2)**: Available only via native PBC/GMP compilation inside WSL2, which separates the service from the Windows `.venv` and CI runner.
- **Selected Implementation (`py-ecc` BN128 BSW07)**: Implemented a pure-Python pairing-based **BSW07** (Bethencourt–Sahai–Waters) CP-ABE scheme directly over `py_ecc.optimized_bn128` (`G1`, `G2`, `FQ12`, optimal Ate pairing) paired with `cryptography` AES-256-GCM key wrapping. This runs natively in `.venv` on `D:` and in GitHub Actions without native C/Rust toolchains while preserving genuine bilinear pairing collusion resistance.

## 2. Trust Model
- **Master Secret ($\alpha, \beta$) & Key-Wrapping Secret (`ABE_KEY_WRAP_SECRET`)**:
  - Live **only** in the `services/abe-service/` process memory / environment variables. Never stored in PostgreSQL or Supabase Storage.
- **Wrapped User Secret Keys**:
  - User secret keys are wrapped with AES-256-GCM (AAD bound to `user_id`) and carry per-attribute epoch numbers (`attr@e<epoch>`).
- **Threat Boundaries**:
  1. **Database / Storage Compromise**: An attacker who dumps PostgreSQL (`documents`, `users`, `access_policies`) and Supabase Storage buckets obtains only AES-GCM ciphertexts and wrapped DEKs — **nothing readable is revealed** without the Attribute Authority's pairing keys.
  2. **Attribute Authority Compromise**: Compromise of `services/abe-service/` (or its master secret $\alpha, \beta$) allows forging attribute keys and decrypting envelopes. Mitigation: keep the service local/private behind Supabase JWT verification (`public.users` attribute lookup) and rotate `ABE_KEY_WRAP_SECRET` + attribute epochs.
- **Revocation by Epoch**:
  - Bumping an attribute's epoch (`POST /rotate-epoch`) increments `attr@e<epoch>` so old keys cannot unseal newly re-keyed document envelopes.

## 3. Scaling Benchmark (Encrypt / Decrypt vs Attribute Count)
Measured via [benchmark_abe.py](file:///d:/Projects/gst-compliance/services/abe-service/benchmark_abe.py) (`BN128` pure-Python pairings, `AND`-conjunction policies of 2–10 attributes):

| Attributes | Encrypt Time (ms) | Decrypt Time (ms) |
| :---: | :---: | :---: |
| 2 | 211.65 | 1398.93 |
| 4 | 270.76 | 2665.56 |
| 6 | 462.02 | 3761.72 |
| 8 | 521.45 | 4565.19 |
| 10 | 648.79 | 7927.47 |

Both encryption and decryption scale linearly with the number of policy attributes ($O(n)$ elliptic-curve scalar multiplications / pairings). In production, a Rust/C pairing backend (e.g., `rabe` or `mcl`) reduces these latencies by ~50–100× while keeping the exact same envelope and epoch model.
