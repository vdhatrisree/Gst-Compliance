import { useEffect, useState } from 'react';
import { Link } from 'react-router-dom';
import { Download, Upload } from 'lucide-react';
import { supabase } from '../lib/supabase';
import type { DocumentRow } from '../types/database';

const BUCKET = 'compliance-documents';

export function DocumentsPage() {
  const [rows, setRows] = useState<DocumentRow[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [search, setSearch] = useState('');
  const [downloadingId, setDownloadingId] = useState<string | null>(null);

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
    setDownloadingId(doc.document_id);

    // 1. Explicitly check DOWNLOAD permission via app_is_allowed('DOWNLOAD', ...)
    const { data: allowed, error: rpcErr } = await supabase.rpc(
      'app_can_download_document',
      { p_document_id: doc.document_id }
    );

    if (rpcErr) {
      setDownloadingId(null);
      setError(`Permission check failed: ${rpcErr.message}`);
      return;
    }

    if (!allowed) {
      setDownloadingId(null);
      setError(
        `Download denied for ${doc.document_id} (${doc.document_type} / ${doc.classification}).`
      );
      return;
    }

    // 2. Generate short-lived (60s) signed URL from private bucket
    const { data: signed, error: signErr } = await supabase.storage
      .from(BUCKET)
      .createSignedUrl(doc.storage_path, 60);

    setDownloadingId(null);
    if (signErr || !signed?.signedUrl) {
      setError(signErr?.message ?? 'Could not create signed download URL.');
      return;
    }

    window.open(signed.signedUrl, '_blank', 'noopener,noreferrer');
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
                </tr>
              ))}
              {filtered.length === 0 && (
                <tr>
                  <td colSpan={10} className="empty-cell">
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
