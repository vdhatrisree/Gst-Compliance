import { useState, type FormEvent } from 'react';
import { Bot, Send } from 'lucide-react';
import { useAuth } from '../contexts/AuthContext';

interface Citation {
  document_id: string;
  document_name: string;
  source_page: number | null;
}

export function AiAssistantPage() {
  const { session, profile } = useAuth();
  const [mode, setMode] = useState<'rag' | 'session'>('rag');
  const [question, setQuestion] = useState('');
  const [docId, setDocId] = useState('DTEST006');
  const [sessionText, setSessionText] = useState('');
  const [answer, setAnswer] = useState<string | null>(null);
  const [citations, setCitations] = useState<Citation[]>([]);
  const [qHash, setQHash] = useState<string | null>(null);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string | null>(null);

  async function handleAsk(e: FormEvent) {
    e.preventDefault();
    if (!question.trim()) return;
    setError(null);
    setAnswer(null);
    setCitations([]);
    setLoading(true);

    try {
      const token = session?.access_token ?? '';
      if (mode === 'rag') {
        const res = await fetch('/ai-api/rag/query', {
          method: 'POST',
          headers: {
            'Content-Type': 'application/json',
            Authorization: `Bearer ${token}`,
          },
          body: JSON.stringify({ question, top_k: 5, use_llm: true }),
        });
        const data = await res.json();
        if (!res.ok) throw new Error(data.detail ?? `AI service HTTP ${res.status}`);
        setAnswer(data.answer);
        setCitations(data.citations ?? []);
        setQHash(data.question_hash ?? null);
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
            Access-controlled RAG for <code>{profile?.role}</code> in{' '}
            <code>{profile?.organization_id}</code>
          </p>
        </div>
        <div className="header-actions">
          <button
            type="button"
            className={`btn-small ${mode === 'rag' ? '' : 'btn-outline'}`}
            onClick={() => setMode('rag')}
          >
            Indexed Docs (RAG)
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
          <span>Question</span>
          <input
            type="text"
            required
            placeholder="e.g. When does our Trade License expire?"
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
          <h2 className="inline-status">
            <Bot size={18} /> Answer
          </h2>
          <p style={{ whiteSpace: 'pre-wrap' }}>{answer}</p>
          {citations.length > 0 && (
            <div className="file-meta" style={{ marginTop: 10 }}>
              <strong>Citations:</strong>
              {citations.map((c) => (
                <div key={`${c.document_id}-${c.source_page}`}>
                  <code>{c.document_id}</code> · {c.document_name} (p.{c.source_page ?? '?'})
                </div>
              ))}
            </div>
          )}
          {qHash && (
            <p className="muted small" style={{ marginTop: 8 }}>
              Audited query hash: <code>{qHash.slice(0, 16)}...</code>
            </p>
          )}
        </section>
      )}
    </div>
  );
}
