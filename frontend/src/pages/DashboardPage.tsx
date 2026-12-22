import { useEffect, useState } from 'react';
import { Link } from 'react-router-dom';
import { useAuth } from '../contexts/AuthContext';
import { supabase } from '../lib/supabase';

interface Counts {
  documents: number;
  licenses: number;
  gst: number;
  renewals: number;
  notifications: number;
  unreadNotifications: number;
  auditLogs: number | null;
  estimatedExposure: number;
  itcAtRisk: number;
  upcomingReturns: number;
  expiringEwbs: number;
}

export function DashboardPage() {
  const { profile, organization, permissions } = useAuth();
  const [counts, setCounts] = useState<Counts | null>(null);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    if (!profile) return;
    let active = true;

    async function fetchCounts() {
      const [docs, lics, gst, rens, notifs, unread, audits, exp, recon, upcomingGst, ewbAlerts] = await Promise.all([
        supabase.from('documents').select('document_id', { count: 'exact', head: true }),
        supabase.from('licenses').select('license_id', { count: 'exact', head: true }),
        supabase.from('gst_compliance').select('gst_record_id', { count: 'exact', head: true }),
        supabase.from('renewals').select('renewal_id', { count: 'exact', head: true }),
        supabase.from('notifications').select('notification_id', { count: 'exact', head: true }),
        supabase
          .from('notifications')
          .select('notification_id', { count: 'exact', head: true })
          .eq('recipient_user_id', profile!.user_id)
          .is('read_at', null),
        supabase.from('audit_logs').select('log_id', { count: 'exact', head: true }),
        supabase.from('v_gst_exposure').select('exposure'),
        supabase
          .from('reconciliation_runs')
          .select('itc_at_risk')
          .order('created_at', { ascending: false })
          .limit(1),
        supabase
          .from('gst_compliance')
          .select('gst_record_id', { count: 'exact', head: true })
          .eq('filing_status', 'Pending'),
        supabase.rpc('app_check_eway_alerts', { p_warn_hours: 24 }),
      ]);

      if (!active) return;

      const firstErr = docs.error || lics.error || gst.error || rens.error || notifs.error;
      if (firstErr) {
        setError(firstErr.message);
      }

      const totalExp = ((exp.data ?? []) as Array<{ exposure: { total_exposure?: number } }>).reduce(
        (sum, row) => sum + Number(row.exposure?.total_exposure ?? 0),
        0
      );
      const latestItcRisk = Number((recon.data?.[0] as { itc_at_risk?: number } | undefined)?.itc_at_risk ?? 0);

      setCounts({
        documents: docs.count ?? 0,
        licenses: lics.count ?? 0,
        gst: gst.count ?? 0,
        renewals: rens.count ?? 0,
        notifications: notifs.count ?? 0,
        unreadNotifications: unread.count ?? 0,
        auditLogs: audits.error ? null : (audits.count ?? 0),
        estimatedExposure: Math.round(totalExp * 100) / 100,
        itcAtRisk: latestItcRisk,
        upcomingReturns: upcomingGst.count ?? 0,
        expiringEwbs: Array.isArray(ewbAlerts.data) ? ewbAlerts.data.length : 0,
      });
    }

    fetchCounts();
    return () => {
      active = false;
    };
  }, [profile]);

  return (
    <div className="page">
      <div className="page-header">
        <div>
          <h1>Dashboard</h1>
          <p className="muted">
            Role-filtered view for{' '}
            <strong>{profile?.role ?? '...'}</strong> in{' '}
            <strong>
              {organization?.organization_name ?? profile?.organization_id ?? '...'}
            </strong>
          </p>
        </div>
      </div>

      {error && <div className="alert-error">{error}</div>}

      <div className="stats-grid">
        <Link to="/documents" className="stat-card">
          <div className="stat-label">Visible Documents</div>
          <div className="stat-value">{counts ? counts.documents : '—'}</div>
        </Link>
        <Link to="/licenses" className="stat-card">
          <div className="stat-label">Visible Licenses</div>
          <div className="stat-value">{counts ? counts.licenses : '—'}</div>
        </Link>
        <Link to="/gst-records" className="stat-card">
          <div className="stat-label">GST Records</div>
          <div className="stat-value">{counts ? counts.gst : '—'}</div>
        </Link>
        <Link to="/renewals" className="stat-card">
          <div className="stat-label">Renewals</div>
          <div className="stat-value">{counts ? counts.renewals : '—'}</div>
        </Link>
        <Link to="/notifications" className="stat-card">
          <div className="stat-label">Notifications (Unread)</div>
          <div className="stat-value">
            {counts ? `${counts.notifications} (${counts.unreadNotifications})` : '—'}
          </div>
        </Link>
        <div className="stat-card">
          <div className="stat-label">Audit Logs Visible</div>
          <div className="stat-value">
            {counts ? (counts.auditLogs ?? 0) : '—'}
          </div>
        </div>
        <Link to="/gst-records" className="stat-card">
          <div className="stat-label">Overdue GST Exposure (Estimate)</div>
          <div className="stat-value">
            {counts ? `₹${counts.estimatedExposure.toLocaleString('en-IN')}` : '—'}
          </div>
        </Link>
        <Link to="/reconciliation" className="stat-card">
          <div className="stat-label">ITC at Risk (2B vs 3B)</div>
          <div className="stat-value">
            {counts ? `₹${counts.itcAtRisk.toLocaleString('en-IN')}` : '—'}
          </div>
        </Link>
        <Link to="/gst-records" className="stat-card">
          <div className="stat-label">Pending / Upcoming Returns</div>
          <div className="stat-value">{counts ? counts.upcomingReturns : '—'}</div>
        </Link>
        <Link to="/eway-bills" className="stat-card">
          <div className="stat-label">Expiring E-Way Bills (24h)</div>
          <div className="stat-value">{counts ? counts.expiringEwbs : '—'}</div>
        </Link>
      </div>

      <div className="two-col">
        <section className="card">
          <h2>Profile &amp; Organization</h2>
          {profile ? (
            <dl className="kv-list">
              <div><dt>User ID</dt><dd>{profile.user_id}</dd></div>
              <div><dt>Name</dt><dd>{profile.name}</dd></div>
              <div><dt>Role</dt><dd>{profile.role}</dd></div>
              <div><dt>Department</dt><dd>{profile.department}</dd></div>
              <div><dt>Authority Level</dt><dd>{profile.authority_level}</dd></div>
              <div><dt>Organization</dt><dd>{organization ? `${organization.organization_id} (${organization.organization_name})` : profile.organization_id}</dd></div>
              <div><dt>GSTIN</dt><dd>{organization?.gstin ?? '—'}</dd></div>
            </dl>
          ) : (
            <p className="muted">Loading profile...</p>
          )}
        </section>

        <section className="card">
          <h2>RBAC Baseline Permissions ({profile?.role ?? '—'})</h2>
          <p className="muted small">
            Combined with ABAC Deny/Allow rules in <code>app_is_allowed()</code>.
          </p>
          <div className="perm-grid">
            {permissions.map((p) => (
              <div
                key={p.action}
                className={`perm-pill ${p.allowed ? 'perm-allow' : 'perm-deny'}`}
              >
                <span>{p.action}</span>
                <strong>{p.allowed ? 'Allow' : 'Deny'}</strong>
              </div>
            ))}
          </div>
        </section>
      </div>
    </div>
  );
}

