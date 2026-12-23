import { useState, type ChangeEvent, type FormEvent } from 'react';
import { useNavigate } from 'react-router-dom';
import { Lock, Upload } from 'lucide-react';
import { useAuth } from '../contexts/AuthContext';
import { supabase } from '../lib/supabase';

const BUCKET = 'compliance-documents';

async function computeSha256Hex(bytes: ArrayBuffer): Promise<string> {
  const hashBuffer = await crypto.subtle.digest('SHA-256', bytes);
  return Array.from(new Uint8Array(hashBuffer))
    .map((b) => b.toString(16).padStart(2, '0'))
    .join('');
}

function bytesToBase64(bytes: Uint8Array): string {
  let binary = '';
  for (let i = 0; i < bytes.length; i++) {
    binary += String.fromCharCode(bytes[i]);
  }
  return btoa(binary);
}

function base64ToBytes(b64: string): Uint8Array {
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) {
    out[i] = bin.charCodeAt(i);
  }
  return out;
}

function makeDocumentId(): string {
  const ts = Date.now().toString(36).slice(-6).toUpperCase();
  const rnd = Math.random().toString(36).substring(2, 5).toUpperCase();
  return `D${ts}${rnd}`;
}

export function UploadDocumentPage() {
  const { profile, session } = useAuth();
  const navigate = useNavigate();

  const [file, setFile] = useState<File | null>(null);
  const [fileHash, setFileHash] = useState<string>('');
  const [hashing, setHashing] = useState(false);

  const [documentName, setDocumentName] = useState('');
  const [documentType, setDocumentType] = useState('GST Return');
  const [subtype, setSubtype] = useState('GSTR-3B');
  const [classification, setClassification] = useState('Internal');
  const [issueDate, setIssueDate] = useState(
    () => new Date().toISOString().slice(0, 10)
  );
  const [filingPeriod, setFilingPeriod] = useState('');
  const [expiryDate, setExpiryDate] = useState('');
  const [renewalRequired, setRenewalRequired] = useState(false);
  const [authority, setAuthority] = useState('GST Portal');
  const [status, setStatus] = useState('Active');
  const [encryptWithAbe, setEncryptWithAbe] = useState(true);

  const [submitting, setSubmitting] = useState(false);
  const [error, setError] = useState<string | null>(null);

  async function handleFileChange(e: ChangeEvent<HTMLInputElement>) {
    setError(null);
    const picked = e.target.files?.[0] ?? null;
    if (!picked) {
      setFile(null);
      setFileHash('');
      return;
    }

    if (
      picked.type !== 'application/pdf' &&
      !picked.name.toLowerCase().endsWith('.pdf')
    ) {
      setError('Only PDF files are allowed.');
      setFile(null);
      setFileHash('');
      return;
    }

    setFile(picked);
    if (!documentName) {
      setDocumentName(picked.name);
    }

    setHashing(true);
    try {
      const hex = await computeSha256Hex(await picked.arrayBuffer());
      setFileHash(hex);
    } catch {
      setError('Failed to compute SHA-256 hash in browser.');
    } finally {
      setHashing(false);
    }
  }

  async function handleSubmit(e: FormEvent) {
    e.preventDefault();
    if (!profile) return;
    if (!file || !fileHash) {
      setError('Please select a PDF file first.');
      return;
    }

    setError(null);
    setSubmitting(true);

    const documentId = makeDocumentId();
    const safeName = file.name.replace(/[^a-zA-Z0-9._-]/g, '_');

    let uploadBlob: Blob = file;
    let uploadContentType = 'application/pdf';
    let storagePath = `${profile.organization_id}/${documentId}/${safeName}`;
    let encryptionScheme: string | null = null;
    let wrappedDek: Record<string, unknown> | null = null;
    let policyExpr: string | null = null;
    let keyEpoch = 1;
    let ciphertextHash: string | null = null;
    let plaintextHash = fileHash;

    if (encryptWithAbe) {
      try {
        const rawBytes = new Uint8Array(await file.arrayBuffer());
        const res = await fetch('/abe-api/encrypt-pdf', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({
            pdf_b64: bytesToBase64(rawBytes),
            organization_id: profile.organization_id,
            document_type: documentType,
            classification,
          }),
        });
        if (!res.ok) {
          throw new Error(`ABE service HTTP ${res.status}`);
        }
        const enc = await res.json();
        const ctBytes = base64ToBytes(enc.ciphertext_b64);
        uploadBlob = new Blob([ctBytes as unknown as BlobPart], { type: 'application/octet-stream' });
        uploadContentType = 'application/octet-stream';
        storagePath = `${profile.organization_id}/${documentId}/${safeName}.enc`;
        encryptionScheme = enc.encryption_scheme;
        wrappedDek = enc.wrapped_dek;
        policyExpr = enc.policy_expr;
        keyEpoch = enc.key_epoch;
        plaintextHash = enc.plaintext_hash;
        ciphertextHash = enc.ciphertext_hash;
      } catch (err) {
        setSubmitting(false);
        setError(
          `CP-ABE encryption failed (ensure services/abe-service is running on :8000): ${
            err instanceof Error ? err.message : String(err)
          }`
        );
        return;
      }
    }

    // 1. Insert metadata row first (enforces documents INSERT RLS)
    const { error: insertErr } = await supabase.from('documents').insert({
      document_id: documentId,
      organization_id: profile.organization_id,
      document_name: documentName.trim() || file.name,
      document_type: documentType,
      subtype: subtype.trim(),
      issue_date: issueDate,
      filing_period: filingPeriod.trim() || null,
      expiry_date: expiryDate || null,
      renewal_required: renewalRequired,
      authority: authority.trim(),
      owner_user_id: profile.user_id,
      classification,
      status,
      storage_path: storagePath,
      file_hash: plaintextHash,
      file_size: uploadBlob.size,
      mime_type: uploadContentType,
      encryption_scheme: encryptionScheme,
      wrapped_dek: wrappedDek,
      policy_expr: policyExpr,
      key_epoch: keyEpoch,
      ciphertext_hash: ciphertextHash,
    });

    if (insertErr) {
      setSubmitting(false);
      setError(`Metadata insert blocked: ${insertErr.message}`);
      return;
    }

    // 2. Upload ciphertext (or PDF) to private Storage bucket
    const { error: uploadErr } = await supabase.storage
      .from(BUCKET)
      .upload(storagePath, uploadBlob, {
        contentType: uploadContentType,
        upsert: false,
      });

    if (uploadErr) {
      await supabase.from('documents').delete().eq('document_id', documentId);
      setSubmitting(false);
      setError(`Storage upload failed: ${uploadErr.message}`);
      return;
    }

    // 3. Best-effort GST field extraction into extraction_results (requires ai-service on :8001)
    if (documentType === 'GST Return' && session?.access_token) {
      try {
        const form = new FormData();
        form.append('file', file);
        const extRes = await fetch('/ai-api/extract-gst', {
          method: 'POST',
          headers: { Authorization: `Bearer ${session.access_token}` },
          body: form,
        });
        if (extRes.ok) {
          const ext = await extRes.json();
          const extId = `EXT${Date.now().toString(36).slice(-7).toUpperCase()}`;
          await supabase.from('extraction_results').insert({
            extraction_id: extId,
            document_id: documentId,
            organization_id: profile.organization_id,
            extracted_json: ext.extracted_json,
            confidence: ext.confidence ?? 0.5,
            validation_flags: ext.validation_flags ?? [],
            status: 'pending_review',
          });
        }
      } catch {
        // ai-service offline; user can run extraction manually on /extractions
      }
    }

    setSubmitting(false);
    navigate('/documents');
  }

  return (
    <div className="page">
      <div className="page-header">
        <div>
          <h1>Upload Compliance PDF</h1>
          <p className="muted">
            Computes SHA-256 in the browser and stores AES-256-GCM + CP-ABE ciphertext in{' '}
            <code>{BUCKET}</code>
          </p>
        </div>
      </div>

      {error && <div className="alert-error">{error}</div>}

      <form className="card upload-form" onSubmit={handleSubmit}>
        <label className="field">
          <span>PDF File (max 20 MB)</span>
          <input
            type="file"
            accept="application/pdf,.pdf"
            onChange={handleFileChange}
            required
          />
        </label>

        {file && (
          <div className="file-meta">
            <div>
              <strong>Size:</strong> {(file.size / 1024).toFixed(1)} KB ({file.size}{' '}
              bytes) · <strong>MIME:</strong> {file.type || 'application/pdf'}
            </div>
            <div>
              <strong>Plaintext SHA-256:</strong>{' '}
              {hashing ? 'Computing...' : <code>{fileHash}</code>}
            </div>
          </div>
        )}

        <label className="field checkbox-field">
          <input
            type="checkbox"
            checked={encryptWithAbe}
            onChange={(e) => setEncryptWithAbe(e.target.checked)}
          />
          <Lock size={15} />
          <span>Encrypt PDF with AES-256-GCM + CP-ABE (recommended)</span>
        </label>

        <div className="form-grid">
          <label className="field">
            <span>Document Name</span>
            <input
              type="text"
              required
              value={documentName}
              onChange={(e) => setDocumentName(e.target.value)}
            />
          </label>

          <label className="field">
            <span>Document Type</span>
            <select
              value={documentType}
              onChange={(e) => setDocumentType(e.target.value)}
            >
              <option value="GST Return">GST Return</option>
              <option value="GST Certificate">GST Certificate</option>
              <option value="License">License</option>
              <option value="Certificate">Certificate</option>
              <option value="Audit Evidence">Audit Evidence</option>
            </select>
          </label>

          <label className="field">
            <span>Subtype</span>
            <input
              type="text"
              required
              value={subtype}
              onChange={(e) => setSubtype(e.target.value)}
              placeholder="e.g. GSTR-3B, Trade License"
            />
          </label>

          <label className="field">
            <span>Classification</span>
            <select
              value={classification}
              onChange={(e) => setClassification(e.target.value)}
            >
              <option value="Public">Public</option>
              <option value="Internal">Internal</option>
              <option value="Confidential">Confidential</option>
            </select>
          </label>

          <label className="field">
            <span>Issue Date</span>
            <input
              type="date"
              required
              value={issueDate}
              onChange={(e) => setIssueDate(e.target.value)}
            />
          </label>

          <label className="field">
            <span>Filing Period (optional)</span>
            <input
              type="text"
              value={filingPeriod}
              onChange={(e) => setFilingPeriod(e.target.value)}
              placeholder="e.g. November 2026 or NA"
            />
          </label>

          <label className="field">
            <span>Expiry Date (optional)</span>
            <input
              type="date"
              value={expiryDate}
              onChange={(e) => setExpiryDate(e.target.value)}
            />
          </label>

          <label className="field">
            <span>Authority</span>
            <input
              type="text"
              required
              value={authority}
              onChange={(e) => setAuthority(e.target.value)}
            />
          </label>

          <label className="field">
            <span>Status</span>
            <select value={status} onChange={(e) => setStatus(e.target.value)}>
              <option value="Active">Active</option>
              <option value="Filed">Filed</option>
              <option value="Pending Review">Pending Review</option>
              <option value="Expired">Expired</option>
            </select>
          </label>

          <label className="field checkbox-field">
            <input
              type="checkbox"
              checked={renewalRequired}
              onChange={(e) => setRenewalRequired(e.target.checked)}
            />
            <span>Renewal Required</span>
          </label>
        </div>

        <div className="form-actions">
          <button
            type="submit"
            className="btn-primary btn-inline"
            disabled={submitting || hashing || !fileHash}
          >
            <Upload size={16} />
            <span>{submitting ? 'Encrypting & Uploading...' : 'Upload Document'}</span>
          </button>
        </div>
      </form>
    </div>
  );
}
