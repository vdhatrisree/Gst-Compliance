import { useEffect, useState, type FormEvent } from 'react';
import { KeyRound, ShieldAlert, ShieldCheck } from 'lucide-react';
import { useAuth } from '../contexts/AuthContext';
import { supabase } from '../lib/supabase';

interface TotpFactor {
  id: string;
  friendly_name?: string;
  status: string;
}

export function MfaSettingsPage() {
  const { aal, refreshAal } = useAuth();
  const [factors, setFactors] = useState<TotpFactor[]>([]);
  const [qrCode, setQrCode] = useState<string | null>(null);
  const [secret, setSecret] = useState<string | null>(null);
  const [pendingFactorId, setPendingFactorId] = useState<string | null>(null);
  const [code, setCode] = useState('');
  const [statusMsg, setStatusMsg] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  async function loadFactors() {
    const { data, error: err } = await supabase.auth.mfa.listFactors();
    if (err) {
      setError(err.message);
      return;
    }
    setFactors((data?.totp as TotpFactor[]) ?? []);
  }

  useEffect(() => {
    loadFactors();
  }, []);

  async function handleEnroll() {
    setError(null);
    setStatusMsg(null);
    setBusy(true);
    const { data, error: err } = await supabase.auth.mfa.enroll({
      factorType: 'totp',
      friendlyName: 'GST Compliance Authenticator',
    });
    setBusy(false);

    if (err || !data) {
      setError(err?.message ?? 'Failed to start TOTP enrollment');
      return;
    }

    setPendingFactorId(data.id);
    setQrCode(data.totp.qr_code);
    setSecret(data.totp.secret);
  }

  async function handleVerify(e: FormEvent) {
    e.preventDefault();
    const targetFactorId =
      pendingFactorId ?? factors.find((f) => f.status === 'verified')?.id;

    if (!targetFactorId) {
      setError('Enroll a TOTP factor first.');
      return;
    }

    setError(null);
    setStatusMsg(null);
    setBusy(true);
    const { error: err } = await supabase.auth.mfa.challengeAndVerify({
      factorId: targetFactorId,
      code: code.trim(),
    });
    setBusy(false);

    if (err) {
      setError(err.message);
      return;
    }

    setCode('');
    setQrCode(null);
    setSecret(null);
    setPendingFactorId(null);
    await refreshAal();
    await loadFactors();
    setStatusMsg('MFA verified. Session assurance level is now aal2.');
  }

  const verifiedFactor = factors.find((f) => f.status === 'verified');

  return (
    <div className="page">
      <div className="page-header">
        <div>
          <h1>TOTP Multi-Factor Authentication</h1>
          <p className="muted">
            Confidential document downloads require <code>aal2</code> assurance.
          </p>
        </div>
        <span className={`badge ${aal === 'aal2' ? 'badge-public' : 'badge-internal'}`}>
          Current level: {aal}
        </span>
      </div>

      {error && <div className="alert-error">{error}</div>}
      {statusMsg && <div className="alert-success">{statusMsg}</div>}

      <div className="two-col">
        <section className="card">
          <h2>Authenticator Status</h2>
          <p className="muted small">
            {aal === 'aal2' ? (
              <span className="inline-status">
                <ShieldCheck size={16} /> Verified at aal2 — Confidential downloads enabled.
              </span>
            ) : (
              <span className="inline-status">
                <ShieldAlert size={16} /> Session is at aal1 — verify TOTP to unlock Confidential downloads.
              </span>
            )}
          </p>

          {!verifiedFactor && !qrCode && (
            <button
              type="button"
              className="btn-primary btn-inline"
              disabled={busy}
              onClick={handleEnroll}
            >
              <KeyRound size={16} />
              <span>{busy ? 'Starting...' : 'Enroll TOTP Authenticator'}</span>
            </button>
          )}

          {qrCode && (
            <div className="mfa-enroll-box">
              <p className="small">Scan this QR code in Google Authenticator / Authy:</p>
              <img src={qrCode} alt="TOTP QR Code" className="qr-img" />
              {secret && (
                <p className="small muted">
                  Manual secret: <code>{secret}</code>
                </p>
              )}
            </div>
          )}
        </section>

        {(qrCode || verifiedFactor) && (
          <section className="card">
            <h2>{qrCode ? 'Confirm Enrollment' : 'Step-Up to aal2'}</h2>
            <form onSubmit={handleVerify} className="mfa-form">
              <label className="field">
                <span>6-digit TOTP code</span>
                <input
                  type="text"
                  inputMode="numeric"
                  pattern="[0-9]{6}"
                  maxLength={6}
                  required
                  placeholder="123456"
                  value={code}
                  onChange={(e) => setCode(e.target.value)}
                />
              </label>
              <button type="submit" className="btn-primary" disabled={busy}>
                {busy ? 'Verifying...' : 'Verify Code'}
              </button>
            </form>
          </section>
        )}
      </div>
    </div>
  );
}

