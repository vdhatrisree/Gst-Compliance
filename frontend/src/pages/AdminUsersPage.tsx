import { useEffect, useState, type FormEvent } from 'react';
import { ShieldAlert, UserPlus, Users } from 'lucide-react';
import { useAuth } from '../contexts/AuthContext';
import { supabase } from '../lib/supabase';
import type { UserProfile } from '../types/database';

const ROLES = [
  'Accountant',
  'Admin',
  'Auditor',
  'Compliance Officer',
  'Finance Manager',
  'HR Manager',
  'IT Administrator',
  'Legal Advisor',
  'Operations Head',
  'Tax Consultant',
];

const STATUSES = ['Active', 'Inactive', 'Suspended'];

export function AdminUsersPage() {
  const { profile } = useAuth();
  const [users, setUsers] = useState<UserProfile[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [statusMsg, setStatusMsg] = useState<string | null>(null);

  // Create-user form state
  const [name, setName] = useState('');
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [role, setRole] = useState('Accountant');
  const [department, setDepartment] = useState('Finance');
  const [authorityLevel, setAuthorityLevel] = useState(2);
  const [creating, setCreating] = useState(false);

  // Per-row edits
  const [savingId, setSavingId] = useState<string | null>(null);

  const isAdmin = profile?.role === 'Admin';

  async function loadUsers() {
    const { data, error: err } = await supabase
      .from('users')
      .select('*')
      .order('user_id');
    if (err) setError(err.message);
    else setUsers((data as UserProfile[]) ?? []);
    setLoading(false);
  }

  useEffect(() => {
    if (isAdmin) {
      loadUsers();
    } else {
      setLoading(false);
    }
  }, [isAdmin]);

  if (!isAdmin) {
    return (
      <div className="page">
        <div className="alert-error inline-status">
          <ShieldAlert size={16} />
          <span>Access denied: Only an organization Admin can manage users.</span>
        </div>
      </div>
    );
  }

  async function handleCreateUser(e: FormEvent) {
    e.preventDefault();
    setError(null);
    setStatusMsg(null);
    setCreating(true);

    const { data, error: fnErr } = await supabase.functions.invoke('admin-users', {
      body: {
        name: name.trim(),
        email: email.trim().toLowerCase(),
        password,
        role,
        department: department.trim() || 'General',
        authority_level: authorityLevel,
      },
    });

    setCreating(false);

    if (fnErr || data?.error) {
      setError(
        (data?.error as string | undefined) ??
          `${fnErr?.message ?? 'Failed to invoke admin-users Edge Function'}. Make sure backend/functions/admin-users is deployed to Supabase.`
      );
      return;
    }

    setName('');
    setEmail('');
    setPassword('');
    setStatusMsg(`Created login for ${data.user?.email ?? email} (${data.user?.role ?? role}).`);
    await loadUsers();
  }

  async function handleUpdateUser(
    u: UserProfile,
    patch: Partial<Pick<UserProfile, 'role' | 'department' | 'authority_level' | 'status'>>
  ) {
    setError(null);
    setStatusMsg(null);
    setSavingId(u.user_id);

    const { error: updErr } = await supabase
      .from('users')
      .update(patch)
      .eq('user_id', u.user_id);

    setSavingId(null);
    if (updErr) {
      setError(updErr.message);
      return;
    }

    setUsers((prev) =>
      prev.map((row) => (row.user_id === u.user_id ? { ...row, ...patch } : row))
    );
    setStatusMsg(`Updated ${u.user_id} (${u.name}).`);
  }

  return (
    <div className="page">
      <div className="page-header">
        <div>
          <h1>Admin · User &amp; Access Management</h1>
          <p className="muted">
            Create logins and manage roles/access for organization{' '}
            <code>{profile?.organization_id}</code>.
          </p>
        </div>
        <span className="badge badge-public inline-status">
          <Users size={13} /> {users.length} users
        </span>
      </div>

      {error && <div className="alert-error">{error}</div>}
      {statusMsg && <div className="alert-success">{statusMsg}</div>}

      <section className="card" style={{ marginBottom: 20 }}>
        <h2 className="inline-status" style={{ marginBottom: 12 }}>
          <UserPlus size={18} /> Create New User Login
        </h2>
        <form onSubmit={handleCreateUser} className="upload-form" style={{ maxWidth: '100%' }}>
          <div className="form-grid">
            <label className="field">
              <span>Full Name</span>
              <input
                type="text"
                required
                placeholder="e.g. Priya Sharma"
                value={name}
                onChange={(e) => setName(e.target.value)}
              />
            </label>

            <label className="field">
              <span>Email</span>
              <input
                type="email"
                required
                placeholder="priya@company.com"
                value={email}
                onChange={(e) => setEmail(e.target.value)}
              />
            </label>

            <label className="field">
              <span>Temporary Password (min 8 chars)</span>
              <input
                type="password"
                required
                minLength={8}
                placeholder="••••••••"
                value={password}
                onChange={(e) => setPassword(e.target.value)}
              />
            </label>

            <label className="field">
              <span>Role</span>
              <select value={role} onChange={(e) => setRole(e.target.value)}>
                {ROLES.map((r) => (
                  <option key={r} value={r}>
                    {r}
                  </option>
                ))}
              </select>
            </label>

            <label className="field">
              <span>Department</span>
              <input
                type="text"
                required
                value={department}
                onChange={(e) => setDepartment(e.target.value)}
              />
            </label>

            <label className="field">
              <span>Authority Level (1–5)</span>
              <select
                value={authorityLevel}
                onChange={(e) => setAuthorityLevel(Number(e.target.value))}
              >
                {[1, 2, 3, 4, 5].map((lvl) => (
                  <option key={lvl} value={lvl}>
                    Level {lvl}
                  </option>
                ))}
              </select>
            </label>
          </div>

          <div className="form-actions">
            <button type="submit" className="btn-primary btn-inline" disabled={creating}>
              <UserPlus size={16} />
              <span>{creating ? 'Creating Login...' : 'Create User Login'}</span>
            </button>
          </div>
        </form>
      </section>

      {loading ? (
        <p className="muted">Loading organization users...</p>
      ) : (
        <div className="table-wrap">
          <table>
            <thead>
              <tr>
                <th>User ID</th>
                <th>Name</th>
                <th>Email</th>
                <th>Role</th>
                <th>Department</th>
                <th>Authority</th>
                <th>Status</th>
                <th>Auth Linked</th>
              </tr>
            </thead>
            <tbody>
              {users.map((u) => (
                <tr key={u.user_id}>
                  <td><code>{u.user_id}</code></td>
                  <td>{u.name}</td>
                  <td>{u.email}</td>
                  <td>
                    <select
                      value={u.role}
                      disabled={savingId === u.user_id}
                      onChange={(e) => handleUpdateUser(u, { role: e.target.value })}
                    >
                      {ROLES.map((r) => (
                        <option key={r} value={r}>
                          {r}
                        </option>
                      ))}
                    </select>
                  </td>
                  <td>{u.department}</td>
                  <td>
                    <select
                      value={u.authority_level}
                      disabled={savingId === u.user_id}
                      onChange={(e) =>
                        handleUpdateUser(u, { authority_level: Number(e.target.value) })
                      }
                    >
                      {[1, 2, 3, 4, 5].map((lvl) => (
                        <option key={lvl} value={lvl}>
                          {lvl}
                        </option>
                      ))}
                    </select>
                  </td>
                  <td>
                    <select
                      value={u.status}
                      disabled={savingId === u.user_id}
                      onChange={(e) => handleUpdateUser(u, { status: e.target.value })}
                    >
                      {STATUSES.map((s) => (
                        <option key={s} value={s}>
                          {s}
                        </option>
                      ))}
                    </select>
                  </td>
                  <td>
                    <span className={`badge ${u.auth_user_id ? 'badge-public' : 'badge-internal'}`}>
                      {u.auth_user_id ? 'Linked' : 'No Login'}
                    </span>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}

