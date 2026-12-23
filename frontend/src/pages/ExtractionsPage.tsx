import { useEffect, useState, type FormEvent } from 'react';
import { CheckCircle2, FileUp, XCircle } from 'lucide-react';
import { useAuth } from '../contexts/AuthContext';
import { supabase } from '../lib/supabase';
import type { DocumentRow, ExtractionResultRow } from '../types/database';

export function ExtractionsPage() {
  const { permissions, profile, session } = useAuth();
  const [rows, setRows] = useState<ExtractionResultRow[]>([]);
  const [gstDocs, setGstDocs] = useState<DocumentRow[]>([]);
  const [selectedDocId, setSelectedDocId] = useState('');
  const [pdfFile, setPdfFile] = useState<File | null>(null);
  const [extracting, setExtracting] = useState(false);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [editing, setEditing] = useState<Record<string, ExtractionResultRow['extracted_json']>>({});
  const [busyId, setBusyId] = useState<string | null>(null);

  const canUpload = permissions.some((p) => p.action === 'UPLOAD' && p.allowed);

  async function loadRows() {
    const { data, error: err } = await supabase
      .from('extraction_results')
      .select('*')
      .order('created_at', { ascending: false });
    if (err) setError(err.message);
    else {
      const list = (data as ExtractionResultRow[]) ?? [];
      setRows(list);
      const map: Record<string, ExtractionResultRow['extracted_json']> = {};
      for (const r of list) map[r.extraction_id] = { ...r.extracted_json };
      setEditing(map);
    }
    setLoading(false);
  }

  useEffect(() => {
    loadRows();
    supabase
      .from('documents')
      .select('document_id, document_name, document_type')
      .eq('document_type', 'GST Return')
      .order('document_id')
      .then(({ data }) => {
        const list = (data as DocumentRow[]) ?? [];
        setGstDocs(list);
        if (list.length > 0) setSelectedDocId(list[0].document_id);
      });
  }, []);

  async function handleRunExtraction(e: FormEvent) {
    e.preventDefault();
    if (!profile || !selectedDocId || !pdfFile) return;
    setError(null);
    setExtracting(true);

    try {
      const form = new FormData();
      form.append('file', pdfFile);
      const res = await fetch('/ai-api/extract-gst', {
        method: 'POST',
        headers: { Authorization: `Bearer ${session?.access_token ?? ''}` },
        body: form,
      });
      if (!res.ok) {
        const body = await res.json().catch(() => ({}));
        throw new Error(body.detail ?? `AI service HTTP ${res.status}`);
      }
      const ext = await res.json();
      const extId = `EXT${Date.now().toString(36).slice(-7).toUpperCase()}`;
      const { error: insErr } = await supabase.from('extraction_results').insert({
        extraction_id: extId,
        document_id: selectedDocId,
        organization_id: profile.organization_id,
        extracted_json: ext.extracted_json,
        confidence: ext.confidence ?? 0.5,
        validation_flags: ext.validation_flags ?? [],
        status: 'pending_review',
      });
      if (insErr) throw new Error(insErr.message);

      setPdfFile(null);
      await loadRows();
    } catch (err) {
      setError(
        `Extraction failed (ensure services/ai-service is running on :8001): ${
          err instanceof Error ? err.message : String(err)
        }`
      );
    } finally {
      setExtracting(false);
    }
  }

  function updateField(
    id: string,
    key: keyof ExtractionResultRow['extracted_json'],
    val: string
  ) {
    setEditing((prev) => ({
      ...prev,
      [id]: {
        ...prev[id],
        [key]:
          key === 'taxable_value' ||
          key === 'cgst' ||
          key === 'sgst' ||
          key === 'igst' ||
          key === 'total_tax'
            ? Number(val)
            : val,
      },
    }));
  }

  async function handleDecide(id: string, decision: 'confirmed' | 'rejected') {
    setError(null);
    setBusyId(id);
    const { error: err } = await supabase.rpc('app_confirm_extraction', {
      p_extraction_id: id,
      p_decision: decision,
      p_corrected: decision === 'confirmed' ? editing[id] : null,
    });
    setBusyId(null);
    if (err) {
      setError(err.message);
      return;
    }
    await loadRows();
  }

  return (
    <div className="page">
      <div className="page-header">
        <div>
          <h1>GST Extraction Review</h1>
          <p className="muted">
            Extracted fields require human confirmation (UPLOAD permission) before writing to{' '}
            <code>gst_compliance</code>.
          </p>
        </div>
      </div>

      {error && <div className="alert-error">{error}</div>}

      {canUpload && (
        <section className="card" style={{ marginBottom: 16 }}>
          <h2 className="inline-status" style={{ marginBottom: 10 }}>
            <FileUp size={17} /> Extract GST Fields from PDF
          </h2>
          <form onSubmit={handleRunExtraction} className="header-actions">
            <select
              value={selectedDocId}
              onChange={(e) => setSelectedDocId(e.target.value)}
              required
              style={{ padding: '8px 10px', borderRadius: 8, border: '1px solid var(--border)' }}
            >
              {gstDocs.map((d) => (
                <option key={d.document_id} value={d.document_id}>
                  {d.document_id} · {d.document_name}
                </option>
              ))}
            </select>
            <input
              type="file"
              accept="application/pdf,.pdf"
              required
              onChange={(e) => setPdfFile(e.target.files?.[0] ?? null)}
            />
            <button type="submit" className="btn-primary btn-inline" disabled={extracting || !pdfFile}>
              <span>{extracting ? 'Extracting...' : 'Extract & Queue for Review'}</span>
            </button>
          </form>
        </section>
      )}

      {loading ? (
        <p className="muted">Loading extractions...</p>
      ) : rows.length === 0 ? (
        <div className="card">
          <p className="muted">No extraction results pending or recorded yet.</p>
        </div>
      ) : (
        <div style={{ display: 'flex', flexDirection: 'column', gap: 14 }}>
          {rows.map((r) => {
            const vals = editing[r.extraction_id] ?? r.extracted_json;
            const isPending = r.status === 'pending_review';
            return (
              <section key={r.extraction_id} className="card">
                <div className="page-header" style={{ marginBottom: 10 }}>
                  <div>
                    <strong>
                      <code>{r.extraction_id}</code> · Document <code>{r.document_id}</code>
                    </strong>
                    <div className="muted small">
                      Confidence: {(Number(r.confidence) * 100).toFixed(0)}% · Flags:{' '}
                      {r.validation_flags.length === 0 ? (
                        'None'
                      ) : (
                        <code>{r.validation_flags.join(', ')}</code>
                      )}
                    </div>
                  </div>
                  <span
                    className={`badge ${
                      r.status === 'confirmed'
                        ? 'badge-public'
                        : r.status === 'rejected'
                        ? 'badge-confidential'
                        : 'badge-internal'
                    }`}
                  >
                    {r.status}
                  </span>
                </div>

                <div className="form-grid">
                  {(
                    [
                      ['gstin', 'GSTIN'],
                      ['return_type', 'Return Type'],
                      ['tax_period', 'Tax Period'],
                      ['filing_date', 'Filing Date'],
                      ['taxable_value', 'Taxable Value'],
                      ['cgst', 'CGST'],
                      ['sgst', 'SGST'],
                      ['igst', 'IGST'],
                      ['total_tax', 'Total Tax'],
                    ] as const
                  ).map(([k, label]) => (
                    <label key={k} className="field">
                      <span>{label}</span>
                      <input
                        type="text"
                        disabled={!isPending || !canUpload}
                        value={String(vals[k] ?? '')}
                        onChange={(e) => updateField(r.extraction_id, k, e.target.value)}
                      />
                    </label>
                  ))}
                </div>

                {isPending && canUpload && (
                  <div className="header-actions" style={{ marginTop: 14, justifyContent: 'flex-end' }}>
                    <button
                      type="button"
                      className="btn-small btn-outline btn-inline"
                      disabled={busyId === r.extraction_id}
                      onClick={() => handleDecide(r.extraction_id, 'rejected')}
                    >
                      <XCircle size={14} />
                      <span>Reject</span>
                    </button>
                    <button
                      type="button"
                      className="btn-primary btn-inline"
                      disabled={busyId === r.extraction_id}
                      onClick={() => handleDecide(r.extraction_id, 'confirmed')}
                    >
                      <CheckCircle2 size={15} />
                      <span>{busyId === r.extraction_id ? 'Saving...' : 'Confirm to GST Records'}</span>
                    </button>
                  </div>
                )}
              </section>
            );
          })}
        </div>
      )}
    </div>
  );
}

