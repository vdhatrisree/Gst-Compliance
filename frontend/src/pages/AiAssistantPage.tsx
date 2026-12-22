import { useState, type FormEvent } from 'react';
import { AlertTriangle, Bot, ExternalLink, Send } from 'lucide-react';
import { useAuth } from '../contexts/AuthContext';
import { supabase } from '../lib/supabase';

interface Citation {
  document_id: string;
  document_name: string;
  source_page: number | null;
}

export function AiAssistantPage() {
  const { session, profile } = useAuth();
  const [mode, setMode] = useState<'assistant' | 'session'>('assistant');
  const [question, setQuestion] = useState('');
  const [docId, setDocId] = useState('DTEST006');
  const [sessionText, setSessionText] = useState('');
  const [answer, setAnswer] = useState<string | null>(null);
  const [citations, setCitations] = useState<Citation[]>([]);
  const [toolUsed, setToolUsed] = useState<string | null>(null);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string | null>(null);

  async function handlePreview(documentId: string) {
    setError(null);
    const { data: doc, error: docErr } = await supabase
      .from('documents')
      .select('storage_path')
      .eq('document_id', documentId)
      .maybeSingle<{ storage_path: string | null }>();

    if (docErr || !doc?.storage_path) {
      setError(`No stored PDF available to preview for ${documentId}.`);
      return;
    }

    const { data: signed, error: signErr } = await supabase.storage
      .from('compliance-documents')
      .createSignedUrl(doc.storage_path, 60);

    if (signErr || !signed?.signedUrl) {
      setError(signErr?.message ?? 'Could not create signed preview link.');
      return;
    }
    window.open(signed.signedUrl, '_blank', 'noopener,noreferrer');
  }

  async function handleAsk(e: FormEvent) {
    e.preventDefault();
    if (!question.trim()) return;
    setError(null);
    setAnswer(null);
    setCitations([]);
    setToolUsed(null);
    setLoading(true);

    try {
      const token = session?.access_token ?? '';
      if (mode === 'assistant') {
        const res = await fetch('/ai-api/assistant/chat', {
          method: 'POST',
          headers: {
            'Content-Type': 'application/json',
            Authorization: `Bearer ${token}`,
          },
          body: JSON.stringify({ question, use_llm: true }),
        });
        const data = await res.json();
        if (!res.ok) throw new Error(data.detail ?? `AI service HTTP ${res.status}`);
        setAnswer(data.answer);
        setCitations(data.citations ?? []);
        setToolUsed(data.tool_used ?? null);
      } else {
        const res = await fetch('/ai-api/session/analyze', {
          method: 'POST',
          headers: {
            'Content-Type': 'application/json',
            Authorization: `Bearer ${token}`,
          },
          body: JSON.stringify({
            document_id: docId,
            text: sessionText,
            question,
          }),
        });
        const data = await res.json();
        if (!res.ok) throw new Error(data.detail ?? `AI service HTTP ${res.status}`);
        setAnswer(data.answer);
      }
    } catch (err) {
      setError(
        `AI request failed (ensure services/ai-service is running on :8001): ${
          err instanceof Error ? err.message : String(err)
        }`
      );
    } finally {
      setLoading(false);
    }
  }

  return (
    <div className="page">
      <div className="page-header">
        <div>
          <h1>AI Compliance Assistant</h1>
          <p className="muted">
            Guardrailed tools &amp; RAG for <code>{profile?.role}</code> in{' '}
            <code>{profile?.organization_id}</code>
          </p>
        </div>
        <div className="header-actions">
          <button
            type="button"
            className={`btn-small ${mode === 'assistant' ? '' : 'btn-outline'}`}
            onClick={() => setMode('assistant')}
          >
            Tools &amp; RAG
          </button>
          <button
            type="button"
            className={`btn-small ${mode === 'session' ? '' : 'btn-outline'}`}
            onClick={() => setMode('session')}
          >
            Confidential On-Demand (In-Memory)
          </button>
        </div>
      </div>

      <div className="card" style={{ marginBottom: 14, background: '#fffbeb', borderColor: '#fde68a' }}>
        <span className="inline-status small">
          <AlertTriangle size={15} color="#b45309" />
          <strong>Notice:</strong> AI can make mistakes. Always verify due dates, tax totals, and citations against official records.
        </span>
      </div>

      {error && <div className="alert-error">{error}</div>}

      <form className="card upload-form" onSubmit={handleAsk}>
        {mode === 'session' && (
          <>
            <label className="field">
              <span>Document ID</span>
              <input
                type="text"
                value={docId}
                onChange={(e) => setDocId(e.target.value)}
                required
              />
            </label>
            <label className="field">
              <span>Decrypted Document Text (processed in memory only, never stored)</span>
              <textarea
                rows={4}
                value={sessionText}
                onChange={(e) => setSessionText(e.target.value)}
                required
                style={{ padding: 10, borderRadius: 8, border: '1px solid var(--border)' }}
              />
            </label>
          </>
        )}

        <label className="field">
          <span>Question (max 2,000 chars)</span>
          <input
            type="text"
            maxLength={2000}
            required
            placeholder="e.g. Show upcoming expiries, overdue filings, or tax totals"
            value={question}
            onChange={(e) => setQuestion(e.target.value)}
          />
        </label>

        <div className="form-actions">
          <button type="submit" className="btn-primary btn-inline" disabled={loading}>
            <Send size={15} />
            <span>{loading ? 'Thinking...' : 'Ask Assistant'}</span>
          </button>
        </div>
      </form>

      {answer && (
        <section className="card" style={{ marginTop: 16, maxWidth: 820 }}>
          <div className="page-header" style={{ marginBottom: 8 }}>
            <h2 className="inline-status">
              <Bot size={18} /> Answer
            </h2>
            {toolUsed && <span className="badge badge-public">Tool: {toolUsed}</span>}
          </div>
          <p style={{ whiteSpace: 'pre-wrap' }}>{answer}</p>
          {citations.length > 0 && (
            <div className="file-meta" style={{ marginTop: 10 }}>
              <strong>Citations &amp; Signed Previews:</strong>
              {citations.map((c) => (
                <div
                  key={`${c.document_id}-${c.source_page}`}
                  style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 10 }}
                >
                  <span>
                    <code>{c.document_id}</code> · {c.document_name} (p.{c.source_page ?? '?'})
                  </span>
                  <button
                    type="button"
                    className="btn-small btn-outline btn-inline"
                    onClick={() => handlePreview(c.document_id)}
                  >
                    <ExternalLink size={12} />
                    <span>Preview</span>
                  </button>
                </div>
              ))}
            </div>
          )}
        </section>
      )}
    </div>
  );
}
