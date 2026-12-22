import { useEffect, useState } from 'react';
import { Calendar, Truck } from 'lucide-react';
import { supabase } from '../lib/supabase';

interface EwayBillRow {
  eway_bill_id: string;
  ewb_number: string;
  from_state: string;
  to_state: string;
  consignment_value: number;
  distance_km: number;
  cargo_type: string;
  valid_until: string;
  vehicle_number: string | null;
  status: string;
}

export function EwayBillsPage() {
  const [rows, setRows] = useState<EwayBillRow[]>([]);
  const [view, setView] = useState<'table' | 'calendar'>('table');
  const [distance, setDistance] = useState(350);
  const [cargoType, setCargoType] = useState<'Normal' | 'Over-Dimensional'>('Normal');
  const [calcDays, setCalcDays] = useState<number>(2);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    supabase
      .from('eway_bills')
      .select('*')
      .order('valid_until', { ascending: true })
      .then(({ data, error: err }) => {
        if (err) setError(err.message);
        else setRows((data as EwayBillRow[]) ?? []);
      });
  }, []);

  async function runCalc(km: number, cargo: 'Normal' | 'Over-Dimensional') {
    setDistance(km);
    setCargoType(cargo);
    const { data } = await supabase.rpc('app_compute_eway_validity', {
      p_generated_at: new Date().toISOString(),
      p_distance_km: km,
      p_cargo_type: cargo,
    });
    if (data?.days_valid) {
      setCalcDays(data.days_valid);
    } else {
      const perDay = cargo === 'Over-Dimensional' ? 20 : 200;
      setCalcDays(Math.max(1, Math.ceil(km / perDay)));
    }
  }

  const byDate = rows.reduce<Record<string, EwayBillRow[]>>((acc, r) => {
    const day = r.valid_until.slice(0, 10);
    acc[day] = acc[day] || [];
    acc[day].push(r);
    return acc;
  }, {});

  return (
    <div className="page">
      <div className="page-header">
        <div>
          <h1>E-Way Bills</h1>
          <p className="muted">
            Track transit validity (200 km/day Normal, 20 km/day ODC) and expiry calendar.
          </p>
        </div>
        <div className="header-actions">
          <button
            type="button"
            className={`btn-small ${view === 'table' ? '' : 'btn-outline'} btn-inline`}
            onClick={() => setView('table')}
          >
            <Truck size={14} />
            <span>Table</span>
          </button>
          <button
            type="button"
            className={`btn-small ${view === 'calendar' ? '' : 'btn-outline'} btn-inline`}
            onClick={() => setView('calendar')}
          >
            <Calendar size={14} />
            <span>Calendar</span>
          </button>
        </div>
      </div>

      {error && <div className="alert-error">{error}</div>}

      <section className="card" style={{ marginBottom: 16 }}>
        <h2>Validity Quick Calculator</h2>
        <div className="header-actions">
          <label className="field" style={{ flexDirection: 'row', alignItems: 'center' }}>
            <span>Distance (km)</span>
            <input
              type="number"
              min={1}
              value={distance}
              onChange={(e) => runCalc(Number(e.target.value) || 1, cargoType)}
              style={{ width: 100 }}
            />
          </label>
          <label className="field" style={{ flexDirection: 'row', alignItems: 'center' }}>
            <span>Cargo</span>
            <select
              value={cargoType}
              onChange={(e) =>
                runCalc(distance, e.target.value as 'Normal' | 'Over-Dimensional')
              }
            >
              <option value="Normal">Normal (200 km/day)</option>
              <option value="Over-Dimensional">Over-Dimensional (20 km/day)</option>
            </select>
          </label>
          <span className="badge badge-public">
            Validity: {calcDays} day{calcDays > 1 ? 's' : ''} (ends 23:59:59)
          </span>
        </div>
      </section>

      {view === 'table' ? (
        <div className="table-wrap">
          <table>
            <thead>
              <tr>
                <th>EWB Number</th>
                <th>Route</th>
                <th>Value</th>
                <th>Distance</th>
                <th>Cargo</th>
                <th>Vehicle</th>
                <th>Valid Until</th>
                <th>Status</th>
              </tr>
            </thead>
            <tbody>
              {rows.map((r) => (
                <tr key={r.eway_bill_id}>
                  <td><code>{r.ewb_number}</code></td>
                  <td>{r.from_state} → {r.to_state}</td>
                  <td>₹{Number(r.consignment_value).toLocaleString('en-IN')}</td>
                  <td>{r.distance_km} km</td>
                  <td>{r.cargo_type}</td>
                  <td>{r.vehicle_number ?? '—'}</td>
                  <td>{new Date(r.valid_until).toLocaleString()}</td>
                  <td>{r.status}</td>
                </tr>
              ))}
              {rows.length === 0 && (
                <tr><td colSpan={8} className="empty-cell">No E-way bills recorded.</td></tr>
              )}
            </tbody>
          </table>
        </div>
      ) : (
        <div className="stats-grid">
          {Object.entries(byDate).map(([day, list]) => (
            <div key={day} className="card">
              <h2>{day}</h2>
              {list.map((item) => (
                <div key={item.eway_bill_id} className="small" style={{ marginBottom: 6 }}>
                  <code>{item.ewb_number}</code> · {item.distance_km} km ({item.status})
                </div>
              ))}
            </div>
          ))}
          {Object.keys(byDate).length === 0 && (
            <div className="card"><p className="muted">No upcoming E-way bill expiries.</p></div>
          )}
        </div>
      )}
    </div>
  );
}

