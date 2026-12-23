import { createClient } from 'https://esm.sh/@supabase/supabase-js@2.49.1';

const ALLOWED_ROLES = new Set([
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
]);

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

function jsonResponse(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, 'Content-Type': 'application/json' },
  });
}

Deno.serve(async (req: Request) => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
  }
  if (req.method !== 'POST') {
    return jsonResponse({ error: 'Method not allowed' }, 405);
  }

  const supabaseUrl = Deno.env.get('SUPABASE_URL');
  const anonKey = Deno.env.get('SUPABASE_ANON_KEY');
  const serviceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  const authHeader = req.headers.get('Authorization');

  if (!supabaseUrl || !anonKey || !serviceRoleKey) {
    return jsonResponse({ error: 'Missing Supabase server environment variables' }, 500);
  }
  if (!authHeader) {
    return jsonResponse({ error: 'Missing Authorization header' }, 401);
  }

  // 1. Verify caller JWT and confirm caller is an active Admin in public.users
  const callerClient = createClient(supabaseUrl, anonKey, {
    global: { headers: { Authorization: authHeader } },
    auth: { persistSession: false },
  });

  const { data: authData, error: authErr } = await callerClient.auth.getUser();
  if (authErr || !authData.user) {
    return jsonResponse({ error: 'Invalid or expired session' }, 401);
  }

  const adminClient = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false },
  });

  const { data: callerProfile, error: profErr } = await adminClient
    .from('users')
    .select('user_id, organization_id, role, status')
    .eq('auth_user_id', authData.user.id)
    .maybeSingle();

  if (profErr || !callerProfile) {
    return jsonResponse({ error: 'Caller profile not found' }, 403);
  }
  if (callerProfile.role !== 'Admin' || callerProfile.status !== 'Active') {
    return jsonResponse({ error: 'Only an active Admin can create users' }, 403);
  }

  // 2. Validate request body
  const body = await req.json().catch(() => ({}));
  const name = String(body.name ?? '').trim();
  const email = String(body.email ?? '').trim().toLowerCase();
  const password = String(body.password ?? '');
  const role = String(body.role ?? 'Auditor').trim();
  const department = String(body.department ?? 'General').trim();
  const authorityLevel = Math.min(5, Math.max(1, Number(body.authority_level ?? 1) || 1));

  if (!name || !email) {
    return jsonResponse({ error: 'Name and email are required' }, 400);
  }
  if (password.length < 8) {
    return jsonResponse({ error: 'Password must be at least 8 characters' }, 400);
  }
  if (!ALLOWED_ROLES.has(role)) {
    return jsonResponse({ error: `Invalid role: ${role}` }, 400);
  }

  const userId =
    String(body.user_id ?? '').trim() ||
    `U${Date.now().toString(36).slice(-5).toUpperCase()}${Math.random()
      .toString(36)
      .substring(2, 5)
      .toUpperCase()}`;

  // 3. Create auth.users account; on_auth_user_created trigger will also create/link public.users
  const { data: createdAuth, error: createAuthErr } = await adminClient.auth.admin.createUser({
    email,
    password,
    email_confirm: true,
    user_metadata: {
      user_id: userId,
      name,
      organization_id: callerProfile.organization_id,
      department,
      role,
      authority_level: authorityLevel,
    },
  });

  if (createAuthErr || !createdAuth.user) {
    return jsonResponse(
      { error: createAuthErr?.message ?? 'Failed to create auth user' },
      400
    );
  }

  // 4. Ensure public.users row has exact Admin-chosen fields (idempotent upsert)
  const { data: userRow, error: upsertErr } = await adminClient
    .from('users')
    .upsert(
      {
        user_id: userId,
        name,
        organization_id: callerProfile.organization_id,
        department,
        role,
        email,
        status: 'Active',
        authority_level: authorityLevel,
        auth_user_id: createdAuth.user.id,
      },
      { onConflict: 'email' }
    )
    .select('*')
    .single();

  if (upsertErr) {
    return jsonResponse({ error: upsertErr.message }, 500);
  }

  return jsonResponse({ ok: true, user: userRow }, 201);
});

