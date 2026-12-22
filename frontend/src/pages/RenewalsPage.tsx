import { useEffect, useState } from 'react';
import { supabase } from '../lib/supabase';
import type { RenewalRow } from '../types/database';

export function RenewalsPage() {
  const [rows, setRows] = useState<RenewalRow[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    supabase
      .from('renewals')
      .select('*')
      .order('renewal_id')
      .then(({ data, error: err }) => {
        if (err) setError(err.message);
        else setRows((data as RenewalRow[]) ?? []);
        setLoading(false);
      });
  }, []);

  return (
    <div className="page">
      <div className="page-header">
        <div>
          <h1>Renewals</h1>
          <p className="muted">Showing {rows.length} visible renewals</p>
        </div>
      </div>

      {error && <div className="alert-error">{error}</div>}
      {loading ? (
        <p className="muted">Loading renewals...</p>
      ) : (
        <div className="table-wrap">
          <table>
            <thead>
              <tr>
                <th>Renewal ID</th>
                <th>Compliance Type</th>
                <th>Expiry Date</th>
                <th>Grace (days)</th>
                <th>Responsible</th>
                <th>Approval</th>
                <th>Renewal Status</th>
                <th>Escalation</th>
                <th>Document</th>
              </tr>
            </thead>
            <tbody>
              {rows.map((r) => (
                <tr key={r.renewal_id}>
                  <td><code>{r.renewal_id}</code></td>
                  <td>{r.compliance_type}</td>
                  <td>{r.expiry_date}</td>
                  <td>{r.grace_period}</td>
                  <td>{r.responsible_user}</td>
                  <td>{r.approval_status}</td>
                  <td>{r.renewal_status}</td>
                  <td>Level {r.escalation_level}</td>
                  <td><code>{r.document_id}</code></td>
                </tr>
              ))}
              {rows.length === 0 && (
                <tr><td colSpan={9} className="empty-cell">No visible renewals.</td></tr>
              )}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}

