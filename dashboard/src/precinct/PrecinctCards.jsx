import { useState } from 'react';
import { X, AlertTriangle, FileCode2, ExternalLink } from 'lucide-react';
import { STATE_META, ROOMS } from './layout.js';
import { formatCountdown } from './EffectsLayer.jsx';

const fmtTime = iso => {
  if (!iso) return '—';
  const d = new Date(iso);
  if (!Number.isFinite(d.getTime())) return '—';
  return d.toLocaleTimeString('en-GB', { timeZone: 'Asia/Kolkata', hour: '2-digit', minute: '2-digit', second: '2-digit' });
};

const fmtDur = (iso, nowMs = Date.now()) => {
  if (!iso) return null;
  const ms = nowMs - Date.parse(iso);
  if (!Number.isFinite(ms) || ms < 0) return null;
  const s = Math.round(ms / 1000);
  if (s < 60) return `${s}s`;
  const m = Math.floor(s / 60);
  if (m < 60) return `${m}m ${s % 60}s`;
  return `${Math.floor(m / 60)}h ${m % 60}m`;
};

function DiffLines({ diff }) {
  if (!diff) return null;
  const lines = diff.split('\n').slice(0, 180);
  return (
    <div className="pc-diff-box">
      {lines.map((l, i) => {
        const cls = l.startsWith('@@')
          ? 'hunk'
          : l.startsWith('+') && !l.startsWith('+++')
            ? 'ins'
            : l.startsWith('-') && !l.startsWith('---')
              ? 'rem'
              : 'ctx';
        return <div key={i} className={cls}>{l || ' '}</div>;
      })}
    </div>
  );
}

export function ActorCard({ actor, station, live, events, nowMs, onClose }) {
  const [showDiff, setShowDiff] = useState(false);
  const isCoder = actor.id === 'mimo' || actor.id === 'helium';
  const liveMatches =
    (actor.id === 'mimo' && live?.model && !/helium|hydrogen|agy|claude/i.test(live.model)) ||
    (actor.id === 'helium' && live?.model && /helium|hydrogen|agy/i.test(live.model)) ||
    (actor.id === 'claude' && live?.model && /claude/i.test(live.model));

  const recentSteps = liveMatches ? (live?.steps || []).slice(-12).reverse() : [];
  const files = liveMatches ? (live?.files || []) : [];
  const stEvents = (events || []).filter(e => e.station === actor.station).slice(-6).reverse();
  const timeOnTask = fmtDur(actor.since, nowMs || Date.now());
  const countdown = formatCountdown(actor.pausedUntil, nowMs || Date.now());

  return (
    <div className="pc-card">
      <h3>
        <span>{actor.name}</span>
        <span className="badge" style={{ fontSize: 10.5 }}>{actor.mood}</span>
        <button className="icon-btn right" onClick={onClose} aria-label="Close inspector"><X size={14} /></button>
      </h3>
      <dl className="pc-kv">
        <dt>Role</dt><dd>{actor.role}</dd>
        <dt>Station</dt><dd>{station?.name || actor.station}</dd>
        {actor.task && <><dt>Task</dt><dd className="mono">{actor.task}</dd></>}
        {timeOnTask && <><dt>Since</dt><dd>{timeOnTask} ago ({fmtTime(actor.since)} IST)</dd></>}
        {actor.pausedUntil && (
          <>
            <dt>Paused</dt>
            <dd>
              until {fmtTime(actor.pausedUntil)} IST
              {countdown && <span className="badge warn" style={{ marginLeft: 6, fontSize: 10 }}>{countdown} left</span>}
            </dd>
          </>
        )}
      </dl>

      {isCoder && liveMatches && files.length > 0 && (
        <div>
          <div style={{ fontWeight: 600, fontSize: 11.5, display: 'flex', alignItems: 'center', gap: 5 }}>
            <FileCode2 size={13} aria-hidden="true" /> Files touched ({files.length})
          </div>
          <ul className="pc-list">
            {files.slice(0, 8).map(f => (
              <li key={f.path} style={{ display: 'flex', justifyContent: 'space-between', gap: 6 }}>
                <span className="mono" style={{ overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }} title={f.path}>{f.path}</span>
                <span style={{ whiteSpace: 'nowrap', fontVariantNumeric: 'tabular-nums' }}>
                  <span style={{ color: 'var(--good)' }}>+{f.add}</span>{' '}
                  <span style={{ color: 'var(--bad)' }}>−{f.del}</span>
                </span>
              </li>
            ))}
          </ul>
          {live?.diff && (
            <>
              <button className="pc-diff-toggle" onClick={() => setShowDiff(v => !v)}>
                {showDiff ? 'Hide diff' : 'Show live diff'}
              </button>
              {showDiff && <DiffLines diff={live.diff} />}
            </>
          )}
        </div>
      )}

      {recentSteps.length > 0 ? (
        <div style={{ marginTop: 8 }}>
          <div style={{ fontWeight: 600, fontSize: 11.5 }}>Last steps</div>
          <ul className="pc-list">
            {recentSteps.slice(0, 8).map((s, i) => (
              <li key={i} className={s.error ? 'err' : ''}>
                {s.error && <AlertTriangle size={11} style={{ marginRight: 4, verticalAlign: '-1px' }} />}
                <b>{s.name || s.kind}</b>{' '}
                <span>{String(s.text || '').slice(0, 120)}</span>
                {s.error && s.output && (
                  <pre className="pc-step-err">{String(s.output).slice(0, 220)}</pre>
                )}
              </li>
            ))}
          </ul>
        </div>
      ) : stEvents.length > 0 ? (
        <div style={{ marginTop: 8 }}>
          <div style={{ fontWeight: 600, fontSize: 11.5 }}>Recent station events</div>
          <ul className="pc-list">
            {stEvents.map((e, i) => (
              <li key={i}>
                <span className="ts">{fmtTime(e.at)}</span>
                {e.text.slice(0, 130)}
              </li>
            ))}
          </ul>
        </div>
      ) : (
        <p className="pc-card-sub" style={{ marginTop: 6 }}>No recent steps recorded for this officer.</p>
      )}
    </div>
  );
}

export function StationCard({ station, events, onClose }) {
  const meta = STATE_META[station.state] || STATE_META.idle;
  const roomName = ROOMS[station.room]?.name || station.room;
  const stEvents = (events || []).filter(e => e.station === station.id).slice(-10).reverse();
  const countEntries = Object.entries(station.counts || {}).filter(([, v]) => v !== null && v !== undefined && v !== '');

  return (
    <div className="pc-card">
      <h3>
        <span>{station.num}. {station.name}</span>
        <span className={`badge ${meta.tone === 'neutral' ? '' : meta.tone}`} style={{ fontSize: 10.5 }}>{meta.label}</span>
        <button className="icon-btn right" onClick={onClose} aria-label="Close station card"><X size={14} /></button>
      </h3>
      <dl className="pc-kv">
        <dt>Room</dt><dd>{roomName}</dd>
        <dt>Status</dt><dd>{station.detail}</dd>
        {station.since && <><dt>Updated</dt><dd>{fmtTime(station.since)} IST</dd></>}
      </dl>

      {countEntries.length > 0 && (
        <div className="pc-counts">
          {countEntries.map(([k, v]) => (
            <span key={k} className="pc-count-pill">
              <b>{String(v)}</b> {k}
            </span>
          ))}
        </div>
      )}

      {station.id === 'briefing' && station.items?.length > 0 && (
        <ul className="pc-list">
          {station.items.map(f => <li key={f} className="mono">{f}</li>)}
        </ul>
      )}

      {station.id === 'triage' && station.items?.length > 0 && (
        <ul className="pc-list">
          {station.items.map((x, i) => (
            <li key={i} className="mono">{x.repo}#{x.issue} <span style={{ color: 'var(--info)' }}>[{x.score}]</span></li>
          ))}
        </ul>
      )}

      {station.id === 'evidence' && station.items?.length > 0 && (
        <div style={{ marginTop: 6 }}>
          <div style={{ fontWeight: 600, fontSize: 11.5 }}>Held (declined / gate-rejected)</div>
          <ul className="pc-list">
            {station.items.map((x, i) => (
              <li key={i}>
                <span className="mono">{x.repo}#{x.issue}</span>{' '}
                <span style={{ color: 'var(--ink-2)' }}>· {x.reason}</span>
              </li>
            ))}
          </ul>
        </div>
      )}

      <div style={{ marginTop: 8, fontWeight: 600, fontSize: 11.5 }}>Recent events</div>
      {stEvents.length ? (
        <ul className="pc-list">
          {stEvents.map((e, i) => (
            <li key={i} className={e.type === 'error' ? 'err' : ''}>
              <span className="ts">{fmtTime(e.at)}</span>
              {e.url ? (
                <a href={e.url} target="_blank" rel="noreferrer">
                  {e.text.slice(0, 120)} <ExternalLink size={10} style={{ verticalAlign: '-1px' }} />
                </a>
              ) : (
                <span>{e.text.slice(0, 140)}</span>
              )}
            </li>
          ))}
        </ul>
      ) : (
        <p className="pc-card-sub" style={{ marginTop: 4 }}>No recent events logged for this station.</p>
      )}
    </div>
  );
}
