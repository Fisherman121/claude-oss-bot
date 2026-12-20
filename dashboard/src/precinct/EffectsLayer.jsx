// EffectsLayer.jsx — Incident mode, event bursts, paper packet transfer, and countdown helpers.
// Incident visuals adapted from Claude Office IncidentLayer.tsx & incident.css (MIT).

import { useEffect, useRef, useState } from 'react';

const LAST_INCIDENT_KEY = 'precinct-7777-last-incident';
const FIRST_SEEN_KEY = 'precinct-7777-first-seen';

export function formatCountdown(iso, nowMs) {
  if (!iso) return null;
  const target = Date.parse(iso);
  if (!Number.isFinite(target)) return null;
  const diff = target - nowMs;
  if (diff <= 0) return '0s';
  const s = Math.ceil(diff / 1000);
  if (s < 60) return `${s}s`;
  const m = Math.floor(s / 60);
  const remS = s % 60;
  if (m < 60) return `${m}m ${String(remS).padStart(2, '0')}s`;
  const h = Math.floor(m / 60);
  const remM = m % 60;
  return `${h}h ${String(remM).padStart(2, '0')}m`;
}

export function getDaysSinceIncident(nowMs = Date.now()) {
  try {
    const saved = localStorage.getItem(LAST_INCIDENT_KEY);
    if (saved && Number.isFinite(Number(saved))) {
      return Math.max(0, Math.floor((nowMs - Number(saved)) / 86_400_000));
    }
    const first = localStorage.getItem(FIRST_SEEN_KEY);
    if (first && Number.isFinite(Number(first))) {
      return Math.max(0, Math.floor((nowMs - Number(first)) / 86_400_000));
    }
    localStorage.setItem(FIRST_SEEN_KEY, String(nowMs));
  } catch { /* ignore storage errors */ }
  return 0;
}

const DOOR_BEACON = {
  'office-day':       { x: 68.7, y: 20.5 },
  'meeting-room-day': { x: 69.0, y: 20.5 },
  'corridor-day':     { x: 63.2, y: 22.0 },
  'lunch-room-day':   { x: 69.2, y: 20.2 },
  'server-room-day':  { x: 69.3, y: 22.5 },
};

const INCIDENT_PROPS_BY_ROLE = {
  Owner: '/office/sprites/incident/props/megaphone.webp',
  Reviewer: '/office/sprites/incident/props/stopwatch.webp',
  'Local coder': '/office/sprites/incident/props/extinguisher.webp',
  'Cloud coder': '/office/sprites/incident/props/pager.webp',
  Planner: '/office/sprites/incident/props/magnifier.webp',
  Discovery: '/office/sprites/incident/props/magnifier.webp',
  Vetting: '/office/sprites/incident/props/canary.webp',
  'Setup & Forensics': '/office/sprites/incident/props/extinguisher.webp',
};

export function incidentPropForRole(role) {
  return INCIDENT_PROPS_BY_ROLE[role] || null;
}

export function IncidentOverlay({ roomId, active, run, onSelectStation }) {
  const prevActiveRef = useRef(active);
  const [alarmKey, setAlarmKey] = useState(0);
  const [days, setDays] = useState(() => getDaysSinceIncident());

  useEffect(() => {
    const prev = prevActiveRef.current;
    if (!prev && active) {
      setAlarmKey(k => k + 1);
    } else if (prev && !active) {
      try {
        localStorage.setItem(LAST_INCIDENT_KEY, String(Date.now()));
      } catch { /* ignore */ }
      setDays(0);
    }
    prevActiveRef.current = active;
  }, [active]);

  const beacon = DOOR_BEACON[roomId] || DOOR_BEACON['office-day'];
  const showDaysSign = roomId === 'office-day';

  return (
    <>
      {showDaysSign && (
        <div
          className={`pc-days-sign ${active ? 'incident' : ''}`}
          style={{ left: '6.8%', top: '31%' }}
          title={active ? 'Active incident — 0 days since last incident' : `${days} day(s) since last incident`}
        >
          <img src="/office/sprites/culture/days-last-incident.webp" alt="Days since last incident" draggable={false} />
          <span className={`pc-days-digits ${days >= 100 ? 'three' : days >= 10 ? 'two' : ''}`}>
            {active ? 0 : days}
          </span>
        </div>
      )}

      {active && (
        <>
          <div className="pc-room-tint" style={{ clipPath: 'var(--pc-room-clip)' }} aria-hidden="true" />
          {alarmKey > 0 && <div key={alarmKey} className="pc-room-alarm" style={{ clipPath: 'var(--pc-room-clip)' }} aria-hidden="true" />}

          {/* Spinning beacon light over the door */}
          <div className="pc-beacon-sweep" style={{ left: `${beacon.x}%`, top: `${beacon.y}%` }} aria-hidden="true" />
          <div className="pc-beacon" style={{ left: `${beacon.x}%`, top: `${beacon.y}%` }} title="Incident alert active">
            <img className="frame-a" src="/office/sprites/incident/beacon-0.webp" alt="" draggable={false} />
            <img className="frame-b" src="/office/sprites/incident/beacon-1.webp" alt="" draggable={false} />
          </div>

          {/* Incident status screen in Bullpen */}
          {roomId === 'office-day' && (
            <div className="pc-incident-tv" style={{ left: '90.5%', top: '36.5%' }} title="Active incident status">
              <img src="/office/sprites/incident/status-screen.webp" alt="Incident status" draggable={false} />
            </div>
          )}

          {/* Incident board card */}
          <div
            className="pc-incident-board"
            role="button"
            tabIndex={0}
            onClick={() => onSelectStation(run?.errorStation || 'front-desk')}
            onKeyDown={e => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); onSelectStation(run?.errorStation || 'front-desk'); } }}
            title="Click to inspect the affected station"
          >
            <img className="pc-ib-art" src="/office/sprites/incident/incident-board.webp" alt="" draggable={false} />
            <div className="pc-ib-body">
              <div className="pc-ib-head">INCIDENT ACTIVE</div>
              <div className="pc-ib-msg">{run?.errorText || 'Error detected — check dispatch ticker'}</div>
              {run?.recentErrors?.length > 1 && (
                <div className="pc-ib-sub">{run.recentErrors.length} recent error events logged</div>
              )}
            </div>
          </div>
        </>
      )}
    </>
  );
}

/**
 * Watches incoming events & live timestamps and spawns short visual bursts:
 * - pr_merged: party + github-pr-merge + CASE CLOSED stamp
 * - pr_opened: launching rocket at Mailroom
 * - coder_done: animated file papers flying from detective desk to Forensics
 */
export function usePrecinctEffects(data) {
  const seenRef = useRef({ initialized: false, prMergedAt: null, prOpenedAt: null, coderDoneAt: null, declineAt: null });
  const [bursts, setBursts] = useState([]);

  useEffect(() => {
    if (!data?.run) return;
    const s = seenRef.current;
    const r = data.run;
    const now = Date.now();

    const addBurst = (burst) => {
      const id = `${burst.kind}-${now}-${Math.random().toString(36).slice(2, 6)}`;
      setBursts(prev => [...prev.slice(-6), { ...burst, id, expiresAt: now + (burst.ttl || 5200) }]);
    };

    if (!s.initialized) {
      s.initialized = true;
      s.prMergedAt = r.lastPrMergedAt;
      s.prOpenedAt = r.lastPrOpenedAt;
      s.coderDoneAt = r.lastCoderDone?.at || null;
      s.declineAt = r.lastDeclineAt;
      return;
    }

    if (r.lastPrMergedAt && r.lastPrMergedAt !== s.prMergedAt) {
      s.prMergedAt = r.lastPrMergedAt;
      addBurst({ kind: 'pr_merged', room: 'lunch-room-day', label: 'CASE CLOSED!', ttl: 6000 });
    }
    if (r.lastPrOpenedAt && r.lastPrOpenedAt !== s.prOpenedAt) {
      s.prOpenedAt = r.lastPrOpenedAt;
      addBurst({ kind: 'pr_opened', room: 'corridor-day', label: 'PR DISPATCHED', ttl: 4800 });
    }
    if (r.lastCoderDone?.at && r.lastCoderDone.at !== s.coderDoneAt) {
      s.coderDoneAt = r.lastCoderDone.at;
      addBurst({
        kind: 'papers_to_forensics',
        room: 'office-day',
        fromStation: r.lastCoderDone.station || 'desk-mimo',
        ok: r.lastCoderDone.ok,
        ttl: 3600,
      });
    }
    if (r.lastDeclineAt && r.lastDeclineAt !== s.declineAt) {
      s.declineAt = r.lastDeclineAt;
      addBurst({ kind: 'decline', room: 'corridor-day', label: 'TO HOLDING CELL', ttl: 4600 });
    }
  }, [data?.run?.lastPrMergedAt, data?.run?.lastPrOpenedAt, data?.run?.lastCoderDone?.at, data?.run?.lastDeclineAt]);

  // Garbage-collect expired bursts
  useEffect(() => {
    if (!bursts.length) return;
    const t = setInterval(() => {
      const now = Date.now();
      setBursts(prev => prev.filter(b => b.expiresAt > now));
    }, 500);
    return () => clearInterval(t);
  }, [bursts.length]);

  return bursts;
}

export function EffectBursts({ roomId, bursts, stations, stationPos }) {
  const forensics = stationPos?.forensics;
  const mailroom = stationPos?.mailroom;
  const caseBoard = stationPos?.['case-board'];

  return (
    <>
      {bursts.map(b => {
        if (b.kind === 'pr_merged') {
          const left = roomId === 'lunch-room-day' && caseBoard ? caseBoard.x : 50;
          const top = roomId === 'lunch-room-day' && caseBoard ? caseBoard.y - 16 : 36;
          return (
            <div key={b.id} className="pc-burst pc-burst-merge" style={{ left: `${left}%`, top: `${top}%` }}>
              <div className="pc-burst-icons">
                <img src="/office/sprites/effects/party.webp" alt="" draggable={false} />
                <img src="/office/sprites/effects/github-pr-merge.webp" alt="" draggable={false} />
              </div>
              <span className="pc-closed-stamp">{b.label}</span>
            </div>
          );
        }
        if (b.kind === 'pr_opened' && roomId === 'corridor-day' && mailroom) {
          return (
            <div key={b.id} className="pc-burst pc-burst-rocket" style={{ left: `${mailroom.x}%`, top: `${mailroom.y - 14}%` }}>
              <img src="/office/sprites/effects/rocket.webp" alt="PR opened" draggable={false} />
              <span className="pc-rocket-tag">{b.label}</span>
            </div>
          );
        }
        if (b.kind === 'papers_to_forensics' && roomId === 'office-day' && forensics) {
          const src = stationPos?.[b.fromStation] || stationPos?.['desk-mimo'];
          return (
            <div
              key={b.id}
              className="pc-paper-flight"
              style={{
                '--fx0': `${src.x}%`,
                '--fy0': `${src.y - 8}%`,
                '--fx1': `${forensics.x}%`,
                '--fy1': `${forensics.y - 8}%`,
              }}
            >
              <span>📄{b.ok ? '✓' : '!'}</span>
            </div>
          );
        }
        if (b.kind === 'decline' && roomId === 'corridor-day') {
          return (
            <div key={b.id} className="pc-burst pc-burst-decline" style={{ left: '22%', top: '34%' }}>
              <span>{b.label}</span>
            </div>
          );
        }
        return null;
      })}
      {/* Ambient failed-CI badge in Case Board */}
      {roomId === 'lunch-room-day' && stations?.some(s => s.id === 'case-board' && s.counts?.ciFail > 0) && (
        <div className="pc-ci-alert-icon" style={{ left: '94%', top: '23%' }} title="CI failing on open PR">
          <img src="/office/sprites/effects/build-failed.webp" alt="CI fail" draggable={false} />
        </div>
      )}
    </>
  );
}
