import { useEffect, useState } from 'react';
import { supabase } from '../lib/supabase';
import type { GstComplianceRow } from '../types/database';

export function GstRecordsPage() {
  const [rows, setRows] = useState<GstComplianceRow[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);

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

  return (
    <div className="page">
      <div className="page-header">
        <div>
          <h1>GST Records</h1>
          <p className="muted">Showing {rows.length} visible GST compliance records</p>
        </div>
      </div>

      {error && <div className="alert-error">{error}</div>}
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
                </tr>
              ))}
              {rows.length === 0 && (
                <tr><td colSpan={10} className="empty-cell">No visible GST records.</td></tr>
              )}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}

