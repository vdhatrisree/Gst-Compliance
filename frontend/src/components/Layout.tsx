import { useEffect, useState } from 'react';
import { NavLink, Outlet } from 'react-router-dom';
import {
  Bell,
  Bot,
  FileCheck2,
  FileText,
  GitCompare,
  KeyRound,
  LayoutDashboard,
  LogOut,
  Receipt,
  RefreshCw,
  ShieldCheck,
  Truck,
  Upload,
  Users,
} from 'lucide-react';
import { useAuth } from '../contexts/AuthContext';
import { supabase } from '../lib/supabase';

export function Layout() {
  const { profile, organization, aal, profileError, signOut } = useAuth();
  const [unreadCount, setUnreadCount] = useState<number>(0);

  useEffect(() => {
    if (!profile) return;

    const refreshUnread = () => {
      supabase
        .from('notifications')
        .select('notification_id', { count: 'exact', head: true })
        .eq('recipient_user_id', profile.user_id)
        .is('read_at', null)
        .then(({ count }) => {
          setUnreadCount(count ?? 0);
        });
    };

    refreshUnread();

    const channel = supabase
      .channel(`notif-badge-${profile.user_id}`)
      .on(
        'postgres_changes',
        {
          event: '*',
          schema: 'public',
          table: 'notifications',
          filter: `recipient_user_id=eq.${profile.user_id}`,
        },
        refreshUnread
      )
      .subscribe();

    return () => {
      supabase.removeChannel(channel);
    };
  }, [profile]);

  return (
    <div className="app-shell">
      <aside className="sidebar">
        <div className="brand">
          <ShieldCheck size={22} />
          <div>
            <div className="brand-title">GST Compliance</div>
            <div className="brand-sub">
              {organization
                ? `${organization.organization_id} · ${organization.organization_name}`
                : profile?.organization_id ?? 'Workspace'}
            </div>
          </div>
        </div>

        <nav className="nav-list">
          <NavLink to="/" end className="nav-link">
            <LayoutDashboard size={18} />
            <span>Dashboard</span>
          </NavLink>
          <NavLink to="/documents" className="nav-link">
            <FileText size={18} />
            <span>Documents</span>
          </NavLink>
          <NavLink to="/upload" className="nav-link">
            <Upload size={18} />
            <span>Upload PDF</span>
          </NavLink>
          <NavLink to="/licenses" className="nav-link">
            <ShieldCheck size={18} />
            <span>Licenses</span>
          </NavLink>
          <NavLink to="/gst-records" className="nav-link">
            <Receipt size={18} />
            <span>GST Records</span>
          </NavLink>
          <NavLink to="/reconciliation" className="nav-link">
            <GitCompare size={18} />
            <span>2B/3B Reconcile</span>
          </NavLink>
          <NavLink to="/eway-bills" className="nav-link">
            <Truck size={18} />
            <span>E-Way Bills</span>
          </NavLink>
          <NavLink to="/extractions" className="nav-link">
            <FileCheck2 size={18} />
            <span>Review Extractions</span>
          </NavLink>
          <NavLink to="/assistant" className="nav-link">
            <Bot size={18} />
            <span>AI Assistant</span>
          </NavLink>
          <NavLink to="/renewals" className="nav-link">
            <RefreshCw size={18} />
            <span>Renewals</span>
          </NavLink>
          <NavLink to="/notifications" className="nav-link">
            <Bell size={18} />
            <span>Notifications</span>
            {unreadCount > 0 && <span className="nav-badge">{unreadCount}</span>}
          </NavLink>
          <NavLink to="/mfa" className="nav-link">
            <KeyRound size={18} />
            <span>MFA Security</span>
            <span className="nav-badge">{aal}</span>
          </NavLink>
          {profile?.role === 'Admin' && (
            <NavLink to="/admin/users" className="nav-link">
              <Users size={18} />
              <span>Admin Users</span>
            </NavLink>
          )}
        </nav>

        <div className="sidebar-footer">
          {profile && (
            <div className="user-card">
              <div className="user-name">{profile.name}</div>
              <div className="user-meta">
                {profile.user_id} · {profile.role}
              </div>
              <div className="user-meta">{profile.department} Dept</div>
            </div>
          )}
          <button type="button" className="btn-logout" onClick={signOut}>
            <LogOut size={16} />
            <span>Sign out</span>
          </button>
        </div>
      </aside>

      <main className="main-content">
        {profileError && (
          <div className="alert-error">Profile error: {profileError}</div>
        )}
        <Outlet />
      </main>
    </div>
  );
}

