import { createClient } from 'https://esm.sh/@supabase/supabase-js@2.49.1';

interface NotificationRecord {
  notification_id: string;
  renewal_id: string;
  recipient_user_id: string;
  alert_type: string;
  channel: string;
  status: string;
  escalation_level: number;
  retry_count: number;
  max_retries: number;
}

interface RecipientRow {
  user_id: string;
  email: string;
  name: string;
}

function nextRetryIso(nextRetryCount: number): string {
  // Exponential backoff: 15m, 30m, 60m
  const minutes = 15 * Math.pow(2, Math.max(0, nextRetryCount - 1));
  return new Date(Date.now() + minutes * 60_000).toISOString();
}

async function sendResendEmail(
  apiKey: string,
  fromEmail: string,
  toEmail: string,
  subject: string,
  text: string
): Promise<{ id?: string; error?: string }> {
  const res = await fetch('https://api.resend.com/emails', {
    method: 'POST',
    headers: {
      Authorization: `Bearer ${apiKey}`,
      'Content-Type': 'application/json',
    },
    body: JSON.stringify({
      from: fromEmail,
      to: [toEmail],
      subject,
      text,
    }),
  });

  const body = await res.json().catch(() => ({}));
  if (!res.ok) {
    return { error: body?.message ?? `Resend HTTP ${res.status}` };
  }
  return { id: body?.id };
}

Deno.serve(async (req: Request) => {
  if (req.method !== 'POST' && req.method !== 'GET') {
    return new Response(JSON.stringify({ error: 'Method not allowed' }), {
      status: 405,
      headers: { 'Content-Type': 'application/json' },
    });
  }

  const supabaseUrl = Deno.env.get('SUPABASE_URL');
  const serviceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');

  if (!supabaseUrl || !serviceRoleKey) {
    return new Response(
      JSON.stringify({ error: 'Missing SUPABASE_URL or SUPABASE_SERVICE_ROLE_KEY' }),
      { status: 500, headers: { 'Content-Type': 'application/json' } }
    );
  }

  const authHeader = req.headers.get('Authorization') ?? '';
  const cronSecret = Deno.env.get('CRON_SECRET');
  const isAuthorized =
    authHeader === `Bearer ${serviceRoleKey}` ||
    (cronSecret && req.headers.get('x-cron-secret') === cronSecret);

  if (!isAuthorized) {
    return new Response(JSON.stringify({ error: 'Unauthorized' }), {
      status: 401,
      headers: { 'Content-Type': 'application/json' },
    });
  }

  const supabase = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false },
  });

  const nowIso = new Date().toISOString();
  const { data: pending, error: fetchErr } = await supabase
    .from('notifications')
    .select(
      'notification_id, renewal_id, recipient_user_id, alert_type, channel, status, escalation_level, retry_count, max_retries'
    )
    .or(
      `status.eq.Pending,and(status.eq.Failed,next_retry_at.is.null),and(status.eq.Failed,next_retry_at.lte.${nowIso})`
    )
    .order('generated_at', { ascending: true })
    .limit(50);

  if (fetchErr) {
    return new Response(JSON.stringify({ ok: false, error: fetchErr.message }), {
      status: 500,
      headers: { 'Content-Type': 'application/json' },
    });
  }

  const rows = ((pending ?? []) as NotificationRecord[]).filter(
    (n) => n.status === 'Pending' || n.retry_count < n.max_retries
  );

  const userIds = [...new Set(rows.map((r) => r.recipient_user_id))];
  const recipientMap = new Map<string, RecipientRow>();

  if (userIds.length > 0) {
    const { data: users } = await supabase
      .from('users')
      .select('user_id, email, name')
      .in('user_id', userIds);

    for (const u of (users ?? []) as RecipientRow[]) {
      recipientMap.set(u.user_id, u);
    }
  }

  const resendApiKey = Deno.env.get('RESEND_API_KEY');
  const fromEmail =
    Deno.env.get('NOTIFICATION_FROM_EMAIL') ?? 'compliance@example.com';

  let sent = 0;
  let delivered = 0;
  let failed = 0;

  for (const n of rows) {
    if (n.channel === 'In-app') {
      await supabase
        .from('notifications')
        .update({
          status: 'Delivered',
          sent_at: nowIso,
          last_error: null,
          next_retry_at: null,
        })
        .eq('notification_id', n.notification_id);
      delivered++;
      continue;
    }

    if (n.channel === 'SMS') {
      const nextCount = n.retry_count + 1;
      await supabase
        .from('notifications')
        .update({
          status: 'Failed',
          retry_count: nextCount,
          last_error: 'SMS provider not yet configured',
          next_retry_at: nextCount < n.max_retries ? nextRetryIso(nextCount) : null,
        })
        .eq('notification_id', n.notification_id);
      failed++;
      continue;
    }

    // Email or Email + In-app
    const recipient = recipientMap.get(n.recipient_user_id);
    if (!recipient?.email || !resendApiKey) {
      const nextCount = n.retry_count + 1;
      const errMsg = !recipient?.email
        ? `No email found for user ${n.recipient_user_id}`
        : 'RESEND_API_KEY not configured';
      await supabase
        .from('notifications')
        .update({
          status: 'Failed',
          retry_count: nextCount,
          last_error: errMsg,
          next_retry_at: nextCount < n.max_retries ? nextRetryIso(nextCount) : null,
        })
        .eq('notification_id', n.notification_id);
      failed++;
      continue;
    }

    const subject = `[GST Compliance] ${n.alert_type} (Level ${n.escalation_level})`;
    const text = `Hello ${recipient.name},\n\nYou have a ${n.alert_type} for renewal ${n.renewal_id} (Escalation Level ${n.escalation_level}).\nPlease sign in to review and take action.\n`;

    const result = await sendResendEmail(
      resendApiKey,
      fromEmail,
      recipient.email,
      subject,
      text
    );

    if (result.error) {
      const nextCount = n.retry_count + 1;
      await supabase
        .from('notifications')
        .update({
          status: 'Failed',
          retry_count: nextCount,
          last_error: result.error,
          next_retry_at: nextCount < n.max_retries ? nextRetryIso(nextCount) : null,
        })
        .eq('notification_id', n.notification_id);
      failed++;
    } else {
      await supabase
        .from('notifications')
        .update({
          status: 'Sent',
          sent_at: nowIso,
          provider_message_id: result.id ?? null,
          last_error: null,
          next_retry_at: null,
        })
        .eq('notification_id', n.notification_id);
      sent++;
    }
  }

  return new Response(
    JSON.stringify({
      ok: true,
      processed: rows.length,
      sent,
      delivered,
      failed,
    }),
    { status: 200, headers: { 'Content-Type': 'application/json' } }
  );
});

