import { useEffect, useState } from 'react';
import { useAuth } from '../contexts/AuthContext';
import { supabase } from '../lib/supabase';
import type { NotificationRow } from '../types/database';

export function NotificationsPage() {
  const { profile } = useAuth();
  const [rows, setRows] = useState<NotificationRow[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [updatingId, setUpdatingId] = useState<string | null>(null);

  useEffect(() => {
    supabase
      .from('notifications')
      .select('*')
      .order('generated_at', { ascending: false })
      .then(({ data, error: err }) => {
        if (err) setError(err.message);
        else setRows((data as NotificationRow[]) ?? []);
        setLoading(false);
      });
  }, []);

  async function markAsRead(id: string) {
    setUpdatingId(id);
    setError(null);
    const now = new Date().toISOString();
    const { error: err } = await supabase
      .from('notifications')
      .update({ read_at: now })
      .eq('notification_id', id);

    setUpdatingId(null);
    if (err) {
      setError(err.message);
      return;
    }

    setRows((prev) =>
      prev.map((n) => (n.notification_id === id ? { ...n, read_at: now } : n))
    );
  }

  return (
    <div className="page">
      <div className="page-header">
        <div>
          <h1>Notifications</h1>
          <p className="muted">Showing {rows.length} visible notifications</p>
        </div>
      </div>

      {error && <div className="alert-error">{error}</div>}
      {loading ? (
        <p className="muted">Loading notifications...</p>
      ) : (
        <div className="table-wrap">
          <table>
            <thead>
              <tr>
                <th>ID</th>
                <th>Recipient</th>
                <th>Alert Type</th>
                <th>Channel</th>
                <th>Delivery</th>
                <th>Escalation</th>
                <th>Generated</th>
                <th>Read</th>
              </tr>
            </thead>
            <tbody>
              {rows.map((n) => {
                const isOwn = profile?.user_id === n.recipient_user_id;
                return (
                  <tr key={n.notification_id}>
                    <td><code>{n.notification_id}</code></td>
                    <td>{n.recipient_user_id}</td>
                    <td>{n.alert_type}</td>
                    <td>{n.channel}</td>
                    <td>{n.status}</td>
                    <td>Level {n.escalation_level}</td>
                    <td>{new Date(n.generated_at).toLocaleString()}</td>
                    <td>
                      {n.read_at ? (
                        <span className="muted small">
                          Read {new Date(n.read_at).toLocaleDateString()}
                        </span>
                      ) : isOwn ? (
                        <button
                          type="button"
                          className="btn-small"
                          disabled={updatingId === n.notification_id}
                          onClick={() => markAsRead(n.notification_id)}
                        >
                          {updatingId === n.notification_id ? 'Saving...' : 'Mark read'}
                        </button>
                      ) : (
                        <span className="muted small">Unread (other user)</span>
                      )}
                    </td>
                  </tr>
                );
              })}
              {rows.length === 0 && (
                <tr><td colSpan={8} className="empty-cell">No visible notifications.</td></tr>
              )}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}

