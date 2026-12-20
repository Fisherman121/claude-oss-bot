import { STATION_POS } from './layout.js';

const MAP_ROOMS = [
  { id: 'meeting-room-day', label: 'Review',  x: 3,  y: 11, w: 30, h: 35 },
  { id: 'server-room-day',  label: 'Servers', x: 35, y: 4,  w: 23, h: 25 },
  { id: 'corridor-day',     label: 'Hub',     x: 35, y: 33, w: 23, h: 46 },
  { id: 'lunch-room-day',   label: 'Captain', x: 3,  y: 51, w: 30, h: 39 },
  { id: 'office-day',       label: 'Bullpen', x: 60, y: 12, w: 37, h: 78 },
];

export function Minimap({ currentRoom, stations, selectedStationId, onJumpRoom, onSelectStation }) {
  return (
    <div className="pc-card pc-mm-card">
      <h3 style={{ marginBottom: 6 }}>
        <span>Floor plan</span>
        <span className="right" style={{ fontSize: 11.5, fontWeight: 400, color: 'var(--ink-3)' }}>15 stations</span>
      </h3>
      <div className="pc-minimap-wrap" role="region" aria-label="Precinct 7777 floor plan minimap">
        <svg className="pc-minimap-svg" viewBox="0 0 100 94" preserveAspectRatio="none" aria-hidden="true">
          {/* corridor doorway connectors */}
          <g stroke="#b6b0a3" strokeWidth="2">
            <line x1="33" y1="36" x2="35" y2="36" />
            <line x1="46.5" y1="29" x2="46.5" y2="33" />
            <line x1="33" y1="64" x2="35" y2="64" />
            <line x1="58" y1="54" x2="60" y2="54" />
          </g>
        </svg>

        {MAP_ROOMS.map(r => (
          <button
            key={r.id}
            type="button"
            className={`pc-mm-room-btn ${currentRoom === r.id ? 'cur' : ''}`}
            style={{ left: `${r.x}%`, top: `${(r.y / 94) * 100}%`, width: `${r.w}%`, height: `${(r.h / 94) * 100}%` }}
            onClick={() => onJumpRoom(r.id)}
            aria-label={`Open ${r.label}`}
          >
            <span className="pc-mm-lbl">{r.label}</span>
          </button>
        ))}

        {(stations || []).map(st => {
          const p = STATION_POS[st.id];
          if (!p) return null;
          return (
            <button
              key={st.id}
              type="button"
              className={`pc-mm-dot-btn ${st.state || 'idle'} ${selectedStationId === st.id ? 'sel' : ''}`}
              style={{ left: `${p.mx}%`, top: `${(p.my / 94) * 100}%` }}
              onClick={() => {
                onJumpRoom(st.room);
                onSelectStation(st.id);
              }}
              title={`${st.num}. ${st.name} — ${st.state}`}
              aria-label={`Station ${st.num}: ${st.name} (${st.state})`}
            />
          );
        })}
      </div>
    </div>
  );
}
