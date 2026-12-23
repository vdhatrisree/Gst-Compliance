import {
  createContext,
  useContext,
  useEffect,
  useState,
  type ReactNode,
} from 'react';
import type { Session, User } from '@supabase/supabase-js';
import { supabase } from '../lib/supabase';
import type {
  Organization,
  RolePermission,
  UserProfile,
} from '../types/database';

interface AuthContextValue {
  session: Session | null;
  authUser: User | null;
  profile: UserProfile | null;
  organization: Organization | null;
  permissions: RolePermission[];
  loading: boolean;
  aal: 'aal1' | 'aal2';
  profileError: string | null;
  refreshAal: () => Promise<void>;
  signIn: (email: string, password: string) => Promise<{ error: string | null }>;
  signOut: () => Promise<void>;
}

const AuthContext = createContext<AuthContextValue | undefined>(undefined);

export function AuthProvider({ children }: { children: ReactNode }) {
  const [session, setSession] = useState<Session | null>(null);
  const [profile, setProfile] = useState<UserProfile | null>(null);
  const [organization, setOrganization] = useState<Organization | null>(null);
  const [permissions, setPermissions] = useState<RolePermission[]>([]);
  const [loading, setLoading] = useState(true);
  const [aal, setAal] = useState<'aal1' | 'aal2'>('aal1');
  const [profileError, setProfileError] = useState<string | null>(null);

  async function refreshAal() {
    const { data } = await supabase.auth.mfa.getAuthenticatorAssuranceLevel();
    setAal(data?.currentLevel === 'aal2' ? 'aal2' : 'aal1');
  }

  async function loadUserContext(user: User | null) {
    if (!user) {
      setProfile(null);
      setOrganization(null);
      setPermissions([]);
      setProfileError(null);
      return;
    }

    setProfileError(null);
    const { data: userRow, error: userErr } = await supabase
      .from('users')
      .select('*')
      .eq('auth_user_id', user.id)
      .maybeSingle<UserProfile>();

    if (userErr) {
      setProfileError(userErr.message);
      setProfile(null);
      return;
    }

    if (!userRow) {
      setProfileError(
        'No linked profile found in public.users for this login.'
      );
      setProfile(null);
      return;
    }

    setProfile(userRow);

    const [, orgRes, permRes] = await Promise.all([
      refreshAal(),
      supabase
        .from('organizations')
        .select('*')
        .eq('organization_id', userRow.organization_id)
        .maybeSingle<Organization>(),
      supabase
        .from('role_permissions')
        .select('*')
        .eq('role', userRow.role)
        .order('action'),
    ]);

    if (orgRes.data) setOrganization(orgRes.data);
    if (permRes.data) setPermissions(permRes.data as RolePermission[]);
  }

  useEffect(() => {
    let mounted = true;
    let initialDone = false;

    supabase.auth
      .getSession()
      .then(async ({ data }) => {
        if (!mounted) return;
        setSession(data.session);
        try {
          await loadUserContext(data.session?.user ?? null);
        } finally {
          initialDone = true;
          if (mounted) setLoading(false);
        }
      })
      .catch(() => {
        initialDone = true;
        if (mounted) setLoading(false);
      });

    const {
      data: { subscription },
    } = supabase.auth.onAuthStateChange(async (event, nextSession) => {
      if (event === 'INITIAL_SESSION' && !initialDone) return;
      setSession(nextSession);
      try {
        await loadUserContext(nextSession?.user ?? null);
      } finally {
        if (mounted) setLoading(false);
      }
    });

    return () => {
      mounted = false;
      subscription.unsubscribe();
    };
  }, []);

  async function signIn(email: string, password: string) {
    const { error } = await supabase.auth.signInWithPassword({
      email: email.trim(),
      password,
    });
    return { error: error ? error.message : null };
  }

  async function signOut() {
    await supabase.auth.signOut();
  }

  return (
    <AuthContext.Provider
      value={{
        session,
        authUser: session?.user ?? null,
        profile,
        organization,
        permissions,
        loading,
        aal,
        profileError,
        refreshAal,
        signIn,
        signOut,
      }}
    >
      {children}
    </AuthContext.Provider>
  );
}

export function useAuth() {
  const ctx = useContext(AuthContext);
  if (!ctx) {
    throw new Error('useAuth must be used inside AuthProvider');
  }
  return ctx;
}

