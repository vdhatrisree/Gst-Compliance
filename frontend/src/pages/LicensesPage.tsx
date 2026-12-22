import { useEffect, useState } from 'react';
import { supabase } from '../lib/supabase';
import type { LicenseRow } from '../types/database';

export function LicensesPage() {
  const [rows, setRows] = useState<LicenseRow[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    supabase
      .from('licenses')
      .select('*')
      .order('license_id')
      .then(({ data, error: err }) => {
        if (err) setError(err.message);
        else setRows((data as LicenseRow[]) ?? []);
        setLoading(false);
      });
  }, []);

  return (
    <div className="page">
      <div className="page-header">
        <div>
          <h1>Licenses</h1>
          <p className="muted">Showing {rows.length} visible licenses</p>
        </div>
      </div>

      {error && <div className="alert-error">{error}</div>}
      {loading ? (
        <p className="muted">Loading licenses...</p>
      ) : (
        <div className="table-wrap">
          <table>
            <thead>
              <tr>
                <th>License ID</th>
                <th>Type</th>
                <th>Number</th>
                <th>Authority</th>
                <th>Issue Date</th>
                <th>Expiry Date</th>
                <th>Grace (days)</th>
                <th>Responsible</th>
                <th>Document</th>
                <th>Status</th>
              </tr>
            </thead>
            <tbody>
              {rows.map((l) => (
                <tr key={l.license_id}>
                  <td><code>{l.license_id}</code></td>
                  <td>{l.license_type}</td>
                  <td>{l.license_number}</td>
                  <td>{l.issuing_authority}</td>
                  <td>{l.issue_date}</td>
                  <td>{l.expiry_date}</td>
                  <td>{l.grace_period ?? '—'}</td>
                  <td>{l.responsible_user}</td>
                  <td><code>{l.document_id}</code></td>
                  <td>{l.status}</td>
                </tr>
              ))}
              {rows.length === 0 && (
                <tr><td colSpan={10} className="empty-cell">No visible licenses.</td></tr>
              )}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}

