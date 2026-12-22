import { useEffect, useState } from 'react';
import { Link } from 'react-router-dom';
import { Download, Eye, Upload } from 'lucide-react';
import { useAuth } from '../contexts/AuthContext';
import { supabase } from '../lib/supabase';
import type { AccessDecision, DocumentRow } from '../types/database';

const BUCKET = 'compliance-documents';

export function DocumentsPage() {
  const { profile, session } = useAuth();
  const [rows, setRows] = useState<DocumentRow[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [deniedDecision, setDeniedDecision] = useState<AccessDecision | null>(null);
  const [inspectedDoc, setInspectedDoc] = useState<DocumentRow | null>(null);
  const [inspectAction, setInspectAction] = useState<string>('DOWNLOAD');
  const [inspectResult, setInspectResult] = useState<AccessDecision | null>(null);
  const [search, setSearch] = useState('');
  const [downloadingId, setDownloadingId] = useState<string | null>(null);

  const canInspect = profile?.role === 'Admin' || profile?.role === 'Auditor';

  useEffect(() => {
    supabase
      .from('documents')
      .select('*')
      .order('document_id')
      .then(({ data, error: err }) => {
        if (err) setError(err.message);
        else setRows((data as DocumentRow[]) ?? []);
        setLoading(false);
      });
  }, []);

  async function handleDownload(doc: DocumentRow) {
    if (!doc.storage_path) return;
    setError(null);
    setDeniedDecision(null);
    setDownloadingId(doc.document_id);

    // 1. Evaluate context-aware access + log attempt via app_check_access
    const { data: decision, error: rpcErr } = await supabase.rpc(
      'app_check_access',
      { p_document_id: doc.document_id, p_action: 'DOWNLOAD' }
    );

    if (rpcErr || !decision) {
      setDownloadingId(null);
      setError(`Access check failed: ${rpcErr?.message ?? 'No decision returned'}`);
      return;
    }

    const parsed = decision as AccessDecision;
    if (!parsed.allowed) {
      setDownloadingId(null);
      setDeniedDecision(parsed);
      return;
    }

    // 2. Generate short-lived (60s) signed URL from private bucket
    const { data: signed, error: signErr } = await supabase.storage
      .from(BUCKET)
      .createSignedUrl(doc.storage_path, 60);

    if (signErr || !signed?.signedUrl) {
      setDownloadingId(null);
      setError(signErr?.message ?? 'Could not create signed download URL.');
      return;
    }

    // 3. If document is CP-ABE encrypted, fetch ciphertext & decrypt via abe-service
    if (doc.encryption_scheme && doc.wrapped_dek) {
      try {
        const ctRes = await fetch(signed.signedUrl);
        if (!ctRes.ok) throw new Error(`Storage fetch HTTP ${ctRes.status}`);
        const ctBuf = new Uint8Array(await ctRes.arrayBuffer());
        let binary = '';
        for (let i = 0; i < ctBuf.length; i++) binary += String.fromCharCode(ctBuf[i]);

        const decRes = await fetch('/abe-api/decrypt-pdf', {
          method: 'POST',
          headers: {
            'Content-Type': 'application/json',
            Authorization: `Bearer ${session?.access_token ?? ''}`,
          },
          body: JSON.stringify({
            ciphertext_b64: btoa(binary),
            wrapped_dek: doc.wrapped_dek,
          }),
        });

        if (!decRes.ok) {
          const body = await decRes.json().catch(() => ({}));
          await supabase.rpc('app_log_decrypt_attempt', {
            p_document_id: doc.document_id,
            p_decision: 'DENIED',
            p_reason: body.detail ?? `CP-ABE decrypt HTTP ${decRes.status}`,
          });
          throw new Error(body.detail ?? `CP-ABE decrypt failed (${decRes.status})`);
        }

        const { pdf_b64 } = await decRes.json();
        await supabase.rpc('app_log_decrypt_attempt', {
          p_document_id: doc.document_id,
          p_decision: 'ALLOWED',
          p_reason: `CP-ABE epoch ${doc.key_epoch ?? 1} decrypt succeeded`,
        });

        const pdfBin = atob(pdf_b64);
        const pdfBytes = new Uint8Array(pdfBin.length);
        for (let i = 0; i < pdfBin.length; i++) pdfBytes[i] = pdfBin.charCodeAt(i);
        const url = URL.createObjectURL(new Blob([pdfBytes as unknown as BlobPart], { type: 'application/pdf' }));
        window.open(url, '_blank', 'noopener,noreferrer');
      } catch (err) {
        setError(err instanceof Error ? err.message : String(err));
      } finally {
        setDownloadingId(null);
      }
      return;
    }

    setDownloadingId(null);
    window.open(signed.signedUrl, '_blank', 'noopener,noreferrer');
  }

  async function handleInspect(doc: DocumentRow, action: string) {
    setInspectedDoc(doc);
    setInspectAction(action);
    const { data, error: err } = await supabase.rpc('app_check_access', {
      p_document_id: doc.document_id,
      p_action: action,
    });
    if (err) {
      setError(err.message);
      return;
    }
    setInspectResult(data as AccessDecision);
  }

  const filtered = rows.filter((r) => {
    const q = search.trim().toLowerCase();
    if (!q) return true;
    return (
      r.document_id.toLowerCase().includes(q) ||
      r.document_name.toLowerCase().includes(q) ||
      r.document_type.toLowerCase().includes(q) ||
      r.classification.toLowerCase().includes(q)
    );
  });

  return (
    <div className="page">
      <div className="page-header">
        <div>
          <h1>Documents</h1>
          <p className="muted">
            Showing {filtered.length} of {rows.length} visible documents
          </p>
        </div>
        <div className="header-actions">
          <input
            className="search-input"
            placeholder="Search ID, name, type, classification..."
            value={search}
            onChange={(e) => setSearch(e.target.value)}
          />
          <Link to="/upload" className="btn-primary btn-inline">
            <Upload size={16} />
            <span>Upload PDF</span>
          </Link>
        </div>
      </div>

      {error && <div className="alert-error">{error}</div>}

      {deniedDecision && (
        <div className="alert-error">
          <strong>Denied because:</strong> {deniedDecision.reason_text} (
          <code>{deniedDecision.reason_code}</code> · layer: {deniedDecision.layer}
          {deniedDecision.matched_rule_id
            ? ` · rule: ${deniedDecision.matched_rule_id}`
            : ''}
          )
          {deniedDecision.reason_code === 'DENY_CONTEXT_MFA' && (
            <>
              {' '}
              — <Link to="/mfa">Verify TOTP MFA (aal2)</Link>
            </>
          )}
        </div>
      )}

      {canInspect && inspectedDoc && inspectResult && (
        <section className="card explain-panel">
          <div className="page-header" style={{ marginBottom: 10 }}>
            <div>
              <h2>
                Access Explanation: <code>{inspectedDoc.document_id}</code> (
                {inspectedDoc.document_type} / {inspectedDoc.classification})
              </h2>
            </div>
            <div className="header-actions">
              {(['READ', 'DOWNLOAD', 'UPLOAD', 'APPROVE', 'DELETE'] as const).map(
                (act) => (
                  <button
                    key={act}
                    type="button"
                    className={`btn-small ${inspectAction === act ? '' : 'btn-outline'}`}
                    onClick={() => handleInspect(inspectedDoc, act)}
                  >
                    {act}
                  </button>
                )
              )}
            </div>
          </div>
          <div className="kv-list">
            <div>
              <dt>Decision</dt>
              <dd>{inspectResult.allowed ? 'ALLOWED' : 'DENIED'}</dd>
            </div>
            <div>
              <dt>Deciding Layer</dt>
              <dd>{inspectResult.layer}</dd>
            </div>
            <div>
              <dt>Reason Code</dt>
              <dd><code>{inspectResult.reason_code}</code></dd>
            </div>
            <div>
              <dt>Explanation</dt>
              <dd>{inspectResult.reason_text}</dd>
            </div>
            <div>
              <dt>Matched Rule</dt>
              <dd>{inspectResult.matched_rule_id ?? '—'}</dd>
            </div>
            <div>
              <dt>Context</dt>
              <dd>
                <code>
                  aal={inspectResult.context?.aal ?? '—'} · ip=
                  {inspectResult.context?.client_ip ?? '—'}
                </code>
              </dd>
            </div>
          </div>
        </section>
      )}

      {loading ? (
        <p className="muted">Loading documents...</p>
      ) : (
        <div className="table-wrap">
          <table>
            <thead>
              <tr>
                <th>ID</th>
                <th>Name</th>
                <th>Type</th>
                <th>Subtype</th>
                <th>Classification</th>
                <th>Filing Period</th>
                <th>Expiry Date</th>
                <th>Owner</th>
                <th>Status</th>
                <th>File</th>
                {canInspect && <th>Explain</th>}
              </tr>
            </thead>
            <tbody>
              {filtered.map((d) => (
                <tr key={d.document_id}>
                  <td><code>{d.document_id}</code></td>
                  <td>{d.document_name}</td>
                  <td>{d.document_type}</td>
                  <td>{d.subtype}</td>
                  <td>
                    <span className={`badge badge-${d.classification.toLowerCase()}`}>
                      {d.classification}
                    </span>
                  </td>
                  <td>{d.filing_period ?? '—'}</td>
                  <td>{d.expiry_date ?? '—'}</td>
                  <td>{d.owner_user_id}</td>
                  <td>{d.status}</td>
                  <td>
                    {d.storage_path ? (
                      <button
                        type="button"
                        className="btn-small btn-inline"
                        disabled={downloadingId === d.document_id}
                        onClick={() => handleDownload(d)}
                        title={
                          d.file_hash
                            ? `SHA-256: ${d.file_hash.slice(0, 16)}...`
                            : undefined
                        }
                      >
                        <Download size={13} />
                        <span>
                          {downloadingId === d.document_id
                            ? 'Signing...'
                            : 'Download'}
                        </span>
                      </button>
                    ) : (
                      <span className="muted small">No PDF</span>
                    )}
                  </td>
                  {canInspect && (
                    <td>
                      <button
                        type="button"
                        className="btn-small btn-outline btn-inline"
                        onClick={() => handleInspect(d, 'DOWNLOAD')}
                      >
                        <Eye size={13} />
                        <span>Inspect</span>
                      </button>
                    </td>
                  )}
                </tr>
              ))}
              {filtered.length === 0 && (
                <tr>
                  <td colSpan={canInspect ? 11 : 10} className="empty-cell">
                    No visible documents.
                  </td>
                </tr>
              )}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}
