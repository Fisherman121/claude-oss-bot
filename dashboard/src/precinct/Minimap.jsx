import { STATION_POS } from './layout.js';

const MAP_ROOMS = [
  { id: 'meeting-room-day', label: 'Review',  x: 4,  y: 12, w: 28, h: 34 },
  { id: 'server-room-day',  label: 'Servers', x: 34, y: 6,  w: 22, h: 24 },
  { id: 'corridor-day',     label: 'Hub',     x: 34, y: 34, w: 22, h: 42 },
  { id: 'lunch-room-day',   label: 'Captain', x: 4,  y: 52, w: 28, h: 36 },
  { id: 'office-day',       label: 'Bullpen', x: 58, y: 16, w: 38, h: 72 },
];

export function Minimap({ currentRoom, stations, selectedStationId, onJumpRoom, onSelectStation }) {
  return (
    <div className="pc-card" style={{ padding: '10px 12px' }}>
      <h3 style={{ marginBottom: 6 }}>
        <span>Floor plan</span>
        <span className="right" style={{ fontSize: 11, fontWeight: 400, color: 'var(--ink-3)' }}>15 stations</span>
      </h3>
      <svg className="pc-minimap-svg" viewBox="0 0 100 94" role="img" aria-label="Precinct 7777 floor plan minimap">
        {/* corridor doorway connectors */}
        <g stroke="#b6b0a3" strokeWidth="1.8">
          <line x1="32" y1="36" x2="34" y2="36" />
          <line x1="45" y1="30" x2="45" y2="34" />
          <line x1="32" y1="64" x2="34" y2="64" />
          <line x1="56" y1="54" x2="58" y2="54" />
        </g>

        {MAP_ROOMS.map(r => (
          <g key={r.id}>
            <rect
              className={`pc-mm-room ${currentRoom === r.id ? 'cur' : ''}`}
              x={r.x}
              y={r.y}
              width={r.w}
              height={r.h}
              rx={2.5}
              onClick={() => onJumpRoom(r.id)}
            />
            <text className="pc-mm-lbl" x={r.x + 2.5} y={r.y + 6}>{r.label}</text>
          </g>
        ))}

        {(stations || []).map(st => {
          const p = STATION_POS[st.id];
          if (!p) return null;
          return (
            <circle
              key={st.id}
              className={`pc-mm-dot ${st.state || 'idle'} ${selectedStationId === st.id ? 'sel' : ''}`}
              cx={p.mx}
              cy={p.my}
              r={selectedStationId === st.id ? 3.2 : 2.5}
              onClick={() => {
                onJumpRoom(st.room);
                onSelectStation(st.id);
              }}
            >
              <title>{st.num}. {st.name} — {st.state}</title>
            </circle>
          );
        })}
      </svg>
    </div>
  );
}
