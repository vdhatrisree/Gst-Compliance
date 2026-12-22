import { useState } from 'react';
import { Download, Play } from 'lucide-react';
import { supabase } from '../lib/supabase';

interface ReconRow {
  invoice_id: string;
  supplier_gstin: string;
  invoice_number: string;
  books_tax: number;
  gstr2b_tax: number | null;
  category: string;
  itc_at_risk: number;
  ims_warning: string;
}

const SAMPLE_BOOKS = `invoice_id,supplier_gstin,invoice_number,invoice_date,tax_period,total_tax,itc_claimed
BK1,29ABCDE1234F1ZW,INV/001,2026-09-02,September 2026,1800,1800
BK2,29ABCDE1234F1ZW,inv 0002,2026-09-05,September 2026,3600,3600
BK3,29ABCDE1234F1ZW,INV-003,2026-09-06,September 2026,5000,5000
BK4,29ABCDE1234F1ZW,INV-004,2026-09-08,September 2026,2000,2000`;

const SAMPLE_2B = JSON.stringify(
  [
    { entry_id: '2B1', supplier_gstin: '29ABCDE1234F1ZW', invoice_number: 'INV001', return_period: 'September 2026', total_tax: 1800, ims_action: 'NO_ACTION' },
    { entry_id: '2B2', supplier_gstin: '29ABCDE1234F1ZW', invoice_number: 'INV-2', return_period: 'September 2026', total_tax: 3600, ims_action: 'ACCEPTED' },
    { entry_id: '2B3', supplier_gstin: '29ABCDE1234F1ZW', invoice_number: 'INV-003', return_period: 'September 2026', total_tax: 4000, ims_action: 'NO_ACTION', ims_changed_after_draft: true },
  ],
  null,
  2
);

function normInv(s: string): string {
  return s.trim().toUpperCase().replace(/[^A-Z0-9]/g, '').replace(/(^|(?<=[A-Z]))0+(?=\d)/g, '');
}

export function ReconciliationPage() {
  const [booksCsv, setBooksCsv] = useState(SAMPLE_BOOKS);
  const [g2bJson, setG2bJson] = useState(SAMPLE_2B);
  const [claimed3b, setClaimed3b] = useState(12400);
  const [tolerance, setTolerance] = useState(1);
  const [rows, setRows] = useState<ReconRow[]>([]);
  const [itcAtRisk, setItcAtRisk] = useState<number | null>(null);
  const [error, setError] = useState<string | null>(null);

  async function runReconcile() {
    setError(null);
    try {
      const lines = booksCsv.trim().split(/\r?\n/);
      const headers = lines[0].split(',');
      const books = lines.slice(1).map((ln) => {
        const cols = ln.split(',');
        const obj: Record<string, string> = {};
        headers.forEach((h, i) => (obj[h.trim()] = (cols[i] ?? '').trim()));
        return obj;
      });

      const g2b = JSON.parse(g2bJson) as Array<Record<string, unknown>>;
      const g2bMap = new Map<string, Record<string, unknown>>();
      for (const e of g2b) {
        const k = `${String(e.supplier_gstin).toUpperCase()}|${normInv(String(e.invoice_number))}`;
        g2bMap.set(k, e);
      }

      const out: ReconRow[] = [];
      let eligible2b = 0;
      for (const e of g2b) {
        if (e.ims_action === 'ACCEPTED' || e.ims_action === 'NO_ACTION') {
          eligible2b += Number(e.total_tax ?? 0);
        }
      }

      for (const b of books) {
        const k = `${b.supplier_gstin.toUpperCase()}|${normInv(b.invoice_number)}`;
        const match = g2bMap.get(k);
        const bTax = Number(b.total_tax);
        if (!match) {
          out.push({
            invoice_id: b.invoice_id,
            supplier_gstin: b.supplier_gstin,
            invoice_number: b.invoice_number,
            books_tax: bTax,
            gstr2b_tax: null,
            category: 'in_books_only',
            itc_at_risk: bTax,
            ims_warning: '—',
          });
        } else {
          const eTax = Number(match.total_tax);
          const diff = Math.abs(bTax - eTax);
          const imsWarn = match.ims_changed_after_draft
            ? `Changed after 14th draft (${String(match.ims_action)})`
            : String(match.ims_action ?? 'NO_ACTION');
          out.push({
            invoice_id: b.invoice_id,
            supplier_gstin: b.supplier_gstin,
            invoice_number: b.invoice_number,
            books_tax: bTax,
            gstr2b_tax: eTax,
            category: diff > tolerance ? 'amount_mismatch' : 'matched',
            itc_at_risk: diff > tolerance ? Math.max(0, bTax - eTax) : 0,
            ims_warning: imsWarn,
          });
        }
      }

      const totalRisk = Math.max(0, Math.round((claimed3b - eligible2b) * 100) / 100);
      setRows(out);
      setItcAtRisk(totalRisk);

      const runId = `RUN${Date.now().toString(36).toUpperCase()}`;
      await supabase.rpc('app_log_reconciliation_run', {
        p_run_id: runId,
        p_itc_at_risk: totalRisk,
      });
    } catch (err) {
      setError(err instanceof Error ? err.message : String(err));
    }
  }

  function exportCsv() {
    const header = 'invoice_id,supplier_gstin,invoice_number,books_tax,gstr2b_tax,category,itc_at_risk,ims_warning';
    const body = rows.map(
      (r) => `${r.invoice_id},${r.supplier_gstin},${r.invoice_number},${r.books_tax},${r.gstr2b_tax ?? ''},${r.category},${r.itc_at_risk},"${r.ims_warning}"`
    );
    const blob = new Blob([[header, ...body].join('\n')], { type: 'text/csv' });
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = 'gstr2b_3b_reconciliation.csv';
    a.click();
  }

  return (
    <div className="page">
      <div className="page-header">
        <div>
          <h1>GSTR-2B &amp; 3B Reconciliation</h1>
          <p className="muted">
            Matches books against GSTR-2B (with IMS action checks) and computes ITC at risk.
          </p>
        </div>
        {itcAtRisk !== null && (
          <span className="badge badge-confidential">
            ITC at Risk: ₹{itcAtRisk.toLocaleString('en-IN')}
          </span>
        )}
      </div>

      {error && <div className="alert-error">{error}</div>}

      <div className="two-col" style={{ marginBottom: 16 }}>
        <section className="card">
          <h2>Purchase Register (CSV)</h2>
          <textarea
            rows={7}
            style={{ width: '100%', padding: 8, fontFamily: 'monospace', fontSize: 12 }}
            value={booksCsv}
            onChange={(e) => setBooksCsv(e.target.value)}
          />
        </section>
        <section className="card">
          <h2>GSTR-2B Entries (JSON)</h2>
          <textarea
            rows={7}
            style={{ width: '100%', padding: 8, fontFamily: 'monospace', fontSize: 12 }}
            value={g2bJson}
            onChange={(e) => setG2bJson(e.target.value)}
          />
        </section>
      </div>

      <div className="header-actions" style={{ marginBottom: 16 }}>
        <label className="field" style={{ flexDirection: 'row', alignItems: 'center' }}>
          <span>3B Claimed ITC (₹)</span>
          <input
            type="number"
            value={claimed3b}
            onChange={(e) => setClaimed3b(Number(e.target.value))}
            style={{ width: 130 }}
          />
        </label>
        <label className="field" style={{ flexDirection: 'row', alignItems: 'center' }}>
          <span>Tolerance (₹)</span>
          <input
            type="number"
            value={tolerance}
            onChange={(e) => setTolerance(Number(e.target.value))}
            style={{ width: 80 }}
          />
        </label>
        <button type="button" className="btn-primary btn-inline" onClick={runReconcile}>
          <Play size={15} />
          <span>Run Reconciliation</span>
        </button>
        {rows.length > 0 && (
          <button type="button" className="btn-small btn-outline btn-inline" onClick={exportCsv}>
            <Download size={14} />
            <span>Export CSV</span>
          </button>
        )}
      </div>

      {rows.length > 0 && (
        <div className="table-wrap">
          <table>
            <thead>
              <tr>
                <th>Invoice ID</th>
                <th>Supplier GSTIN</th>
                <th>Invoice No</th>
                <th>Books Tax</th>
                <th>2B Tax</th>
                <th>Category</th>
                <th>ITC at Risk</th>
                <th>IMS Status / Warning</th>
              </tr>
            </thead>
            <tbody>
              {rows.map((r) => (
                <tr key={r.invoice_id}>
                  <td><code>{r.invoice_id}</code></td>
                  <td><code>{r.supplier_gstin}</code></td>
                  <td>{r.invoice_number}</td>
                  <td>₹{r.books_tax}</td>
                  <td>{r.gstr2b_tax !== null ? `₹${r.gstr2b_tax}` : '—'}</td>
                  <td><code>{r.category}</code></td>
                  <td>₹{r.itc_at_risk}</td>
                  <td>{r.ims_warning}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}
