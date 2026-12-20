// Precinct 7777 code/CSS/SVG props layered over the daytime room art.
// Original police precinct theme (zero TV-show references).

export function PrecinctBadgeSvg({ className = 'pc-badge-svg', width, height }) {
  return (
    <svg className={className} width={width} height={height} viewBox="0 0 36 36" aria-hidden="true">
      <path
        d="M18 2L31 7v10.5c0 8-5.4 13.8-13 16.5C10.4 31.3 5 25.5 5 17.5V7L18 2z"
        fill="#1d2c48"
        stroke="#d4af37"
        strokeWidth="2.2"
      />
      <polygon
        points="18,7 20.1,12.4 25.9,12.6 21.4,16.1 22.9,21.7 18,18.5 13.1,21.7 14.6,16.1 10.1,12.6 15.9,12.4"
        fill="#f2c94c"
      />
      <text
        x="18"
        y="28.5"
        textAnchor="middle"
        fill="#f8f5ec"
        fontSize="5.4"
        fontWeight="700"
        fontFamily="IBM Plex Mono, monospace"
      >
        7777
      </text>
    </svg>
  );
}

const keyClick = fn => e => {
  if (e.key === 'Enter' || e.key === ' ') {
    e.preventDefault();
    fn();
  }
};

export function PrecinctProps({ roomId, data, onSelectStation }) {
  if (!data) return null;
  const stMap = Object.fromEntries((data.stations || []).map(s => [s.id, s]));
  const queues = data.queues || { pending: [], ready: [], declined: [] };
  const prs = data.prs || [];
  const meters = data.meters || {};

  if (roomId === 'office-day') {
    const briefing = stMap.briefing;
    const planFiles = briefing?.items || [];
    const triage = stMap.triage;
    const topIssue = triage?.items?.[0];
    return (
      <>
        <div className="pc-prop pc-wall-sign" style={{ left: '81%', top: '34%', zIndex: 28 }}>
          <PrecinctBadgeSvg className="pc-sign-badge" width={16} height={16} />
          <span style={{ fontSize: 9 }}>PRECINCT 7777 · BULLPEN</span>
        </div>
        {data.run?.error && (
          <div className="pc-prop pc-tape" style={{ left: '54%', top: '42%', width: '22%', transform: 'translate(-50%, -50%) rotate(-3deg)', zIndex: 99 }}>
            <span>INCIDENT · CHECK LOG</span>
          </div>
        )}
        <div
          className="pc-prop pc-brief-card pc-clickable"
          style={{ left: '54.5%', top: '39.5%' }}
          role="button"
          tabIndex={0}
          onClick={() => onSelectStation('briefing')}
          onKeyDown={keyClick(() => onSelectStation('briefing'))}
          title="Inspect Briefing Board"
        >
          <b>BRIEFING BOARD</b>
          {meters.geminiCoolUntil ? (
            <div className="file">Gemini rate-limited</div>
          ) : planFiles.length ? (
            planFiles.slice(0, 3).map(f => <div key={f} className="file" title={f}>{f.split('/').pop()}</div>)
          ) : (
            <div className="file">No active plan</div>
          )}
        </div>
        {topIssue && (
          <div
            className="pc-prop pc-brief-card pc-clickable"
            style={{ left: '29%', top: '47%', minWidth: 100 }}
            role="button"
            tabIndex={0}
            onClick={() => onSelectStation('triage')}
            onKeyDown={keyClick(() => onSelectStation('triage'))}
            title="Inspect Triage Desk"
          >
            <b>TOP TRIAGE</b>
            <div className="file">#{topIssue.issue} [{topIssue.score}]</div>
          </div>
        )}
      </>
    );
  }

  if (roomId === 'meeting-room-day') {
    const rev = stMap.review;
    const cls = meters.claudePausedUntil
      ? 'warn'
      : rev?.state === 'active'
        ? 'active'
        : rev?.detail?.toLowerCase().includes('approved')
          ? 'approve'
          : rev?.detail?.toLowerCase().includes('declined')
            ? 'decline'
            : '';
    const stamp = meters.claudePausedUntil
      ? 'PAUSED'
      : rev?.state === 'active'
        ? 'INTERROGATING'
        : rev?.detail?.toLowerCase().includes('approved')
          ? 'APPROVED'
          : rev?.detail?.toLowerCase().includes('declined')
            ? 'DECLINED'
            : 'STANDBY';
    return (
      <>
        <div className="pc-prop pc-wall-sign" style={{ left: '80%', top: '31%', zIndex: 28 }}>
          <span>INTERROGATION ROOM</span>
        </div>
        <div
          className={`pc-prop pc-verdict-card pc-clickable ${cls}`}
          style={{ left: '47%', top: '65%', zIndex: 66 }}
          role="button"
          tabIndex={0}
          onClick={() => onSelectStation('review')}
          onKeyDown={keyClick(() => onSelectStation('review'))}
          title="Inspect Review station"
        >
          <div>{stamp}</div>
          <div style={{ fontSize: 7.5, fontWeight: 500, opacity: 0.85, marginTop: 1 }}>
            {rev?.counts?.hour ?? 0}/{rev?.counts?.cap ?? 3} this hr · {rev?.counts?.pending ?? 0} queued
          </div>
        </div>
      </>
    );
  }

  if (roomId === 'corridor-day') {
    const pending = queues.pending || [];
    const ready = queues.ready || [];
    const held = queues.declined || [];
    return (
      <>
        <div className="pc-prop pc-wall-sign flat" style={{ left: '48%', top: '16%', zIndex: 28 }}>
          <span>EVIDENCE &amp; MAILROOM HUB</span>
        </div>
        {/* Holding cell with bars for declined / gate-rejected fixes */}
        <div
          className="pc-prop pc-cell pc-clickable"
          style={{ left: '22%', top: '44%' }}
          role="button"
          tabIndex={0}
          onClick={() => onSelectStation('evidence')}
          onKeyDown={keyClick(() => onSelectStation('evidence'))}
          title="Declined and gate-rejected fixes"
        >
          <div className="pc-cell-bars" />
          <span className="pc-cell-label">HOLDING CELL ({held.length})</span>
          <div className="pc-cell-items">
            {held.slice(0, 4).map((h, i) => (
              <span key={i} className="pc-held-tag">{String(h.repo || '').split('/').pop()}#{h.issue}</span>
            ))}
            {!held.length && <span className="pc-held-tag" style={{ background: '#e5e7eb', color: '#374151', borderColor: '#9ca3af' }}>EMPTY</span>}
          </div>
        </div>
        {/* Evidence boxes for pending & ready queues */}
        <div
          className="pc-prop pc-boxes pc-clickable"
          style={{ left: '37%', top: '79%' }}
          role="button"
          tabIndex={0}
          onClick={() => onSelectStation('evidence')}
          onKeyDown={keyClick(() => onSelectStation('evidence'))}
          title="Inspect Evidence Locker queues"
        >
          {pending.slice(0, 4).map((x, i) => (
            <span key={`p-${i}`} className="pc-box" title={`Pending review: ${x.repo}#${x.issue}`}>
              📦 {String(x.repo || '').split('/').pop()}#{x.issue}
            </span>
          ))}
          {ready.slice(0, 4).map((x, i) => (
            <span key={`r-${i}`} className="pc-box ready" title={`Approved & ready: ${x.repo}#${x.issue}`}>
              ✓ {String(x.repo || '').split('/').pop()}#{x.issue}
            </span>
          ))}
          {!pending.length && !ready.length && (
            <span className="pc-box" style={{ opacity: 0.85 }}>0 boxes queued</span>
          )}
        </div>
        {/* Mailroom counters */}
        <div
          className="pc-prop pc-verdict-card active pc-clickable"
          style={{ left: '72%', top: '79%', zIndex: 96 }}
          role="button"
          tabIndex={0}
          onClick={() => onSelectStation('mailroom')}
          onKeyDown={keyClick(() => onSelectStation('mailroom'))}
          title="Inspect Mailroom outbox"
        >
          <div>MAILROOM OUTBOX</div>
          <div style={{ fontSize: 8, fontWeight: 500, marginTop: 2 }}>
            Today {meters.prsToday ?? 0}/{meters.maxPrsPerDay ?? 4} · Open {meters.openPrs ?? 0}/{meters.maxOpenBotPRs ?? 10}
          </div>
        </div>
        <div className="pc-prop pc-tape" style={{ left: '22%', top: '57%', width: '24%', transform: 'translate(-50%, -50%) rotate(4deg)', zIndex: 63 }}>
          <span>EVIDENCE · DO NOT CROSS</span>
        </div>
      </>
    );
  }

  if (roomId === 'lunch-room-day') {
    const shown = prs.slice(0, 8);
    return (
      <>
        <div className="pc-prop pc-wall-sign flat" style={{ left: '27%', top: '24%', zIndex: 28 }}>
          <span>CAPTAIN&apos;S AREA &amp; BREAK CORNER</span>
        </div>
        <div
          className="pc-prop pc-caseboard pc-clickable"
          style={{ left: '84%', top: '34%' }}
          role="button"
          tabIndex={0}
          onClick={() => onSelectStation('case-board')}
          onKeyDown={keyClick(() => onSelectStation('case-board'))}
          title="Inspect Case Board"
        >
          <div className="pc-caseboard-head">
            <span>CASE BOARD</span>
            <span>{prs.filter(p => p.state === 'OPEN').length} open</span>
          </div>
          <div className="pc-caseboard-grid">
            {shown.length > 1 && (
              <svg className="pc-caseboard-strings" viewBox="0 0 100 100" preserveAspectRatio="none" aria-hidden="true">
                <line x1="25" y1="14" x2="75" y2="38" />
                {shown.length > 2 && <line x1="75" y1="14" x2="25" y2="38" />}
                {shown.length > 3 && <line x1="25" y1="38" x2="75" y2="62" />}
                {shown.length > 5 && <line x1="75" y1="38" x2="25" y2="86" />}
              </svg>
            )}
            {shown.map(p => {
              const cls = p.state === 'MERGED'
                ? 'merged'
                : p.state === 'CLOSED'
                  ? 'closed'
                  : p.fb === 'needs-you'
                    ? 'needs-you'
                    : p.ci === 'failing'
                      ? 'ci-fail'
                      : '';
              return (
                <a
                  key={p.url}
                  href={p.url}
                  target="_blank"
                  rel="noreferrer"
                  className={`pc-pin-card ${cls}`}
                  title={`${p.repo}#${p.issue} — ${p.state}${p.ci ? ` · CI ${p.ci}` : ''}${p.fb ? ` · ${p.fb}` : ''}`}
                  onClick={e => e.stopPropagation()}
                >
                  <span className="pc-pin-label">
                    {p.ci === 'failing' && (
                      <img className="pc-pin-ci-icon" src="/office/sprites/effects/build-failed.webp" alt="CI fail" draggable={false} />
                    )}
                    {String(p.repo || '').split('/').pop()}#{p.issue || 'PR'}
                  </span>
                  {p.state === 'MERGED' && <span className="pc-stamp">CASE CLOSED</span>}
                </a>
              );
            })}
            {!shown.length && (
              <div className="pc-pin-card" style={{ gridColumn: '1 / -1', textAlign: 'center' }}>No PR cases yet</div>
            )}
          </div>
        </div>
      </>
    );
  }

  if (roomId === 'server-room-day') {
    const g = meters.gpu;
    const o = meters.ollama;
    const hw = meters.heliumWeekly;
    const h5 = meters.helium5h;
    return (
      <>
        <div className="pc-prop pc-wall-sign flat" style={{ left: '50%', top: '16%', zIndex: 28 }}>
          <span>SERVER CLOSET · TELEMETRY</span>
        </div>
        <div
          className="pc-prop pc-rack-panel pc-clickable"
          style={{ left: '66%', top: '70%' }}
          role="button"
          tabIndex={0}
          onClick={() => onSelectStation('server-closet')}
          onKeyDown={keyClick(() => onSelectStation('server-closet'))}
          title="Inspect Server Closet"
        >
          <div style={{ fontWeight: 700, fontSize: 9, letterSpacing: '0.06em', marginBottom: 4, borderBottom: '1px solid var(--rule)', paddingBottom: 2 }}>
            RACK METERS
          </div>
          {g ? (
            <>
              <div className="pc-rack-row"><span>GPU Util</span><b>{g.util}% · {g.temp}°C</b></div>
              <div className={`pc-rack-bar ${g.temp >= 80 ? 'hot' : g.util > 75 ? 'warn' : 'good'}`}>
                <div style={{ width: `${Math.min(100, g.util)}%` }} />
              </div>
              <div className="pc-rack-row"><span>VRAM</span><b>{(g.usedMiB / 1024).toFixed(1)}/{(g.totalMiB / 1024).toFixed(0)} GB</b></div>
              <div className="pc-rack-bar">
                <div style={{ width: `${Math.min(100, (100 * g.usedMiB) / Math.max(1, g.totalMiB))}%` }} />
              </div>
            </>
          ) : (
            <div className="pc-rack-row"><span>GPU</span><b>Offline</b></div>
          )}
          <div className="pc-rack-row">
            <span>Ollama</span>
            <b>{o?.loaded?.length ? o.loaded[0].name : (o?.up ? 'idle' : 'down')}</b>
          </div>
          <div className="pc-rack-row"><span>Helium 5h</span><b>{h5 != null ? `${h5}%` : '—'}</b></div>
          <div className={`pc-rack-bar ${h5 != null && h5 < 25 ? 'hot' : ''}`}>
            <div style={{ width: `${h5 ?? 0}%`, background: '#4b3a9e' }} />
          </div>
          <div className="pc-rack-row"><span>Helium Weekly</span><b>{hw != null ? `${hw}%` : '—'}</b></div>
          <div className={`pc-rack-bar ${hw != null && hw < 20 ? 'hot' : ''}`}>
            <div style={{ width: `${hw ?? 0}%`, background: '#4b3a9e' }} />
          </div>
          {meters.claudePausedUntil && (
            <div style={{ color: 'var(--warn)', fontSize: 8.5, fontWeight: 600 }}>Claude paused</div>
          )}
        </div>
      </>
    );
  }

  return null;
}
