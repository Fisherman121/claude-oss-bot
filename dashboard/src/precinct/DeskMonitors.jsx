// DeskMonitors.jsx — Slanted SVG desk monitors with real live diff scrolling & file papers.
// Geometry & animation adapted from Claude Office src/screens.ts & DeskScreens.tsx (MIT).

import React, { useId, useMemo } from 'react';

const REDUCED_MOTION =
  typeof window !== 'undefined' &&
  window.matchMedia?.('(prefers-reduced-motion: reduce)').matches;

function mirrorAffine(m, w) {
  return { a: -m.a, b: m.b, c: -m.c, d: m.d, e: w - m.e, f: m.f };
}

const LAPTOP = { a: 0.82, b: -0.29, c: 0.09, d: 0.65, e: 64, f: 291 };
const KEYBOARD = { a: 1.35, b: -0.75, c: 0.4, d: 0.22, e: 245, f: 365 };

export const DESK_GEOMETRY = {
  'standing-desk-left-front': {
    w: 580,
    h: 728,
    screens: [
      { x0: 69, y0: 142, x1: 221, y1: 70, h: 111 },
      { x0: 258, y0: 55, x1: 439, y1: 23, h: 108 },
    ],
    laptop: LAPTOP,
    keyboard: KEYBOARD,
  },
  'standing-desk-right-front': {
    w: 580,
    h: 728,
    screens: [
      { x0: 140, y0: 23, x1: 321, y1: 55, h: 108 },
      { x0: 358, y0: 70, x1: 510, y1: 142, h: 111 },
    ],
    laptop: mirrorAffine(LAPTOP, 580),
    keyboard: mirrorAffine(KEYBOARD, 580),
  },
  'standing-desk-left-rear': {
    w: 577,
    h: 703,
    screens: [],
    glow: { cx: 337, cy: 165, rx: 210, ry: 140 },
  },
  'standing-desk-right-rear': {
    w: 576,
    h: 704,
    screens: [],
    glow: { cx: 240, cy: 165, rx: 210, ry: 140 },
  },
};

// Map Bullpen desk furniture ids (from layout.js) to their station id and default busy screen pair
export const DESK_STATION_MAP = {
  'd-dispatch':  { station: 'dispatch',    pair: ['search', 'code'] },
  'd-briefing':  { station: 'briefing',    pair: ['chat', 'code'] },
  'd-triage':    { station: 'triage',      pair: ['data', 'chart'] },
  'd-supply':    { station: 'supply',      pair: ['terminal', 'pipeline'] },
  'd-forensics': { station: 'forensics',   pair: ['code', 'tests'] },
  'd-front':     { station: 'front-desk',  pair: ['mail', 'pipeline'] },
  'd-helium':    { station: 'desk-helium', pair: ['diff', 'code'] },
  'd-mimo':      { station: 'desk-mimo',   pair: ['diff', 'code'] },
  'd-sergeant':  { station: 'sergeant',    pair: ['diff', 'tests'] },
};

export function middleEllipsis(p, max = 34) {
  const s = String(p || '');
  if (s.length <= max) return s;
  const parts = s.split('/');
  const file = parts.pop() || s;
  if (file.length >= max - 2) return '…' + file.slice(-(max - 1));
  const budget = max - file.length - 2; // room for prefix + '/…/'
  const prefix = parts.join('/');
  return `${prefix.slice(0, Math.max(4, budget))}…/${file}`;
}

export function deskGeomForSrc(src) {
  for (const key of Object.keys(DESK_GEOMETRY)) {
    if (src && src.includes(key)) return DESK_GEOMETRY[key];
  }
  return null;
}

const GLOW = {
  bug: '#ef4444',
  security: '#facc15',
  code: '#60a5fa',
  terminal: '#4ade80',
  diff: '#4ade80',
  tests: '#4ade80',
  pipeline: '#facc15',
  chart: '#38bdf8',
  data: '#0ea5e9',
  chat: '#a78bfa',
  search: '#fbbf24',
  mail: '#e2e8f0',
};

const CODE = [
  [0, 46, '#c4b5fd'], [1, 60, '#7dd3fc'], [2, 38, '#86efac'], [2, 52, '#e2e8f0'],
  [1, 24, '#fca5a5'], [0, 18, '#c4b5fd'], [0, 56, '#64748b'], [0, 40, '#c4b5fd'],
  [1, 66, '#7dd3fc'], [2, 30, '#fde68a'], [1, 44, '#e2e8f0'], [0, 14, '#c4b5fd'],
];
const TERMINAL = [
  [0, 40, '#4ade80'], [0, 70, '#94a3b8'], [0, 58, '#94a3b8'], [0, 30, '#4ade80'],
  [0, 64, '#64748b'], [0, 22, '#22c55e'], [0, 48, '#4ade80'], [0, 76, '#94a3b8'],
  [0, 36, '#64748b'], [0, 52, '#4ade80'], [0, 26, '#22c55e'], [0, 60, '#94a3b8'],
];
const FALLBACK_DIFF = [
  [0, 50, '#94a3b8', null], [0, 62, '#fca5a5', '#3f1d1d'], [0, 58, '#86efac', '#123222'],
  [0, 44, '#86efac', '#123222'], [0, 30, '#94a3b8', null], [1, 40, '#fca5a5', '#3f1d1d'],
  [1, 66, '#86efac', '#123222'], [0, 20, '#94a3b8', null], [0, 48, '#94a3b8', null],
  [1, 56, '#86efac', '#123222'], [0, 34, '#94a3b8', null], [0, 52, '#86efac', '#123222'],
];

const GAP = 8;

function faceMatrix(q) {
  return `matrix(${(q.x1 - q.x0) / 100} ${(q.y1 - q.y0) / 100} 0 ${q.h / 100} ${q.x0} ${q.y0})`;
}

const affine = m => `matrix(${m.a} ${m.b} ${m.c} ${m.d} ${m.e} ${m.f})`;

function parseDiffToLines(diff) {
  if (!diff) return null;
  const raw = diff.split('\n').slice(0, 60);
  const out = [];
  for (const line of raw) {
    if (line.startsWith('diff --git ') || line.startsWith('+++ ') || line.startsWith('--- ')) {
      out.push({ kind: 'hdr', text: line.replace(/^(diff --git a\/|\+\+\+ b\/|--- a\/)/, '').slice(0, 20) });
    } else if (line.startsWith('@@')) {
      out.push({ kind: 'hunk', text: line.slice(0, 18) });
    } else if (line.startsWith('+')) {
      out.push({ kind: 'add', text: line.slice(0, 20) });
    } else if (line.startsWith('-')) {
      out.push({ kind: 'del', text: line.slice(0, 20) });
    } else if (line.trim()) {
      out.push({ kind: 'ctx', text: line.slice(0, 20) });
    }
    if (out.length >= 26) break;
  }
  return out.length ? out : null;
}

function Lines({ lines, dur, dim = false }) {
  const period = lines.length * GAP;
  return (
    <g opacity={dim ? 0.35 : 1}>
      {!REDUCED_MOTION && (
        <animateTransform attributeName="transform" type="translate" from="0 0" to={`0 ${-period}`} dur={dur} repeatCount="indefinite" />
      )}
      {[...lines, ...lines].map(([indent, w, colour, bg], i) => (
        <g key={i}>
          {bg && <rect x={0} y={4 + i * GAP} width={100} height={GAP} fill={bg} />}
          <rect x={6 + indent * 7} y={6 + i * GAP} width={w * 0.8} height={4} fill={colour} />
        </g>
      ))}
    </g>
  );
}

function RealDiffScreen({ diffLines }) {
  const lineH = 9.5;
  const period = diffLines.length * lineH;
  const dur = `${Math.max(4, diffLines.length * 0.42).toFixed(1)}s`;
  return (
    <>
      <rect width={100} height={100} fill="#0d1117" />
      <g>
        {!REDUCED_MOTION && (
          <animateTransform attributeName="transform" type="translate" from="0 0" to={`0 ${-period}`} dur={dur} repeatCount="indefinite" />
        )}
        {[...diffLines, ...diffLines].map((row, i) => {
          const y = i * lineH;
          const bg =
            row.kind === 'add' ? '#123222'
              : row.kind === 'del' ? '#3f1d1d'
                : row.kind === 'hdr' ? '#1f2a44'
                  : row.kind === 'hunk' ? '#1b2638'
                    : null;
          const fg =
            row.kind === 'add' ? '#86efac'
              : row.kind === 'del' ? '#fca5a5'
                : row.kind === 'hdr' ? '#fde68a'
                  : row.kind === 'hunk' ? '#7dd3fc'
                    : '#94a3b8';
          return (
            <g key={i}>
              {bg && <rect x={0} y={y} width={100} height={lineH} fill={bg} />}
              <text
                x={3}
                y={y + 7}
                fill={fg}
                fontSize="6.4"
                fontFamily="IBM Plex Mono, monospace"
                fontWeight={row.kind === 'hdr' ? '700' : '400'}
              >
                {row.text}
              </text>
            </g>
          );
        })}
      </g>
    </>
  );
}

function TestsScreen() {
  return (
    <>
      <rect width={100} height={100} fill="#0b1220" />
      {[56, 40, 66, 30, 50, 44].map((w, i) => {
        const t = 0.08 + i * 0.12;
        return (
          <g key={i}>
            <rect x={8} y={8 + i * 12} width={7} height={7} fill="#22c55e">
              {!REDUCED_MOTION && (
                <animate attributeName="fill" values="#475569;#475569;#22c55e;#22c55e" keyTimes={`0;${t};${t + 0.02};1`} dur="4s" repeatCount="indefinite" />
              )}
            </rect>
            <rect x={20} y={9.5 + i * 12} width={w} height={4} fill="#94a3b8" />
          </g>
        );
      })}
      <rect x={8} y={84} width={84} height={7} fill="#1e293b" />
      <rect x={8} y={84} width={84} height={7} fill="#22c55e">
        {!REDUCED_MOTION && (
          <animate attributeName="width" values="0;84;84" keyTimes="0;0.85;1" dur="4s" repeatCount="indefinite" />
        )}
      </rect>
    </>
  );
}

function SecurityScreen() {
  return (
    <>
      <rect width={100} height={100} fill="#1c1607" />
      {!REDUCED_MOTION && (
        <rect x={0} width={100} height={5} fill="#facc15" opacity={0.25}>
          <animate attributeName="y" values="-5;100" dur="2.2s" repeatCount="indefinite" />
        </rect>
      )}
      <polygon points="50,14 84,80 16,80" fill="#facc15" stroke="#0a0a0a" strokeWidth={4} strokeLinejoin="round" />
      <rect x={46} y={34} width={8} height={26} fill="#0a0a0a" />
      <rect x={46} y={65} width={8} height={8} fill="#0a0a0a" />
    </>
  );
}

function ChartScreen() {
  const loops = ['20;55;35;70;20', '50;30;65;40;50', '35;70;45;25;35', '60;40;20;55;60', '25;45;75;50;25', '45;65;30;60;45'];
  return (
    <>
      <rect width={100} height={100} fill="#0b1220" />
      <line x1={8} y1={8} x2={8} y2={88} stroke="#475569" strokeWidth={2} />
      <line x1={8} y1={88} x2={94} y2={88} stroke="#475569" strokeWidth={2} />
      {loops.map((v, i) => {
        const first = Number(v.split(';')[0]);
        return (
          <rect key={i} x={14 + i * 13} y={88 - first} width={8} height={first} fill={i === 5 ? '#f472b6' : '#38bdf8'}>
            {!REDUCED_MOTION && <animate attributeName="height" values={v} dur="3s" repeatCount="indefinite" />}
            {!REDUCED_MOTION && <animate attributeName="y" values={v.split(';').map(h => 88 - Number(h)).join(';')} dur="3s" repeatCount="indefinite" />}
          </rect>
        );
      })}
    </>
  );
}

function SearchScreen() {
  return (
    <>
      <rect width={100} height={100} fill="#0b1220" />
      {[0, 1, 2, 3, 4, 5, 6].map(i => (
        <g key={i}>
          <rect x={8} y={10 + i * 11} width={5} height={6} fill={i % 3 ? '#64748b' : '#fbbf24'} />
          <rect x={17} y={11 + i * 11} width={[40, 56, 32, 48, 60, 28, 44][i]} height={4} fill="#94a3b8" />
        </g>
      ))}
      <g>
        {!REDUCED_MOTION && <animateTransform attributeName="transform" type="translate" values="0 0;0 20;0 40;0 15;0 0" dur="4s" repeatCount="indefinite" />}
        <circle cx={78} cy={22} r={7} fill="none" stroke="#fbbf24" strokeWidth={2.5} />
        <line x1={83} y1={27} x2={90} y2={34} stroke="#fbbf24" strokeWidth={3} strokeLinecap="round" />
      </g>
    </>
  );
}

function ScreenFace({ q, mode, clipId, diffLines }) {
  if (!mode || mode === 'idle') return null;
  let body;
  switch (mode) {
    case 'off':
      body = <rect width={100} height={100} fill="#0b1018" opacity={0.78} />;
      break;
    case 'diff':
      body = diffLines ? <RealDiffScreen diffLines={diffLines} /> : <><rect width={100} height={100} fill="#0d1117" /><Lines lines={FALLBACK_DIFF} dur="4.6s" /></>;
      break;
    case 'code':
      body = <><rect width={100} height={100} fill="#0d1526" /><Lines lines={CODE} dur="3.6s" /></>;
      break;
    case 'terminal':
    case 'pipeline':
      body = <><rect width={100} height={100} fill="#050805" /><Lines lines={TERMINAL} dur="2.6s" /></>;
      break;
    case 'tests':
      body = <TestsScreen />;
      break;
    case 'security':
      body = <SecurityScreen />;
      break;
    case 'chart':
    case 'data':
      body = <ChartScreen />;
      break;
    case 'search':
      body = <SearchScreen />;
      break;
    case 'bug':
      body = (
        <>
          <rect width={100} height={100} fill="#7f1d1d">
            {!REDUCED_MOTION && <animate attributeName="fill" values="#7f1d1d;#dc2626" dur="1s" calcMode="discrete" repeatCount="indefinite" />}
          </rect>
          <Lines lines={CODE} dur="3.6s" dim />
        </>
      );
      break;
    default:
      body = <><rect width={100} height={100} fill="#0d1526" /><Lines lines={CODE} dur="4s" /></>;
  }
  return (
    <g transform={faceMatrix(q)} clipPath={`url(#${clipId})`}>
      <clipPath id={clipId}><rect x={0} y={0} width={100} height={100} /></clipPath>
      {body}
    </g>
  );
}

export const DeskScreensSvg = React.memo(function DeskScreensSvg({ geometry: g, screensKey, layer, diff }) {
  const id = useId().replace(/:/g, '');
  const screens = useMemo(() => (screensKey ? screensKey.split(',') : ['idle', 'idle']), [screensKey]);
  const diffLines = useMemo(() => (screens.includes('diff') ? parseDiffToLines(diff) : null), [diff, screens]);
  const isBug = screens[0] === 'bug';
  const glowColor = GLOW[isBug ? 'bug' : screens.find(m => GLOW[m]) || ''];

  if (layer === 'back' && !(g.glow && glowColor)) return null;
  if (layer === 'front' && !g.screens.length) return null;

  return (
    <svg
      viewBox={`0 0 ${g.w} ${g.h}`}
      preserveAspectRatio="none"
      shapeRendering="crispEdges"
      aria-hidden="true"
      style={{
        position: 'absolute',
        inset: 0,
        width: '100%',
        height: '100%',
        pointerEvents: 'none',
        overflow: 'visible',
        zIndex: layer === 'back' ? 0 : 2,
      }}
    >
      {layer === 'back' && g.glow && glowColor && (
        <>
          <defs>
            <radialGradient id={`${id}-glow`}>
              <stop offset="0%" stopColor={glowColor} stopOpacity={0.75} />
              <stop offset="100%" stopColor={glowColor} stopOpacity={0} />
            </radialGradient>
          </defs>
          <ellipse cx={g.glow.cx} cy={g.glow.cy} rx={g.glow.rx} ry={g.glow.ry} fill={`url(#${id}-glow)`}>
            {!REDUCED_MOTION && (isBug
              ? <animate attributeName="opacity" values="1;0.2" dur="1s" calcMode="discrete" repeatCount="indefinite" />
              : <animate attributeName="opacity" values="0.55;1;0.55" dur="2.4s" repeatCount="indefinite" />)}
          </ellipse>
        </>
      )}
      {layer === 'front' && (
        <>
          {g.screens.map((q, i) => (
            <ScreenFace
              key={i}
              q={q}
              mode={screens[Math.min(i, screens.length - 1)]}
              clipId={`${id}-s${i}`}
              diffLines={i === 0 ? diffLines : null}
            />
          ))}
          {g.laptop && screens[0] && screens[0] !== 'idle' && screens[0] !== 'off' && (
            <g transform={affine(g.laptop)}>
              <rect width={100} height={100} fill={isBug ? '#b91c1c' : '#0d1526'} />
              {[20, 44, 68].map((y, i) => (
                <rect key={y} x={10} y={y} width={[66, 48, 58][i]} height={10} fill={glowColor || '#60a5fa'} opacity={0.8} />
              ))}
            </g>
          )}
          {g.keyboard && screens[0] && !['off', 'idle', 'bug'].includes(screens[0]) && !REDUCED_MOTION && (
            <g transform={affine(g.keyboard)}>
              {[[18, 30, '0.9s'], [42, 55, '0.7s'], [66, 25, '1.1s'], [30, 70, '0.8s']].map(([x, y, dur]) => (
                <rect key={`${x}-${y}`} x={x} y={y} width={9} height={14} fill="#e2e8f0" opacity={0}>
                  <animate attributeName="opacity" values="0;0.85;0;0" keyTimes="0;0.1;0.3;1" dur={dur} repeatCount="indefinite" />
                </rect>
              ))}
            </g>
          )}
        </>
      )}
    </svg>
  );
});

/**
 * Light-framed live diff callout tethered by an SVG leader line to the active detective's desk monitor.
 * Only the inner diff viewport is dark (matching the desk monitor aesthetic).
 */
export function LiveDeskHud({ x, y, targetX, targetY, model, repo, files, diff, onInspect }) {
  const previewLines = useMemo(() => {
    if (!diff) return [];
    return diff
      .split('\n')
      .filter(l => l.startsWith('diff --git ') || l.startsWith('+++ b/') || l.startsWith('@@') || l.startsWith('+') || l.startsWith('-'))
      .filter(l => !l.startsWith('+++ /dev/null') && !l.startsWith('--- '))
      .slice(0, 5);
  }, [diff]);

  const tx = targetX ?? x;
  const ty = targetY ?? y;

  return (
    <>
      <svg className="pc-leader-svg" viewBox="0 0 100 100" preserveAspectRatio="none" aria-hidden="true">
        <line x1={x} y1={y} x2={tx} y2={ty} />
        <circle cx={tx} cy={ty} r="0.85" />
      </svg>
      <div
        className="pc-live-hud"
        style={{ left: `${x}%`, top: `${y}%` }}
        onClick={onInspect}
        onKeyDown={e => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); onInspect(); } }}
        role="button"
        tabIndex={0}
        title="Click to inspect active coder and full diff"
      >
        <div className="pc-live-hud-head">
          <span className="pc-live-dot" />
          <b>{model || 'LIVE DIFF'}</b>
          {repo && <span className="repo">{repo.split('/').pop()}</span>}
        </div>
        {previewLines.length > 0 ? (
          <div className="pc-live-hud-diff">
            {previewLines.map((l, i) => {
              const isHdr = l.startsWith('diff --git') || l.startsWith('+++ b/');
              const cls = isHdr
                ? 'hdr'
                : l.startsWith('@@')
                  ? 'hunk'
                  : l.startsWith('+')
                    ? 'ins'
                    : 'rem';
              const raw = l.startsWith('diff --git ')
                ? l.replace(/^diff --git a\/.+ b\//, '')
                : l.startsWith('+++ b/')
                  ? l.slice(6)
                  : l;
              const txt = isHdr ? middleEllipsis(raw, 34) : raw.slice(0, 38);
              return <div key={i} className={cls} title={raw}>{txt}</div>;
            })}
          </div>
        ) : (
          <div className="pc-live-hud-empty">Analyzing workspace…</div>
        )}
        {files?.length > 0 && (
          <div className="pc-live-papers">
            {files.slice(0, 2).map(f => {
              const name = f.path.split('/').pop();
              return (
                <span key={f.path} className="pc-paper-chip" title={f.path}>
                  <span className="pc-paper-name">{middleEllipsis(name, 20)}</span>
                  <em>+{f.add}</em>
                  <i>−{f.del}</i>
                </span>
              );
            })}
            {files.length > 2 && <span className="pc-paper-chip">+{files.length - 2} more</span>}
          </div>
        )}
      </div>
    </>
  );
}
