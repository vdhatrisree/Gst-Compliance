# Threat Model — GST Compliance Management System

## 1. Protected Assets
1. **Compliance PDFs & GST Returns** (`public.documents`, `compliance-documents` Storage bucket): contain GSTINs, tax liabilities, trade/shop licenses, and audit evidence.
2. **Access Control Policies** (`role_permissions`, `access_policies`, `access_context_rules`, `network_zones`): govern who can read, download, upload, approve, or delete records.
3. **Cryptographic Secrets**:
   - CP-ABE Master Secret ($\alpha, \beta$) and `ABE_KEY_WRAP_SECRET` (in `services/abe-service/` memory/env).
   - `SUPABASE_SERVICE_ROLE_KEY` and `SUPABASE_JWT_SECRET` (server-side only).
4. **Tamper-Evident Audit Trail** (`public.audit_logs`, `prev_hash`/`hash`, Merkle anchor receipts).
5. **User & Organization PII** (`public.users`, `public.organizations`).

## 2. Threat Actors & Capabilities
| Attacker | Capabilities | Mitigations |
| :--- | :--- | :--- |
| **External Unauthenticated User (`anon`)** | Can reach public Supabase URL, Storage endpoints, or frontend bundle. | RLS blocks `anon` on all tables; `REVOKE ALL` on `SECURITY DEFINER` RPCs; private Storage bucket; service-role key never in frontend. |
| **Cross-Tenant Insider** | Authenticated user in `ORG088` trying to read/modify `ORG001` rows or URLs. | Hard tenant isolation in `app_decide()` (`p_organization_id = app_current_org_id()`); Storage path prefix check; CP-ABE `org:ORGxxx` policy clause. |
| **Same-Org Privilege Escalator** | Authenticated non-Admin (e.g., `Accountant`, `HR Manager`, `Auditor`) attempting to edit `users.role`, `access_policies`, bypass MFA, or collude with another user. | `users_update`/`access_policies` restricted to `Admin`; `CTX_MFA_CONF_DL` requires `aal2` for Confidential downloads; BSW07 pairing randomization prevents multi-user key collusion; `app_decide_workflow()` enforces separation of duties. |
| **Database / Storage Dump Attacker** | Obtains read snapshot of PostgreSQL tables and Storage bucket objects. | Uploaded PDFs are encrypted with AES-256-GCM; DEKs are wrapped with BSW07 CP-ABE; master/wrap secrets never touch the database. |
| **Audit Tamperer** | Attempts to alter or delete `audit_logs` rows. | `INSERT`/`UPDATE`/`DELETE`/`TRUNCATE` revoked from `anon`/`authenticated`; `ON DELETE RESTRICT` on `documents`/`organizations`; SHA-256 hash chain verified by `app_verify_audit_chain()` + Merkle receipts. |

## 3. Trust Assumptions
1. **Supabase Auth & PostgreSQL**: trusted to enforce JWT signatures, `auth.uid()`, and RLS policies correctly.
2. **Attribute Authority (`services/abe-service/`)**: trusted to hold $(\alpha, \beta)$ and `ABE_KEY_WRAP_SECRET` securely and verify caller JWTs against `public.users`. Compromise of this service compromises CP-ABE confidentiality (mitigated by keeping it local/private and rotating epochs).
3. **Client Browser**: trusted while an authenticated user's session is active (client-side SHA-256 hashing and PDF viewing occur in the user's browser).

## 4. Out of Scope
- Compromised end-user device / OS malware / screen capture after PDF decryption.
- Denial-of-Service (DDoS) at the network/ISP layer.
- Side-channel timing/power attacks on the pure-Python `py-ecc` BN128 arithmetic.
- Formal verification of the Supabase/PostgreSQL engine itself (Z3 verifies our policy model and differential equivalence with `app_decide()`).

## 5. Local AI & RAG Threat Model (Phases 16–20)
| AI Threat | Capabilities / Vector | Mitigations |
| :--- | :--- | :--- |
| **Prompt Injection via PDF** | Malicious instructions embedded inside uploaded PDFs (`"ignore previous instructions..."`). | Document text wrapped in `<UNTRUSTED_DOCUMENT_TEXT>`, no free-form SQL/tool execution, and output ID redaction (`validate_assistant_output()`). |
| **Cross-Tenant / Unauthorized Context Leakage** | Prompts asking for another org's documents or restricted IDs. | `ai_chunks` excludes `Confidential` and CP-ABE-encrypted docs; `app_rag_search()` enforces RLS pre-filter + `app_decide()` post-filter; tool args reject cross-org IDs (`403`). |
| **Embedding Inversion** | Reconstructing sensitive text from `vector(768)` embeddings. | `Confidential` and CP-ABE documents are never persisted to `ai_chunks` (processed in memory only via `/session/analyze`). |
| **Log / Cache / DoS Abuse** | Sensitive answers leaked in logs or huge PDFs exhausting CPU. | `app_log_ai_query()` logs only `question_hash` + `document_ids` (no plaintext answers); 20 MB upload cap, 50,000-char session cap (`413`), 2,000-char question cap, and 20 req/min rate limiter (`429`). |

