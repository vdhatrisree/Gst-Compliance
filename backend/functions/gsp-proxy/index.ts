import { createClient } from 'https://esm.sh/@supabase/supabase-js@2.49.1';

type GspOp = 'verify_gstin' | 'fetch_gstr2b' | 'fetch_filing_status' | 'eway_bill_status';

const ALLOWED_OPS = new Set<GspOp>([
  'verify_gstin',
  'fetch_gstr2b',
  'fetch_filing_status',
  'eway_bill_status',
]);

async function fetchWithRetry(
  url: string,
  init: RequestInit,
  maxRetries = 3
): Promise<Response> {
  let delay = 400;
  for (let attempt = 0; attempt <= maxRetries; attempt++) {
    const res = await fetch(url, init);
    if (res.status !== 429 && res.status < 500) {
      return res;
    }
    if (attempt < maxRetries) {
      await new Promise((r) => setTimeout(r, delay));
      delay *= 2;
    }
  }
  return fetch(url, init);
}

Deno.serve(async (req: Request) => {
  if (req.method !== 'POST') {
    return new Response(JSON.stringify({ error: 'Method not allowed' }), {
      status: 405,
      headers: { 'Content-Type': 'application/json' },
    });
  }

  const supabaseUrl = Deno.env.get('SUPABASE_URL');
  const anonKey = Deno.env.get('SUPABASE_ANON_KEY');
  const authHeader = req.headers.get('Authorization');

  if (!supabaseUrl || !anonKey || !authHeader) {
    return new Response(JSON.stringify({ error: 'Unauthorized' }), {
      status: 401,
      headers: { 'Content-Type': 'application/json' },
    });
  }

  const body = await req.json().catch(() => ({}));
  const op = body.operation as GspOp;
  if (!ALLOWED_OPS.has(op)) {
    return new Response(
      JSON.stringify({ error: 'Unsupported or write operation blocked (read-only)' }),
      { status: 400, headers: { 'Content-Type': 'application/json' } }
    );
  }

  const requestId = crypto.randomUUID();
  const userClient = createClient(supabaseUrl, anonKey, {
    global: { headers: { Authorization: authHeader } },
    auth: { persistSession: false },
  });

  const gspBaseUrl = Deno.env.get('GSP_SANDBOX_URL');
  const gspApiKey = Deno.env.get('GSP_API_KEY');
  const gspToken = Deno.env.get('GSP_ACCESS_TOKEN');

  if (!gspBaseUrl || !gspApiKey) {
    // Offline mock fallback when sandbox secrets are not configured
    await userClient.rpc('app_log_gsp_call', {
      p_provider: 'mock',
      p_operation: op,
      p_request_id: requestId,
      p_decision: 'ALLOWED',
      p_reason: 'Offline mock fixture',
    });
    return new Response(
      JSON.stringify({ provider: 'mock', request_id: requestId, operation: op, data: {} }),
      { status: 200, headers: { 'Content-Type': 'application/json' } }
    );
  }

  const targetUrl = `${gspBaseUrl}/${op}`;
  const res = await fetchWithRetry(targetUrl, {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      'x-api-key': gspApiKey,
      ...(gspToken ? { Authorization: `Bearer ${gspToken}` } : {}),
      'x-request-id': requestId,
    },
    body: JSON.stringify(body.params ?? {}),
  });

  if (res.status === 401) {
    await userClient.rpc('app_log_gsp_call', {
      p_provider: 'quicko_sandbox',
      p_operation: op,
      p_request_id: requestId,
      p_decision: 'DENIED',
      p_reason: 'Portal token revoked or expired (HTTP 401)',
    });
    return new Response(
      JSON.stringify({
        error: 'GSP portal token was revoked or expired. Re-authenticate in GSP Settings.',
        token_revoked: true,
        request_id: requestId,
      }),
      { status: 401, headers: { 'Content-Type': 'application/json' } }
    );
  }

  const payload = await res.json().catch(() => ({}));
  await userClient.rpc('app_log_gsp_call', {
    p_provider: 'quicko_sandbox',
    p_operation: op,
    p_request_id: requestId,
    p_decision: res.ok ? 'ALLOWED' : 'DENIED',
    p_reason: `HTTP ${res.status}`,
  });

  return new Response(
    JSON.stringify({ provider: 'quicko_sandbox', request_id: requestId, data: payload }),
    { status: res.status, headers: { 'Content-Type': 'application/json' } }
  );
});

