// Precinct 7777 code/CSS/SVG props layered over the daytime room art.
// Original police precinct theme (zero TV-show references).

export function PrecinctBadgeSvg({ className = 'pc-badge-svg', width, height }) {
  return (
    <svg className={className} width={width} height={height} viewBox="0 0 36 36" aria-hidden="true">
      <path
        d="M18 2L31 7v10.5c0 8-5.4 13.8-13 16.5C10.4 31.3 5 25.5 5 17.5V7L18 2z"
        fill="#f5f0e2"
        stroke="#b89228"
        strokeWidth="2.4"
      />
      <polygon
        points="18,7 20.1,12.4 25.9,12.6 21.4,16.1 22.9,21.7 18,18.5 13.1,21.7 14.6,16.1 10.1,12.6 15.9,12.4"
        fill="#d4a017"
      />
      <text
        x="18"
        y="28.5"
        textAnchor="middle"
        fill="#1f2937"
        fontSize="5.8"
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

const shortRepoIssue = (repo, issue) => {
  const name = String(repo || '').split('/').pop() || 'case';
  const suffix = `#${issue ?? '?'}`;
  const maxName = Math.max(4, 15 - suffix.length);
  const trimmed = name.length > maxName ? name.slice(0, maxName - 1) + '…' : name;
  return `${trimmed}${suffix}`;
};

export function PrecinctProps({ roomId, data, onSelectStation }) {
  const stMap = Object.fromEntries((data?.stations || []).map(s => [s.id, s]));
  const queues = data?.queues || { pending: [], ready: [], declined: [] };
  const prs = data?.prs || [];
  const meters = data?.meters || {};
  const loaded = !!data;

  if (roomId === 'office-day') {
    const briefing = stMap.briefing;
    const planFiles = briefing?.items || [];
    const triage = stMap.triage;
    const topIssue = triage?.items?.[0];
    return (
      <>
        {/* Subtle angled door sign over CLAUDE door */}
        <div className="pc-prop pc-door-plaque" style={{ left: '68.6%', top: '30.5%' }}>
          CORRIDOR
        </div>

        {/* Precinct header plaque */}
        <div className="pc-prop pc-wall-sign flat" style={{ left: '53.5%', top: '14.5%', zIndex: 28 }}>
          <PrecinctBadgeSvg className="pc-sign-badge" width={18} height={18} />
          <span>PRECINCT 7777 · BULLPEN</span>
        </div>

        {data?.run?.error && (
          <div className="pc-prop pc-tape" style={{ left: '53%', top: '36%', width: '24%', transform: 'translate(-50%, -50%) rotate(-3deg)', zIndex: 99 }}>
            <span>INCIDENT · CHECK LOG</span>
          </div>
        )}

        {/* Briefing Board mounted cleanly over the back-right whiteboard wall */}
        <div
          className="pc-prop pc-brief-card pc-clickable"
          style={{ left: '83.2%', top: '35.5%', width: '18.5%' }}
          role="button"
          tabIndex={0}
          onClick={() => onSelectStation('briefing')}
          onKeyDown={keyClick(() => onSelectStation('briefing'))}
          title="Inspect Briefing Board"
        >
          <b>BRIEFING BOARD</b>
          {meters.geminiCoolUntil ? (
            <div className="file warn">Gemini rate-limited</div>
          ) : planFiles.length ? (
            planFiles.slice(0, 3).map(f => <div key={f} className="file" title={f}>{f.split('/').pop()}</div>)
          ) : (
            <div className="file">{loaded ? 'No active plan' : 'Loading…'}</div>
          )}
        </div>

        {/* Top Triage pinned neatly in the upper-left window wall, clear of every character */}
        {topIssue && (
          <div
            className="pc-prop pc-brief-card pc-clickable"
            style={{ left: '16.5%', top: '36.5%', width: '16.5%' }}
            role="button"
            tabIndex={0}
            onClick={() => onSelectStation('triage')}
            onKeyDown={keyClick(() => onSelectStation('triage'))}
            title="Inspect Triage Desk"
          >
            <b>TOP TRIAGE</b>
            <div className="file" title={`${topIssue.repo}#${topIssue.issue}`}>
              {shortRepoIssue(topIssue.repo, topIssue.issue)}
            </div>
            <div className="score">score {topIssue.score}</div>
          </div>
        )}
      </>
    );
  }

  if (roomId === 'meeting-room-day') {
    const rev = stMap.review;
    const pending = queues.pending || [];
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
        {/* Angled INTERROGATION door sign covering MEETING sign */}
        <div className="pc-prop pc-door-plaque wide" style={{ left: '68.7%', top: '29.2%' }}>
          INTERROGATION
        </div>

        {/* One-way observation mirror panel replacing the dark TV on the back-right wall */}
        <div className="pc-prop pc-mirror-panel" style={{ left: '80.5%', top: '36.5%' }} aria-label="One-way observation mirror">
          <svg viewBox="0 0 120 96" className="pc-mirror-svg" aria-hidden="true">
            <defs>
              <linearGradient id="pcMirrorGrad" x1="0" y1="0" x2="1" y2="1">
                <stop offset="0%" stopColor="#93c5fd" stopOpacity="0.85" />
                <stop offset="45%" stopColor="#cbd5e1" stopOpacity="0.9" />
                <stop offset="100%" stopColor="#64748b" stopOpacity="0.88" />
              </linearGradient>
            </defs>
            <rect x="2" y="2" width="116" height="92" rx="4" fill="#d8dee9" stroke="#475569" strokeWidth="4" />
            <rect x="9" y="9" width="102" height="78" fill="url(#pcMirrorGrad)" stroke="#64748b" strokeWidth="1.5" />
            {/* Subtle diagonal glass reflections */}
            <polygon points="18,9 38,9 14,87 9,87 9,36" fill="#ffffff" opacity="0.38" />
            <polygon points="52,9 64,9 38,87 26,87" fill="#ffffff" opacity="0.24" />
            {/* Faint observer silhouette behind one-way glass */}
            <ellipse cx="78" cy="40" rx="10" ry="12" fill="#334155" opacity="0.22" />
            <path d="M58 84 Q78 52 98 84 Z" fill="#334155" opacity="0.22" />
          </svg>
          <span className="pc-mirror-tag">ONE-WAY GLASS</span>
        </div>

        {/* Case checklist replacing abstract art on the far-right wall */}
        <div className="pc-prop pc-obs-board" style={{ left: '91.4%', top: '42.0%' }} aria-hidden="true">
          <div className="pc-obs-head">CHECKLIST</div>
          <div>✓ Diff scope</div>
          <div>✓ Tests pass</div>
          <div>✓ Style match</div>
          <div>✓ Proof log</div>
        </div>

        {/* Manila case file folders laid out on the center of the interrogation table */}
        <div
          className="pc-prop pc-case-folders pc-clickable"
          style={{ left: '47.5%', top: '59.8%', zIndex: 660 }}
          role="button"
          tabIndex={0}
          onClick={() => onSelectStation('review')}
          onKeyDown={keyClick(() => onSelectStation('review'))}
          title="Case files awaiting review"
        >
          {pending.length > 0 ? pending.slice(0, 3).map((item, i) => (
            <div key={i} className="pc-folder" style={{ transform: `rotate(${(i - 1) * 6}deg)` }}>
              <span className="pc-folder-tab" />
              <span className="pc-folder-txt">{shortRepoIssue(item.repo, item.issue)}</span>
            </div>
          )) : (
            <div className="pc-folder empty">
              <span className="pc-folder-tab" />
              <span className="pc-folder-txt">{loaded ? 'No files open' : 'Loading…'}</span>
            </div>
          )}
        </div>

        {/* Approve / Decline / Standby rubber stamp card beside table edge */}
        <div
          className={`pc-prop pc-verdict-card pc-clickable ${cls}`}
          style={{ left: '40.0%', top: '79.5%', zIndex: 760 }}
          role="button"
          tabIndex={0}
          onClick={() => onSelectStation('review')}
          onKeyDown={keyClick(() => onSelectStation('review'))}
          title="Inspect Review station"
        >
          <div className="pc-verdict-stamp">{stamp}</div>
          <div className="pc-verdict-meta">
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
    const queuedAll = [
      ...pending.map(x => ({ ...x, kind: 'pending' })),
      ...ready.map(x => ({ ...x, kind: 'ready' })),
    ];

    return (
      <>
        <div className="pc-prop pc-wall-sign flat" style={{ left: '48%', top: '12.5%', zIndex: 28 }}>
          <span>EVIDENCE &amp; MAILROOM HUB</span>
        </div>

        {/* Subtle precinct door signs matching room doors */}
        <div className="pc-prop pc-door-plaque left" style={{ left: '29.5%', top: '30.0%' }}>INTERROGATION</div>
        <div className="pc-prop pc-door-plaque" style={{ left: '50.8%', top: '26.6%' }}>RECORDS</div>
        <div className="pc-prop pc-door-plaque" style={{ left: '63.2%', top: '33.0%' }}>SERVERS</div>
        <div className="pc-prop pc-door-plaque" style={{ left: '75.3%', top: '38.8%' }}>CAPTAIN</div>
        <div className="pc-prop pc-door-plaque" style={{ left: '87.7%', top: '45.5%' }}>BULLPEN</div>

        {/* Isometric Holding Cell on the bottom-left floor corner (clear of elevator & MEETING door!) */}
        <div
          className="pc-prop pc-iso-cell pc-clickable"
          style={{ left: '28.5%', top: '72.0%', zIndex: 690 }}
          role="button"
          tabIndex={0}
          onClick={() => onSelectStation('evidence')}
          onKeyDown={keyClick(() => onSelectStation('evidence'))}
          title="Declined and gate-rejected fixes"
        >
          <svg viewBox="0 0 260 150" className="pc-iso-cell-svg" aria-hidden="true">
            {/* Concrete floor pad aligned to isometric floor diamond */}
            <polygon points="10,76 130,12 250,76 130,140" fill="#e5e7eb" stroke="#64748b" strokeWidth="2.5" />
            {/* Back-left translucent steel partition */}
            <polygon points="10,76 130,12 130,-10 10,54" fill="#cbd5e1" opacity="0.28" stroke="#475569" strokeWidth="1.5" />
            {/* Back-left angled vertical bars */}
            {[28, 48, 68, 88, 108].map(x => {
              const y = 76 - ((x - 10) / 120) * 64;
              return <line key={`bl-${x}`} x1={x} y1={y} x2={x} y2={y - 54} stroke="#334155" strokeWidth="3.2" strokeLinecap="round" />;
            })}
            {/* Back-right angled vertical bars */}
            {[150, 170, 190, 210, 230].map(x => {
              const y = 12 + ((x - 130) / 120) * 64;
              return <line key={`br-${x}`} x1={x} y1={y} x2={x} y2={y - 54} stroke="#334155" strokeWidth="3.2" strokeLinecap="round" />;
            })}
            {/* Top steel frame rails */}
            <line x1="10" y1="22" x2="130" y2="-42" stroke="#1e293b" strokeWidth="4" strokeLinecap="round" />
            <line x1="130" y1="-42" x2="250" y2="22" stroke="#1e293b" strokeWidth="4" strokeLinecap="round" />
            {/* Corner posts */}
            <line x1="10" y1="76" x2="10" y2="22" stroke="#1e293b" strokeWidth="4.5" strokeLinecap="round" />
            <line x1="130" y1="12" x2="130" y2="-42" stroke="#1e293b" strokeWidth="4.5" strokeLinecap="round" />
            <line x1="250" y1="76" x2="250" y2="22" stroke="#1e293b" strokeWidth="4.5" strokeLinecap="round" />
            {/* Front low isometric bars (shorter so held cards stay readable) */}
            <line x1="10" y1="54" x2="130" y2="118" stroke="#475569" strokeWidth="3" strokeDasharray="10 0" opacity="0.65" />
            <line x1="130" y1="118" x2="250" y2="54" stroke="#475569" strokeWidth="3" opacity="0.65" />
            {[36, 62, 88, 114].map(x => {
              const y = 76 + ((x - 10) / 120) * 64;
              return <line key={`fl-${x}`} x1={x} y1={y} x2={x} y2={y - 22} stroke="#475569" strokeWidth="2.8" opacity="0.55" />;
            })}
          </svg>
          <span className="pc-cell-label">HOLDING CELL ({held.length})</span>
          <div className="pc-cell-items">
            {held.slice(0, 4).map((h, i) => (
              <span key={i} className="pc-held-tag">{shortRepoIssue(h.repo, h.issue)}</span>
            ))}
            {!held.length && <span className="pc-held-tag empty">EMPTY</span>}
          </div>
        </div>

        {/* Short tether connecting Evidence Locker sign directly to the back-corner filing cabinets */}
        <svg className="pc-leader-svg pc-locker-leader" viewBox="0 0 100 100" preserveAspectRatio="none" aria-hidden="true">
          <line x1="40.5" y1="26.0" x2="40.5" y2="39.5" />
          <circle cx="40.5" cy="39.5" r="0.7" />
        </svg>

        {/* Evidence Locker shelf label mounted directly above the corner filing cabinets */}
        <div
          className="pc-prop pc-locker-shelf pc-clickable"
          style={{ left: '40.5%', top: '24.5%', zIndex: 935 }}
          role="button"
          tabIndex={0}
          onClick={() => onSelectStation('evidence')}
          onKeyDown={keyClick(() => onSelectStation('evidence'))}
          title="Inspect Evidence Locker queues"
        >
          <div className="pc-locker-head">
            <span>EVIDENCE</span>
            <span>{loaded ? `${pending.length} rev · ${ready.length} rdy` : '—'}</span>
          </div>
          <div className="pc-locker-shelves">
            {queuedAll.length ? queuedAll.slice(0, 4).map((x, i) => (
              <span
                key={`${x.kind}-${i}`}
                className={`pc-box ${x.kind === 'ready' ? 'ready' : ''}`}
                title={`${x.kind === 'ready' ? 'Approved & ready' : 'Pending review'}: ${x.repo}#${x.issue}`}
              >
                {x.kind === 'ready' ? '✓ ' : '📦 '}{shortRepoIssue(x.repo, x.issue)}
              </span>
            )) : (
              <span className="pc-box empty">{loaded ? 'No boxes queued' : 'Loading…'}</span>
            )}
          </div>
        </div>

        {/* Mailroom Outbox card anchored neatly below the Mailroom desk */}
        <div
          className="pc-prop pc-verdict-card active pc-clickable"
          style={{ left: '76.5%', top: '84.5%', zIndex: 780 }}
          role="button"
          tabIndex={0}
          onClick={() => onSelectStation('mailroom')}
          onKeyDown={keyClick(() => onSelectStation('mailroom'))}
          title="Inspect Mailroom outbox"
        >
          <div className="pc-verdict-stamp">MAILROOM OUTBOX</div>
          <div className="pc-verdict-meta">
            Today {meters.prsToday ?? 0}/{meters.maxPrsPerDay ?? 4} · Open {meters.openPrs ?? 0}/{meters.maxOpenBotPRs ?? 10}
          </div>
        </div>
      </>
    );
  }

  if (roomId === 'lunch-room-day') {
    const shown = prs.slice(0, 4);
    const extraCount = Math.max(0, prs.length - shown.length);
    return (
      <>
        {/* Angled door sign covering LUNCH sign */}
        <div className="pc-prop pc-door-plaque wide" style={{ left: '68.8%', top: '29.2%' }}>
          CAPTAIN&apos;S OFFICE
        </div>

        <div className="pc-prop pc-wall-sign flat" style={{ left: '28%', top: '20%', zIndex: 28 }}>
          <PrecinctBadgeSvg className="pc-sign-badge" width={18} height={18} />
          <span>CAPTAIN&apos;S OFFICE &amp; BREAK CORNER</span>
        </div>

        {/* Captain's desk executive nameplate (clear of Captain's head/face) */}
        <div className="pc-prop pc-desk-plate" style={{ left: '30.5%', top: '47.5%', zIndex: 622 }}>
          CAPT. · 7777
        </div>

        {/* Case Board fitted fully onto the right-hand wall corkboard (clear of door, clock & counter) */}
        <div
          className="pc-prop pc-caseboard pc-clickable"
          style={{ left: '90.0%', top: '39.8%' }}
          role="button"
          tabIndex={0}
          onClick={() => onSelectStation('case-board')}
          onKeyDown={keyClick(() => onSelectStation('case-board'))}
          title="Inspect Case Board (all PRs)"
        >
          <div className="pc-caseboard-head">
            <span>CASES</span>
            <span>{loaded ? `${prs.filter(p => p.state === 'OPEN').length} open` : '—'}</span>
          </div>
          <div className="pc-caseboard-grid">
            {shown.length > 1 && (
              <svg className="pc-caseboard-strings" viewBox="0 0 100 100" preserveAspectRatio="none" aria-hidden="true">
                <line x1="20" y1="16" x2="80" y2="44" />
                {shown.length > 2 && <line x1="80" y1="44" x2="22" y2="72" />}
                {shown.length > 3 && <line x1="22" y1="72" x2="78" y2="90" />}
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
                    <span>{shortRepoIssue(p.repo, p.issue || 'PR')}</span>
                  </span>
                  {p.fb === 'needs-you' && <span className="pc-needs-pin">NEEDS YOU</span>}
                  {p.state === 'MERGED' && <span className="pc-stamp">CASE CLOSED</span>}
                </a>
              );
            })}
            {!shown.length && (
              <div className="pc-pin-card" style={{ textAlign: 'center' }}>{loaded ? 'No PR cases yet' : 'Loading…'}</div>
            )}
            {extraCount > 0 && (
              <div className="pc-caseboard-more">+{extraCount} more · click board</div>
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
        <div className="pc-prop pc-wall-sign flat" style={{ left: '43%', top: '14%', zIndex: 28 }}>
          <span>SERVER CLOSET · TELEMETRY</span>
        </div>

        {/* Wall-mounted monitoring screen on the right wall beside the door (kept inside stage) */}
        <div
          className="pc-prop pc-rack-panel wall-mounted pc-clickable"
          style={{ left: '86.2%', top: '38.5%' }}
          role="button"
          tabIndex={0}
          onClick={() => onSelectStation('server-closet')}
          onKeyDown={keyClick(() => onSelectStation('server-closet'))}
          title="Inspect Server Closet"
        >
          <div className="pc-rack-title">
            <span className="pc-rack-led" />
            RACK METERS
          </div>
          {g ? (
            <>
              <div className="pc-rack-row"><span>GPU</span><b>{g.util}% · {Math.round(g.temp)}°C</b></div>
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
          <div className="pc-rack-row"><span>Weekly</span><b>{hw != null ? `${hw}%` : '—'}</b></div>
          <div className={`pc-rack-bar ${hw != null && hw < 20 ? 'hot' : ''}`}>
            <div style={{ width: `${hw ?? 0}%`, background: '#4b3a9e' }} />
          </div>
          {meters.claudePausedUntil && (
            <div className="pc-rack-warn">Claude paused</div>
          )}
        </div>
      </>
    );
  }

  return null;
}
