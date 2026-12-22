import { useCallback, useEffect, useState } from 'react';
import { CheckCheck } from 'lucide-react';
import { useAuth } from '../contexts/AuthContext';
import { supabase } from '../lib/supabase';
import type { NotificationRow } from '../types/database';

export function NotificationsPage() {
  const { profile } = useAuth();
  const [rows, setRows] = useState<NotificationRow[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [updatingId, setUpdatingId] = useState<string | null>(null);
  const [markingAll, setMarkingAll] = useState(false);
  const [filter, setFilter] = useState<'all' | 'unread'>('all');

  const fetchNotifications = useCallback(async () => {
    const { data, error: err } = await supabase
      .from('notifications')
      .select('*')
      .order('generated_at', { ascending: false });

    if (err) setError(err.message);
    else setRows((data as NotificationRow[]) ?? []);
    setLoading(false);
  }, []);

  useEffect(() => {
    fetchNotifications();

    const channel = supabase
      .channel('notifications-live')
      .on(
        'postgres_changes',
        { event: '*', schema: 'public', table: 'notifications' },
        () => {
          fetchNotifications();
        }
      )
      .subscribe();

    return () => {
      supabase.removeChannel(channel);
    };
  }, [fetchNotifications]);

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

  async function markAllOwnRead() {
    setMarkingAll(true);
    setError(null);
    const { error: err } = await supabase.rpc('app_mark_all_notifications_read');
    setMarkingAll(false);
    if (err) {
      setError(err.message);
      return;
    }
    await fetchNotifications();
  }

  const ownUnreadCount = rows.filter(
    (n) => n.recipient_user_id === profile?.user_id && !n.read_at
  ).length;

  const visible =
    filter === 'unread' ? rows.filter((n) => !n.read_at) : rows;

  return (
    <div className="page">
      <div className="page-header">
        <div>
          <h1>Notifications</h1>
          <p className="muted">
            Showing {visible.length} of {rows.length} visible notifications (live via
            Supabase Realtime)
          </p>
        </div>
        <div className="header-actions">
          <button
            type="button"
            className={`btn-small ${filter === 'all' ? '' : 'btn-outline'}`}
            onClick={() => setFilter('all')}
          >
            All ({rows.length})
          </button>
          <button
            type="button"
            className={`btn-small ${filter === 'unread' ? '' : 'btn-outline'}`}
            onClick={() => setFilter('unread')}
          >
            Unread ({rows.filter((n) => !n.read_at).length})
          </button>
          {ownUnreadCount > 0 && (
            <button
              type="button"
              className="btn-primary btn-inline"
              disabled={markingAll}
              onClick={markAllOwnRead}
            >
              <CheckCheck size={16} />
              <span>{markingAll ? 'Marking...' : 'Mark all mine read'}</span>
            </button>
          )}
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
                <th>Retries</th>
                <th>Escalation</th>
                <th>Generated</th>
                <th>Read</th>
              </tr>
            </thead>
            <tbody>
              {visible.map((n) => {
                const isOwn = profile?.user_id === n.recipient_user_id;
                return (
                  <tr key={n.notification_id}>
                    <td><code>{n.notification_id}</code></td>
                    <td>{n.recipient_user_id}</td>
                    <td>{n.alert_type}</td>
                    <td>{n.channel}</td>
                    <td title={n.last_error ?? undefined}>
                      {n.status}
                      {n.last_error ? ' ⚠' : ''}
                    </td>
                    <td>{n.retry_count ?? 0}</td>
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
              {visible.length === 0 && (
                <tr>
                  <td colSpan={9} className="empty-cell">
                    No notifications to show.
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
