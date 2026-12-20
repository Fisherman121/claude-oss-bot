import { useEffect, useMemo, useState } from 'react';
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

    const fetchOnce = () => {
      if (document.hidden) return;
      fetch('/api/office')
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
        .catch(() => {
          if (alive) setErr(true);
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
      } else {
        start();
      }
    };

    start();
    document.addEventListener('visibilitychange', onVis);
    return () => {
      alive = false;
      if (timer) clearInterval(timer);
      document.removeEventListener('visibilitychange', onVis);
    };
  }, [ms]);

  return [data, err];
}

function effectIconForActor(actor) {
  if (actor.mood === 'sleeping') return '/office/sprites/effects/sleeping.webp';
  if (actor.mood === 'alarm') return '/office/sprites/effects/fire.webp';
  if (actor.mood === 'celebrate') return '/office/sprites/effects/party.webp';
  if (actor.mood === 'working' && (actor.id === 'mimo' || actor.id === 'helium')) return '/office/sprites/effects/typing.webp';
  return null;
}

export function Precinct() {
  const [data, err] = useOfficePoll(2000);
  const [roomId, setRoomId] = useState('office-day');
  const [selection, setSelection] = useState(null); // { kind: 'actor' | 'station', id: string }

  // Preload room backdrops for crisp switching
  useEffect(() => {
    for (const id of ROOM_ORDER) {
      const img = new Image();
      img.src = ROOMS[id].bg;
    }
  }, []);

  const room = ROOMS[roomId] || ROOMS['office-day'];
  const stations = data?.stations || [];
  const actors = data?.actors || [];
  const stMap = useMemo(() => Object.fromEntries(stations.map(s => [s.id, s])), [stations]);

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

  // Position actors for Phase A: active/waiting/sleeping/warn/error stand at their station;
  // when the bot is idle, a couple of support officers take a coffee/water break in Captain's Area.
  const placedActors = useMemo(() => {
    let breakIdx = 0;
    const isRunning = !!data?.run?.running;
    return actors.map(actor => {
      const pos = STATION_POS[actor.station];
      const st = stMap[actor.station];
      const goBreak =
        !isRunning &&
        actor.mood === 'idle' &&
        !actor.task &&
        st?.state === 'idle' &&
        (actor.id === 'dispatcher' || actor.id === 'triage') &&
        breakIdx < BREAK_SPOTS.length;

      if (goBreak) {
        const spot = BREAK_SPOTS[breakIdx++];
        return { ...actor, room: 'lunch-room-day', x: spot.x, y: spot.y, facing: spot.facing, z: spot.z, inBreakCorner: true };
      }
      return {
        ...actor,
        room: pos?.room || 'office-day',
        x: pos?.x ?? 50,
        y: pos?.y ?? 65,
        facing: pos?.facing || 'front-left',
        z: pos?.z ?? 60,
        inBreakCorner: false,
      };
    });
  }, [actors, stMap, data?.run?.running]);

  const roomStations = stations.filter(s => s.room === roomId);
  const roomActors = placedActors.filter(a => a.room === roomId);
  const tickerEvents = useMemo(() => [...(data?.events || [])].reverse().slice(0, 30), [data?.events]);

  const selectedActor = selection?.kind === 'actor' ? placedActors.find(a => a.id === selection.id) : null;
  const selectedStation = selection?.kind === 'station' ? stMap[selection.id] : null;
  const meters = data?.meters || {};

  const selectStation = id => setSelection({ kind: 'station', id });
  const selectActor = id => setSelection({ kind: 'actor', id });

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
          {data?.run?.running ? (
            <span className="pc-chip good">● Shift active</span>
          ) : data?.run?.error ? (
            <span className="pc-chip bad">● Error</span>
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
            <div className="pc-stage" role="region" aria-label={`${room.name} room view`}>
              <img className="pc-bg" src={room.bg} alt={`${room.name} backdrop`} draggable={false} />

              <div className="pc-room-banner">
                <b>{room.name}</b>
                <span>{room.subtitle}</span>
              </div>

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

              {/* Room furniture sprites */}
              {room.furniture.map(f => (
                <img
                  key={f.id}
                  className="pc-furn"
                  src={f.src}
                  alt=""
                  draggable={false}
                  style={{ left: `${f.x}%`, top: `${f.y}%`, width: `${f.w}%`, zIndex: f.z }}
                />
              ))}

              {/* Precinct code/CSS/SVG dressing props */}
              <PrecinctProps roomId={roomId} data={data} onSelectStation={selectStation} />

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

              {/* Standing cast members (Phase A: static at stations or break corner) */}
              {roomActors.map(actor => {
                const isSel = selection?.kind === 'actor' && selection.id === actor.id;
                const eff = effectIconForActor(actor);
                const bubbleCls = actor.mood === 'alarm'
                  ? 'alarm'
                  : actor.mood === 'sleeping'
                    ? 'sleep'
                    : actor.mood === 'celebrate'
                      ? 'celebrate'
                      : '';
                return (
                  <button
                    key={actor.id}
                    className={`pc-actor ${isSel ? 'selected' : ''}`}
                    style={{ left: `${actor.x}%`, top: `${actor.y}%`, zIndex: actor.z }}
                    onClick={() => selectActor(actor.id)}
                    aria-label={`${actor.name} (${actor.role})`}
                  >
                    {eff && <img className="pc-actor-effect" src={eff} alt="" draggable={false} />}
                    {actor.bubble && <span className={`pc-actor-bubble ${bubbleCls}`}>{actor.bubble}</span>}
                    <span className="pc-actor-tag">{actor.name}</span>
                    <img
                      className="sprite"
                      src={spriteUrl(actor.sprite, actor.facing)}
                      alt={actor.name}
                      draggable={false}
                    />
                  </button>
                );
              })}
            </div>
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
              station={selectedActor.inBreakCorner ? { name: 'Break Corner (Captain\'s Area)' } : stMap[selectedActor.station]}
              live={data?.live}
              events={data?.events}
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
          return (
            <span key={`${ev.at}-${i}`} className={`pc-ev ${tone}`} title={ev.text}>
              <time>{fmtIstTime(ev.at)}</time>
              <b>{ev.station}</b>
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
