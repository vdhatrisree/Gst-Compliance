import { useEffect, useState } from 'react';
import { Calculator } from 'lucide-react';
import { supabase } from '../lib/supabase';
import type { GstComplianceRow } from '../types/database';

interface ExposureBreakdown {
  is_estimate: boolean;
  days_delayed: number;
  total_exposure: number;
  late_fee: { rule_id: string; total: number; cgst: number; sgst: number };
  interest: { rule_id: string; method: string; amount: number; excess_itc_interest: number };
  steps: Array<{ step: string; rule_id?: string; detail: string }>;
}

export function GstRecordsPage() {
  const [rows, setRows] = useState<GstComplianceRow[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [selected, setSelected] = useState<GstComplianceRow | null>(null);
  const [breakdown, setBreakdown] = useState<ExposureBreakdown | null>(null);

  useEffect(() => {
    supabase
      .from('gst_compliance')
      .select('*')
      .order('gst_record_id')
      .then(({ data, error: err }) => {
        if (err) setError(err.message);
        else setRows((data as GstComplianceRow[]) ?? []);
        setLoading(false);
      });
  }, []);

  async function inspectExposure(row: GstComplianceRow) {
    setError(null);
    setSelected(row);
    const { data, error: err } = await supabase.rpc('app_calculate_gst_exposure', {
      p_return_type: row.return_type,
      p_tax_period: row.tax_period,
      p_due_date: row.due_date,
      p_filing_date: row.filing_date,
      p_net_liability: Number(row.total_tax),
      p_cash_ledger_min_bal: 0,
      p_is_nil: Number(row.total_tax) === 0,
      p_turnover_slab: 'above_5cr',
    });
    if (err) {
      setError(err.message);
      return;
    }
    setBreakdown(data as ExposureBreakdown);
  }

  return (
    <div className="page">
      <div className="page-header">
        <div>
          <h1>GST Records</h1>
          <p className="muted">Showing {rows.length} visible GST compliance records</p>
        </div>
      </div>

      {error && <div className="alert-error">{error}</div>}

      {selected && breakdown && (
        <section className="card explain-panel">
          <div className="page-header" style={{ marginBottom: 10 }}>
            <div>
              <h2>
                Estimated Exposure: <code>{selected.gst_record_id}</code> ({selected.return_type} ·{' '}
                {selected.tax_period})
              </h2>
              <p className="muted small">
                Estimate only — calculated from versioned <code>gst_rules</code>
              </p>
            </div>
            <span className="badge badge-internal">
              Estimate: ₹{breakdown.total_exposure.toLocaleString('en-IN')}
            </span>
          </div>
          <div className="kv-list">
            <div>
              <dt>Days Delayed</dt>
              <dd>{breakdown.days_delayed} days</dd>
            </div>
            <div>
              <dt>Late Fee (CGST + SGST)</dt>
              <dd>
                ₹{breakdown.late_fee.total} (₹{breakdown.late_fee.cgst} + ₹{breakdown.late_fee.sgst}) ·{' '}
                <code>{breakdown.late_fee.rule_id}</code>
              </dd>
            </div>
            <div>
              <dt>Interest ({breakdown.interest.method})</dt>
              <dd>
                ₹{breakdown.interest.amount} · <code>{breakdown.interest.rule_id}</code>
              </dd>
            </div>
          </div>
          <ul className="small" style={{ marginTop: 10, paddingLeft: 18 }}>
            {breakdown.steps.map((s) => (
              <li key={s.step}>
                <strong>{s.step}</strong>
                {s.rule_id ? ` [${s.rule_id}]` : ''}: {s.detail}
              </li>
            ))}
          </ul>
        </section>
      )}

      {loading ? (
        <p className="muted">Loading GST records...</p>
      ) : (
        <div className="table-wrap">
          <table>
            <thead>
              <tr>
                <th>Record ID</th>
                <th>GSTIN</th>
                <th>Return</th>
                <th>FY</th>
                <th>Tax Period</th>
                <th>Due Date</th>
                <th>Filing Date</th>
                <th>Status</th>
                <th>Total Tax</th>
                <th>Document</th>
                <th>Exposure</th>
              </tr>
            </thead>
            <tbody>
              {rows.map((g) => (
                <tr key={g.gst_record_id}>
                  <td><code>{g.gst_record_id}</code></td>
                  <td><code>{g.gstin}</code></td>
                  <td>{g.return_type}</td>
                  <td>{g.financial_year}</td>
                  <td>{g.tax_period}</td>
                  <td>{g.due_date}</td>
                  <td>{g.filing_date ?? '—'}</td>
                  <td>{g.filing_status}</td>
                  <td>₹{Number(g.total_tax).toLocaleString('en-IN')}</td>
                  <td><code>{g.document_id}</code></td>
                  <td>
                    <button
                      type="button"
                      className="btn-small btn-outline btn-inline"
                      onClick={() => inspectExposure(g)}
                    >
                      <Calculator size={13} />
                      <span>Calculate</span>
                    </button>
                  </td>
                </tr>
              ))}
              {rows.length === 0 && (
                <tr><td colSpan={11} className="empty-cell">No visible GST records.</td></tr>
              )}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}
