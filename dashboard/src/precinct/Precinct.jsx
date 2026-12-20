import { useEffect, useMemo, useRef, useState } from 'react';
import { ExternalLink } from 'lucide-react';
import {
  ROOM_ORDER,
  ROOMS,
  STATION_POS,
  BREAK_SPOTS,
  STATE_META,
  EVENT_TONE,
  spriteUrl,
} from './layout.js';
import { PrecinctBadgeSvg, PrecinctProps } from './PrecinctProps.jsx';
import { ActorCard, StationCard } from './PrecinctCards.jsx';
import { Minimap } from './Minimap.jsx';
import {
  MAX_FPS_MS,
  preloadWalkSet,
  stepWalker,
  walkFrame,
} from './walk.js';
import {
  DESK_STATION_MAP,
  DeskScreensSvg,
  LiveDeskHud,
  deskGeomForSrc,
} from './DeskMonitors.jsx';
import {
  EffectBursts,
  IncidentOverlay,
  formatCountdown,
  incidentPropForRole,
  usePrecinctEffects,
} from './EffectsLayer.jsx';
import './precinct.css';

const PRIORITY = { error: 4, warn: 3, active: 2, waiting: 1, idle: 0 };

const fmtIstTime = iso => {
  if (!iso) return '';
  const d = new Date(iso);
  if (!Number.isFinite(d.getTime())) return '';
  return d.toLocaleTimeString('en-GB', { timeZone: 'Asia/Kolkata', hour: '2-digit', minute: '2-digit', second: '2-digit' });
};

function useOfficePoll(ms = 2000) {
  const [data, setData] = useState(null);
  const [err, setErr] = useState(false);

  useEffect(() => {
    let alive = true;
    let timer = null;
    let ac = null;

    const fetchOnce = () => {
      if (document.hidden) return;
      if (ac) ac.abort();
      ac = new AbortController();
      fetch('/api/office', { signal: ac.signal })
        .then(r => {
          if (!r.ok) throw new Error('http ' + r.status);
          return r.json();
        })
        .then(d => {
          if (alive) {
            setData(d);
            setErr(false);
          }
        })
        .catch(e => {
          if (alive && e?.name !== 'AbortError') setErr(true);
        });
    };

    const start = () => {
      if (timer) clearInterval(timer);
      fetchOnce();
      timer = setInterval(fetchOnce, ms);
    };

    const onVis = () => {
      if (document.hidden) {
        if (timer) { clearInterval(timer); timer = null; }
        if (ac) { ac.abort(); ac = null; }
      } else {
        start();
      }
    };

    start();
    document.addEventListener('visibilitychange', onVis);
    return () => {
      alive = false;
      if (timer) clearInterval(timer);
      if (ac) ac.abort();
      document.removeEventListener('visibilitychange', onVis);
    };
  }, [ms]);

  return [data, err];
}

// 1 Hz UI clock for live pause countdowns; pauses when tab is hidden
function useSecondClock() {
  const [nowMs, setNowMs] = useState(() => Date.now());
  useEffect(() => {
    let timer = null;
    const start = () => {
      if (timer) clearInterval(timer);
      setNowMs(Date.now());
      timer = setInterval(() => {
        if (!document.hidden) setNowMs(Date.now());
      }, 1000);
    };
    const onVis = () => {
      if (document.hidden) {
        if (timer) { clearInterval(timer); timer = null; }
      } else {
        start();
      }
    };
    start();
    document.addEventListener('visibilitychange', onVis);
    return () => {
      if (timer) clearInterval(timer);
      document.removeEventListener('visibilitychange', onVis);
    };
  }, []);
  return nowMs;
}

function effectIconForActor(actor) {
  if (actor.mood === 'sleeping') return '/office/sprites/effects/sleeping.webp';
  if (actor.id === 'captain' && actor.mood === 'alarm') return '/office/sprites/culture/bell.webp';
  if (actor.mood === 'alarm') return '/office/sprites/effects/fire.webp';
  if (actor.mood === 'celebrate') return '/office/sprites/effects/party.webp';
  if (actor.mood === 'working' && (actor.id === 'mimo' || actor.id === 'helium')) return '/office/sprites/effects/typing.webp';
  if (actor.inBreakCorner) return '/office/sprites/effects/need-coffee.webp';
  return null;
}

// Determine which animated monitor pair a desk should show
function deskScreensFor(furnId, stMap, live, liveCoderActive, incidentActive) {
  const info = DESK_STATION_MAP[furnId];
  if (!info) return null;
  const st = stMap[info.station];
  if (!st) return ['off', 'off'];
  if (st.state === 'error') return ['bug', 'bug'];
  if (incidentActive && (info.station === 'front-desk' || info.station === 'forensics')) return ['bug', 'bug'];
  const isCoderDesk = info.station === 'desk-mimo' || info.station === 'desk-helium';
  const liveIsHelium = /helium|hydrogen|agy/i.test(live?.model || '');
  const matchesLive =
    isCoderDesk &&
    liveCoderActive &&
    ((info.station === 'desk-helium' && liveIsHelium) || (info.station === 'desk-mimo' && !liveIsHelium));

  if (matchesLive) return ['diff', 'code'];
  if (st.state === 'active') return info.pair;
  if (st.state === 'warn') return info.station === 'briefing' ? ['off', 'off'] : [info.pair[0], 'security'];
  if (st.state === 'waiting') return ['idle', 'idle'];
  return ['off', 'idle'];
}

const BREAK_ROTATE_IDS = ['dispatcher', 'triage', 'records', 'tech'];

export function Precinct() {
  const [data, err] = useOfficePoll(2000);
  const nowMs = useSecondClock();
  const [roomId, setRoomId] = useState('office-day');
  const [selection, setSelection] = useState(null); // { kind: 'actor' | 'station', id: string }
  const [breakCycle, setBreakCycle] = useState(0);

  // Preload room backdrops once
  useEffect(() => {
    for (const id of ROOM_ORDER) {
      const img = new Image();
      img.src = ROOMS[id].bg;
    }
  }, []);

  // Preload character walk-cycle frames once cast arrives
  const castKey = (data?.actors || []).map(a => a.sprite).join(',');
  useEffect(() => {
    for (const a of data?.actors || []) preloadWalkSet(a.sprite);
  }, [castKey]);

  // Subtle idle drift cycle: every 26s while idle, shift who visits the break corner
  useEffect(() => {
    if (data?.run?.running) return;
    const t = setInterval(() => {
      if (!document.hidden) setBreakCycle(c => (c + 1) % 1000);
    }, 26000);
    return () => clearInterval(t);
  }, [data?.run?.running]);

  const room = ROOMS[roomId] || ROOMS['office-day'];
  const stations = data?.stations || [];
  const actors = data?.actors || [];
  const stMap = useMemo(() => Object.fromEntries(stations.map(s => [s.id, s])), [stations]);
  const incidentActive = !!data?.run?.error;
  const bursts = usePrecinctEffects(data);

  // Room status dot = highest severity among stations inside that room
  const roomStatus = useMemo(() => {
    const out = {};
    for (const id of ROOM_ORDER) out[id] = 'idle';
    for (const st of stations) {
      const cur = out[st.room] || 'idle';
      if ((PRIORITY[st.state] || 0) > (PRIORITY[cur] || 0)) out[st.room] = st.state;
    }
    return out;
  }, [stations]);

  // Compute target spot for every actor
  const targetActors = useMemo(() => {
    const isRunning = !!data?.run?.running;
    const driftingA = BREAK_ROTATE_IDS[breakCycle % BREAK_ROTATE_IDS.length];
    const driftingB = BREAK_ROTATE_IDS[(breakCycle + 1) % BREAK_ROTATE_IDS.length];
    let breakIdx = 0;

    return actors.map(actor => {
      const pos = STATION_POS[actor.station];
      const st = stMap[actor.station];
      const canBreak =
        !isRunning &&
        actor.mood === 'idle' &&
        !actor.task &&
        !actor.pausedUntil &&
        st?.state === 'idle' &&
        (actor.id === driftingA || actor.id === driftingB) &&
        breakIdx < BREAK_SPOTS.length;

      if (canBreak) {
        const spot = BREAK_SPOTS[(breakIdx++ + breakCycle) % BREAK_SPOTS.length];
        return {
          ...actor,
          targetRoom: 'lunch-room-day',
          targetX: spot.x,
          targetY: spot.y,
          targetFacing: spot.facing,
          targetZ: spot.z,
          inBreakCorner: true,
        };
      }
      return {
        ...actor,
        targetRoom: pos?.room || 'office-day',
        targetX: pos?.x ?? 50,
        targetY: pos?.y ?? 65,
        targetFacing: pos?.facing || 'front-left',
        targetZ: pos?.z ?? 60,
        inBreakCorner: false,
      };
    });
  }, [actors, stMap, data?.run?.running, breakCycle]);

  // Walking animation engine (single <=30 fps rAF loop, pauses when hidden)
  const walkersRef = useRef(new Map());
  const [animTick, setAnimTick] = useState(0);
  const frameNowRef = useRef(Date.now());

  useEffect(() => {
    const map = walkersRef.current;
    for (const a of targetActors) {
      const target = {
        room: a.targetRoom,
        x: a.targetX,
        y: a.targetY,
        facing: a.targetFacing,
        z: a.targetZ,
      };
      const existing = map.get(a.id);
      if (!existing) {
        // Initialize directly at destination so initial load never stampedes
        map.set(a.id, {
          room: target.room,
          x: target.x,
          y: target.y,
          facing: target.facing,
          z: target.z,
          stepping: false,
          path: [],
          _pathFor: null,
          target,
        });
      } else {
        existing.target = target;
      }
    }
  }, [targetActors]);

  useEffect(() => {
    let rafId = null;
    let lastTs = 0;
    let stopped = false;

    const loop = ts => {
      if (stopped) return;
      if (!document.hidden) {
        if (!lastTs) lastTs = ts;
        const delta = ts - lastTs;
        if (delta >= MAX_FPS_MS) {
          const dtSec = Math.min(0.12, delta / 1000);
          lastTs = ts;
          frameNowRef.current = Date.now();
          let anyChanged = false;
          for (const st of walkersRef.current.values()) {
            if (stepWalker(st, dtSec)) anyChanged = true;
          }
          if (anyChanged) setAnimTick(n => (n + 1) & 0x3fffffff);
        }
      } else {
        lastTs = 0;
      }
      rafId = requestAnimationFrame(loop);
    };

    rafId = requestAnimationFrame(loop);
    return () => {
      stopped = true;
      if (rafId) cancelAnimationFrame(rafId);
    };
  }, []);

  // Merge live walker coordinates with actor metadata
  const placedActors = useMemo(() => {
    return targetActors.map(a => {
      const w = walkersRef.current.get(a.id);
      return {
        ...a,
        room: w ? w.room : a.targetRoom,
        x: w ? w.x : a.targetX,
        y: w ? w.y : a.targetY,
        facing: w ? w.facing : a.targetFacing,
        z: w ? w.z : a.targetZ,
        stepping: w ? w.stepping : false,
      };
    });
  }, [targetActors, animTick]);

  const roomStations = stations.filter(s => s.room === roomId);
  const roomActors = placedActors.filter(a => a.room === roomId);
  const tickerEvents = useMemo(() => [...(data?.events || [])].reverse().slice(0, 30), [data?.events]);

  const selectedActor = selection?.kind === 'actor' ? placedActors.find(a => a.id === selection.id) : null;
  const selectedStation = selection?.kind === 'station' ? stMap[selection.id] : null;
  const meters = data?.meters || {};
  const live = data?.live || null;

  const selectStation = id => setSelection({ kind: 'station', id });
  const selectActor = id => setSelection({ kind: 'actor', id });

  // Active detective live diff HUD placement (Bullpen only)
  const liveIsHelium = /helium|hydrogen|agy/i.test(live?.model || '');
  const liveCoderActive = !!live?.active && live?.role !== 'reviewer' && !/claude/i.test(live?.model || '');
  const liveHudStation = liveCoderActive ? (liveIsHelium ? 'desk-helium' : 'desk-mimo') : null;
  const liveHudActorId = liveIsHelium ? 'helium' : 'mimo';

  const nextRunLabel = useMemo(() => {
    if (!data?.run?.next) return null;
    const t = new Date(data.run.next);
    if (!Number.isFinite(t.getTime())) return null;
    return t.toLocaleTimeString('en-GB', { timeZone: 'Asia/Kolkata', hour: '2-digit', minute: '2-digit' });
  }, [data?.run?.next]);

  return (
    <div className="precinct">
      {/* Top chrome bar */}
      <header className="pc-bar">
        <div className="pc-brand">
          <PrecinctBadgeSvg />
          <span>{data?.precinctName || 'Precinct 7777'}</span>
          <span className="sub">OSS Bot HQ</span>
        </div>

        <nav className="pc-rooms" aria-label="Precinct rooms">
          {ROOM_ORDER.map(id => (
            <button
              key={id}
              aria-pressed={roomId === id}
              onClick={() => setRoomId(id)}
              title={ROOMS[id].subtitle}
            >
              <span className={`pc-room-dot ${roomStatus[id] || 'idle'}`} aria-hidden="true" />
              {ROOMS[id].short}
            </button>
          ))}
        </nav>

        <div className="pc-meters">
          {incidentActive ? (
            <span className="pc-chip bad">● Incident active</span>
          ) : data?.run?.running ? (
            <span className="pc-chip good">● Shift active</span>
          ) : (
            <span className="pc-chip">
              Idle{nextRunLabel ? ` · next ${nextRunLabel}` : ''}
            </span>
          )}
          {meters.helium5h != null && (
            <span className={`pc-chip ${meters.heliumPaused ? 'warn' : ''}`} title="Gemini Helium quota (5h / weekly)">
              Helium {meters.helium5h}% · wk {meters.heliumWeekly ?? '—'}%
            </span>
          )}
          {meters.gpu && (
            <span className="pc-chip" title={meters.gpu.name}>
              GPU {meters.gpu.util}% · {meters.gpu.temp}°C
            </span>
          )}
          <span className={`pc-chip ${(meters.prsToday ?? 0) >= (meters.maxPrsPerDay ?? 4) ? 'warn' : ''}`}>
            PRs {meters.prsToday ?? 0}/{meters.maxPrsPerDay ?? 4} · Open {meters.openPrs ?? 0}/{meters.maxOpenBotPRs ?? 10}
          </span>
        </div>
      </header>

      {/* Main stage + side rail */}
      <div className="pc-body">
        <div className="pc-stage-wrap">
          {!data ? (
            <div className="empty" style={{ maxWidth: 420 }}>
              {err ? <><b>Can&apos;t reach /api/office.</b> Make sure <code>server.js</code> is running.</> : 'Loading Precinct 7777…'}
            </div>
          ) : (
            <>
              <div className="pc-room-banner">
                <b>{room.name}</b>
                <span>{room.subtitle}</span>
              </div>
              <div
                className={`pc-stage ${incidentActive ? 'incident' : ''}`}
                role="region"
                aria-label={`${room.name} room view`}
                style={{ '--pc-room-clip': room.clip }}
              >
              <img
                className="pc-bg"
                src={room.bg}
                alt={`${room.name} backdrop`}
                draggable={false}
                style={{ clipPath: room.clip }}
              />

              {/* Clickable doors connecting rooms via Corridor */}
              {room.doors.map((d, i) => (
                <button
                  key={i}
                  className="pc-door"
                  style={{ left: `${d.x}%`, top: `${d.y}%`, width: `${d.w}%`, height: `${d.h}%` }}
                  onClick={() => setRoomId(d.to)}
                  aria-label={`Enter ${d.label}`}
                >
                  <span className="pc-door-tag">→ {d.label}</span>
                </button>
              ))}

              {/* Room furniture sprites (standing desks get live SVG monitor overlays) */}
              {room.furniture.map(f => {
                const geom = roomId === 'office-day' ? deskGeomForSrc(f.src) : null;
                if (!geom) {
                  return (
                    <img
                      key={f.id}
                      className="pc-furn"
                      src={f.src}
                      alt=""
                      draggable={false}
                      style={{ left: `${f.x}%`, top: `${f.y}%`, width: `${f.w}%`, zIndex: f.z }}
                    />
                  );
                }
                const screens = deskScreensFor(f.id, stMap, live, liveCoderActive, incidentActive) || ['idle', 'idle'];
                const screensKey = screens.join(',');
                return (
                  <div
                    key={f.id}
                    className="pc-desk-wrap"
                    style={{ left: `${f.x}%`, top: `${f.y}%`, width: `${f.w}%`, zIndex: f.z }}
                  >
                    <DeskScreensSvg geometry={geom} screensKey={screensKey} layer="back" diff={live?.diff} />
                    <img src={f.src} alt="" draggable={false} />
                    <DeskScreensSvg geometry={geom} screensKey={screensKey} layer="front" diff={live?.diff} />
                  </div>
                );
              })}

              {/* Precinct code/CSS/SVG dressing props */}
              <PrecinctProps roomId={roomId} data={data} onSelectStation={selectStation} />

              {/* Real live diff + changed-file papers callout tethered to active detective's desk */}
              {roomId === 'office-day' && liveHudStation && (
                <LiveDeskHud
                  x={liveHudStation === 'desk-helium' ? 12.0 : 99.0}
                  y={liveHudStation === 'desk-helium' ? 84.5 : 85.0}
                  targetX={liveHudStation === 'desk-helium' ? 77.0 : 54.0}
                  targetY={liveHudStation === 'desk-helium' ? 63.5 : 75.5}
                  model={live?.model}
                  repo={live?.repo}
                  files={live?.files}
                  diff={live?.diff}
                  onInspect={() => selectActor(liveHudActorId)}
                />
              )}

              {/* Station nameplates (15 across all rooms) */}
              {roomStations.map(st => {
                const pos = STATION_POS[st.id];
                if (!pos) return null;
                const isSel = selection?.kind === 'station' && selection.id === st.id;
                return (
                  <button
                    key={st.id}
                    className={`pc-plate state-${st.state} ${isSel ? 'selected' : ''}`}
                    style={{ left: `${pos.lx}%`, top: `${pos.ly}%` }}
                    onClick={() => selectStation(st.id)}
                    title={`${st.num}. ${st.name}: ${st.detail}`}
                  >
                    <span className={`pc-plate-dot ${st.state}`} aria-hidden="true" />
                    {pos.plate}
                  </button>
                );
              })}

              {/* Animated cast members with walk cycle, moods, countdowns, Captain's raised hand & bell */}
              {roomActors.map(actor => {
                const isSel = selection?.kind === 'actor' && selection.id === actor.id;
                const eff = effectIconForActor(actor);
                const standing = spriteUrl(actor.sprite, actor.facing);
                const src = walkFrame(standing, actor.stepping, frameNowRef.current);
                const countdown = actor.mood === 'sleeping' ? formatCountdown(actor.pausedUntil, nowMs) : null;
                const bubbleText = countdown
                  ? `Zzz · ${countdown}`
                  : actor.bubble;
                const bubbleCls = actor.mood === 'alarm'
                  ? 'alarm'
                  : actor.mood === 'sleeping'
                    ? 'sleep'
                    : actor.mood === 'celebrate'
                      ? 'celebrate'
                      : '';
                const propSrc = incidentActive ? incidentPropForRole(actor.role) : null;
                const captainNeedsHand = actor.id === 'captain' && actor.mood === 'alarm';

                return (
                  <button
                    key={actor.id}
                    className={`pc-actor mood-${actor.mood} ${actor.stepping ? 'walking' : ''} ${isSel ? 'selected' : ''}`}
                    style={{ left: `${actor.x}%`, top: `${actor.y}%`, zIndex: actor.z }}
                    onClick={() => selectActor(actor.id)}
                    aria-label={`${actor.name} (${actor.role})`}
                  >
                    <div className="pc-actor-labels">
                      {eff && (
                        <img
                          className={`pc-actor-effect ${captainNeedsHand ? 'bell-ring' : ''}`}
                          src={eff}
                          alt=""
                          draggable={false}
                        />
                      )}
                      {captainNeedsHand && (
                        <span className="pc-hand-up" title="Needs your attention">Needs you!</span>
                      )}
                      {bubbleText && !captainNeedsHand && (
                        <span className={`pc-actor-bubble ${bubbleCls}`}>{bubbleText}</span>
                      )}
                      <span className="pc-actor-tag">{actor.name}</span>
                    </div>
                    <div className="pc-actor-body">
                      <img
                        className="sprite"
                        src={src}
                        alt={actor.name}
                        draggable={false}
                      />
                      {propSrc && !actor.stepping && (
                        <img
                          className={`pc-actor-prop ${actor.facing.endsWith('right') ? 'mirrored' : ''}`}
                          src={propSrc}
                          alt=""
                          draggable={false}
                        />
                      )}
                    </div>
                  </button>
                );
              })}

              {/* Event bursts & paper transfer animation */}
              <EffectBursts
                roomId={roomId}
                bursts={bursts}
                stations={stations}
                stationPos={STATION_POS}
              />

              {/* Incident mode overlay (red tint, spinning beacon, status screen, incident board, days sign) */}
              <IncidentOverlay
                roomId={roomId}
                active={incidentActive}
                run={data?.run}
                onSelectStation={selectStation}
              />
            </div>
            </>
          )}
        </div>

        {/* Right rail: Minimap + Inspector/Station card + Station roster */}
        <aside className="pc-rail" aria-label="Precinct inspector">
          <Minimap
            currentRoom={roomId}
            stations={stations}
            selectedStationId={selection?.kind === 'station' ? selection.id : null}
            onJumpRoom={setRoomId}
            onSelectStation={selectStation}
          />

          {selectedActor ? (
            <ActorCard
              actor={selectedActor}
              station={selectedActor.inBreakCorner ? { name: "Break Corner (Captain's Area)" } : stMap[selectedActor.station]}
              live={live}
              events={data?.events}
              nowMs={nowMs}
              onClose={() => setSelection(null)}
            />
          ) : selectedStation ? (
            <StationCard
              station={selectedStation}
              events={data?.events}
              onClose={() => setSelection(null)}
            />
          ) : (
            <div className="pc-card">
              <h3>All 15 stations</h3>
              <p className="pc-card-sub">Click any character, desk plate, or floor-plan dot to inspect.</p>
              <div className="pc-roster">
                {stations.map(st => {
                  const meta = STATE_META[st.state] || STATE_META.idle;
                  return (
                    <button
                      key={st.id}
                      className="pc-roster-btn"
                      onClick={() => {
                        setRoomId(st.room);
                        selectStation(st.id);
                      }}
                    >
                      <span className={`pc-plate-dot ${st.state}`} aria-hidden="true" />
                      <span>{st.num}. {st.name}</span>
                      <span className="meta">{meta.label}</span>
                    </button>
                  );
                })}
              </div>
            </div>
          )}
        </aside>
      </div>

      {/* Event ticker */}
      <div className="pc-ticker" aria-label="Recent precinct events">
        <span className="pc-ticker-label">Dispatch ticker</span>
        {tickerEvents.length ? tickerEvents.map((ev, i) => {
          const tone = EVENT_TONE[ev.type] || 'neutral';
          const stObj = stMap[ev.station];
          const stLabel = stObj?.name || ev.station;
          const jumpToStation = () => {
            if (stObj?.room) setRoomId(stObj.room);
            if (ev.station) selectStation(ev.station);
          };
          return (
            <span key={`${ev.at}-${i}`} className={`pc-ev ${tone}`} title={ev.text}>
              <time>{fmtIstTime(ev.at)}</time>
              <button className="pc-ev-st" onClick={jumpToStation} title={`Jump to ${stLabel}`}>
                {stLabel}
              </button>
              {ev.url ? (
                <a href={ev.url} target="_blank" rel="noreferrer">
                  {ev.text.slice(0, 72)} <ExternalLink size={10} style={{ verticalAlign: '-1px' }} />
                </a>
              ) : (
                <span>{ev.text.slice(0, 82)}</span>
              )}
            </span>
          );
        }) : (
          <span className="pc-ev">Waiting for bot.log events…</span>
        )}
      </div>

      {/* Footer attribution */}
      <footer className="pc-foot">
        <span>Precinct 7777 · live OSS bot pipeline view</span>
        <span>Pixel art and engine adapted from Claude Office (MIT)</span>
      </footer>
    </div>
  );
}
