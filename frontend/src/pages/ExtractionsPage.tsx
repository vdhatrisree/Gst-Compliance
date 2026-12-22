import { useEffect, useState } from 'react';
import { CheckCircle2, XCircle } from 'lucide-react';
import { useAuth } from '../contexts/AuthContext';
import { supabase } from '../lib/supabase';
import type { ExtractionResultRow } from '../types/database';

export function ExtractionsPage() {
  const { permissions } = useAuth();
  const [rows, setRows] = useState<ExtractionResultRow[]>([]);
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
  }, []);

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

