// Precinct 7777 room geometry, silhouette clip paths, furniture, doors, 15 stations, and cast spots.
// Coordinates are percentages (0–100) of the 1508 x 1126 isometric room art
// (adapted from Claude Office rooms.ts, MIT).

import helperFrontLeft from './helper-front-left.png';

export const ROOM_ORDER = [
  'office-day',
  'meeting-room-day',
  'corridor-day',
  'lunch-room-day',
  'server-room-day',
];

// Exact outer hexagon silhouette of each 1508x1126 room backdrop, removing baked navy corners.
export const ROOM_CLIP = {
  'office-day':       'polygon(43.35% 1.86%, 96.68% 31.63%, 96.68% 64.75%, 53.85% 95.72%, 2.06% 63.62%, 2.06% 28.75%)',
  'meeting-room-day': 'polygon(43.19% 2.02%, 96.95% 31.93%, 96.95% 64.56%, 53.82% 95.63%, 2.06% 63.74%, 2.06% 28.72%)',
  'corridor-day':     'polygon(43.20% 1.75%, 97.15% 31.84%, 97.15% 68.60%, 54.09% 97.80%, 2.06% 66.69%, 2.06% 28.39%)',
  'lunch-room-day':   'polygon(43.15% 1.99%, 96.68% 31.91%, 96.68% 64.70%, 53.63% 95.58%, 2.06% 63.78%, 2.06% 28.78%)',
  'server-room-day':  'polygon(43.21% 1.98%, 96.88% 31.77%, 96.88% 65.98%, 53.70% 96.37%, 2.06% 64.88%, 2.06% 28.50%)',
};

// Y-sorted z-index helper so closer (lower-on-screen) objects always render in front.
const zy = y => Math.round(y * 10);

export const ROOMS = {
  'office-day': {
    id: 'office-day',
    name: 'Bullpen',
    short: 'Bullpen',
    subtitle: 'Intake, planning, coding desks, forensics & gates',
    bg: '/office/rooms/office-day.webp',
    clip: ROOM_CLIP['office-day'],
    furniture: [
      // 3 · Records — filing cabinets (upper center)
      { id: 'f-rec-1', src: '/office/sprites/furniture/filling-closed.webp', x: 42.0, y: 44.0, w: 5.5, z: zy(44.0) },
      { id: 'f-rec-2', src: '/office/sprites/furniture/filling-open.webp',   x: 46.5, y: 46.5, w: 5.5, z: zy(46.5) },
      // 5 · Briefing — planner desk (back right)
      { id: 'd-briefing', src: '/office/sprites/furniture/standing-desk-left-front.webp', x: 56.5, y: 48.0, w: 9.6, z: zy(48.0) },
      // 2 · Dispatch — intake desk (back left near windows)
      { id: 'd-dispatch', src: '/office/sprites/furniture/standing-desk-left-front.webp', x: 25.0, y: 54.0, w: 9.6, z: zy(54.0) },
      // 6 · Supply — bench desk (mid right near printer/credenza)
      { id: 'd-supply',   src: '/office/sprites/furniture/standing-desk-right-front.webp', x: 75.5, y: 55.5, w: 9.6, z: zy(55.5) },
      // 4 · Triage — scoring desk (mid left)
      { id: 'd-triage',   src: '/office/sprites/furniture/standing-desk-right-front.webp', x: 37.0, y: 59.0, w: 9.6, z: zy(59.0) },
      // 10 · Sergeant — gates desk (center right, well above Det. Mimo)
      { id: 'd-sergeant', src: '/office/sprites/furniture/standing-desk-left-front.webp',  x: 64.0, y: 60.5, w: 9.6, z: zy(60.5) },
      // 1 · Front Desk — reception/run control desk (lower left, inside floor)
      { id: 'd-front',    src: '/office/sprites/furniture/standing-desk-right-front.webp', x: 29.0, y: 68.5, w: 9.6, z: zy(68.5) },
      // 8 · Det. Helium — OWN dedicated desk (right side, clearly separated from Mimo)
      { id: 'd-helium',   src: '/office/sprites/furniture/standing-desk-right-front.webp', x: 77.0, y: 69.0, w: 10.4, z: zy(69.0) },
      // 9 · Forensics — test runner desk (lower center-left)
      { id: 'd-forensics', src: '/office/sprites/furniture/standing-desk-left-front.webp', x: 42.0, y: 76.0, w: 9.6, z: zy(76.0) },
      // 7 · Det. Mimo — OWN dedicated desk (front center)
      { id: 'd-mimo',     src: '/office/sprites/furniture/standing-desk-left-front.webp',  x: 54.0, y: 81.8, w: 10.6, z: zy(81.8) },
      // Bullpen accents
      { id: 'printer', src: '/office/sprites/decoration/printer-working.webp', x: 87.0, y: 62.5, w: 6.2, z: zy(62.5) },
      { id: 'coffee',  src: '/office/sprites/appliances/coffee-on.webp',       x: 82.0, y: 51.5, w: 3.8, z: zy(51.5) },
      { id: 'plant-1', src: '/office/sprites/decoration/monstera-plant.webp',  x: 91.8, y: 64.5, w: 4.8, z: zy(64.5) },
      { id: 'plant-2', src: '/office/sprites/decoration/snake-plant.webp',     x: 13.5, y: 60.5, w: 3.6, z: zy(60.5) },
    ],
    doors: [
      { to: 'corridor-day', label: 'Corridor', x: 64.8, y: 21.8, w: 7.7, h: 27.3 },
    ],
  },

  'meeting-room-day': {
    id: 'meeting-room-day',
    name: 'Interrogation',
    short: 'Review',
    subtitle: 'Lt. Claude reviews each fix and issues approve / decline stamps',
    bg: '/office/rooms/meeting-room-day.webp',
    clip: ROOM_CLIP['meeting-room-day'],
    furniture: [
      { id: 'm-wb',    src: '/office/sprites/rooms/whiteboard-mobile.webp',       x: 37.5, y: 46.5, w: 12.5, z: zy(46.5) },
      { id: 'm-c1',    src: '/office/sprites/rooms/meeting-chair-front-right.webp', x: 32.8, y: 63.9, w: 5.5, z: zy(52.0) },
      { id: 'm-c2',    src: '/office/sprites/rooms/meeting-chair-front-right.webp', x: 38.1, y: 60.2, w: 5.5, z: zy(52.0) },
      { id: 'm-c3',    src: '/office/sprites/rooms/meeting-chair-front-right.webp', x: 43.4, y: 56.6, w: 5.5, z: zy(52.0) },
      { id: 'm-c4',    src: '/office/sprites/rooms/meeting-chair-front-right.webp', x: 48.7, y: 53.0, w: 5.5, z: zy(52.0) },
      { id: 'm-table', src: '/office/sprites/rooms/meeting-table.webp',           x: 47.9, y: 74.3, w: 34, z: zy(64.0) },
      { id: 'm-c5',    src: '/office/sprites/rooms/meeting-chair-rear-left.webp', x: 46.8, y: 75.0, w: 5.5, z: zy(75.0) },
      { id: 'm-c6',    src: '/office/sprites/rooms/meeting-chair-rear-left.webp', x: 52.3, y: 71.2, w: 5.5, z: zy(71.2) },
      { id: 'm-c7',    src: '/office/sprites/rooms/meeting-chair-rear-left.webp', x: 57.8, y: 67.3, w: 5.5, z: zy(67.3) },
      { id: 'm-c8',    src: '/office/sprites/rooms/meeting-chair-rear-left.webp', x: 63.3, y: 63.5, w: 5.5, z: zy(63.5) },
    ],
    doors: [
      { to: 'corridor-day', label: 'Corridor', x: 64.8, y: 21.8, w: 8.4, h: 28.4 },
    ],
  },

  'corridor-day': {
    id: 'corridor-day',
    name: 'Corridor',
    short: 'Corridor',
    subtitle: 'Evidence Locker, holding cell & PR Mailroom hub',
    bg: '/office/rooms/corridor-day.webp',
    clip: ROOM_CLIP['corridor-day'],
    furniture: [
      // 12 · Evidence Locker — filing cabinets tucked into the back corner between Interrogation & Records
      { id: 'c-ev-1',      src: '/office/sprites/furniture/filling-closed.webp',         x: 37.8, y: 48.2, w: 6.0, z: zy(48.2) },
      { id: 'c-ev-2',      src: '/office/sprites/furniture/filling-open.webp',           x: 42.6, y: 45.8, w: 6.0, z: zy(45.8) },
      // Mailroom sorting desk (lower right, clear of all 4 doors)
      { id: 'c-mail-desk', src: '/office/sprites/furniture/standing-desk-left-front.webp', x: 76.5, y: 74.5, w: 10.5, z: zy(74.5) },
      { id: 'c-plant',     src: '/office/sprites/decoration/snake-plant.webp',             x: 89.5, y: 71.5, w: 4.2, z: zy(71.5) },
    ],
    doors: [
      { to: 'meeting-room-day', label: 'Interrogation',  x: 25.0, y: 22.9, w: 9.0, h: 28.4 },
      { to: 'server-room-day',  label: 'Server Closet',  x: 58.8, y: 23.8, w: 8.9, h: 29.8 },
      { to: 'lunch-room-day',   label: "Captain's Office", x: 70.8, y: 30.4, w: 9.0, h: 28.2 },
      { to: 'office-day',       label: 'Bullpen',        x: 83.2, y: 36.8, w: 9.1, h: 30.2 },
    ],
  },

  'lunch-room-day': {
    id: 'lunch-room-day',
    name: "Captain's Office",
    short: 'Captain',
    subtitle: "Captain's desk, Case Board of PRs & break corner",
    bg: '/office/rooms/lunch-room-day.webp',
    clip: ROOM_CLIP['lunch-room-day'],
    furniture: [
      // Captain's executive desk (center-left office area)
      { id: 'l-capt-desk', src: '/office/sprites/furniture/standing-desk-right-front.webp', x: 35.5, y: 61.5, w: 12.2, z: zy(61.5) },
      { id: 'l-capt-file', src: '/office/sprites/furniture/filling-closed.webp',            x: 23.5, y: 56.5, w: 5.8, z: zy(56.5) },
      { id: 'l-plant',     src: '/office/sprites/decoration/monstera-plant.webp',           x: 16.5, y: 60.5, w: 5.0, z: zy(60.5) },
      // Compact break corner tucked along the right wall
      { id: 'l-water',   src: '/office/sprites/rooms/water-cooler.webp',       x: 56.5, y: 47.0, w: 4.5, z: zy(47.0) },
      { id: 'l-counter', src: '/office/sprites/rooms/kitchen-counter.webp',    x: 83.0, y: 66.0, w: 13.0, z: zy(66.0) },
      { id: 'l-coffee',  src: '/office/sprites/appliances/coffee-on.webp',     x: 82.5, y: 59.2, w: 3.8, z: zy(66.5) },
      // Single cafe table in lower center-right for idle staff
      { id: 'l-c5', src: '/office/sprites/rooms/cafe-chair-front-right.webp', x: 54.0, y: 71.0, w: 4.6, z: zy(69.0) },
      { id: 'l-c6', src: '/office/sprites/rooms/cafe-chair-front-left.webp',  x: 63.8, y: 71.0, w: 4.6, z: zy(69.0) },
      { id: 'l-t2', src: '/office/sprites/rooms/cafe-table.webp',             x: 59.2, y: 75.5, w: 10.2, z: zy(73.0) },
      { id: 'l-c7', src: '/office/sprites/rooms/cafe-chair-rear-left.webp',   x: 64.8, y: 77.2, w: 4.6, z: zy(77.2) },
      { id: 'l-c8', src: '/office/sprites/rooms/cafe-chair-rear-right.webp',  x: 54.8, y: 77.2, w: 4.6, z: zy(77.2) },
    ],
    doors: [
      { to: 'corridor-day', label: 'Corridor', x: 64.8, y: 21.5, w: 8.8, h: 30.1 },
    ],
  },

  'server-room-day': {
    id: 'server-room-day',
    name: 'Server Closet',
    short: 'Servers',
    subtitle: 'GPU tower, Ollama model & Helium / Claude quotas',
    bg: '/office/rooms/server-room-day.webp',
    clip: ROOM_CLIP['server-room-day'],
    furniture: [
      { id: 's-r1',   src: '/office/sprites/rooms/server-rack-1.webp',  x: 41.4, y: 45.1, w: 8.2, z: zy(45.1) },
      { id: 's-r2',   src: '/office/sprites/rooms/server-rack-2.webp',  x: 36.6, y: 48.4, w: 8.2, z: zy(48.4) },
      { id: 's-r3',   src: '/office/sprites/rooms/server-rack-3.webp',  x: 31.8, y: 51.7, w: 8.2, z: zy(51.7) },
      { id: 's-r4',   src: '/office/sprites/rooms/server-rack-1.webp',  x: 26.9, y: 55.0, w: 8.2, z: zy(55.0) },
      { id: 's-r5',   src: '/office/sprites/rooms/server-rack-2.webp',  x: 22.1, y: 58.3, w: 8.2, z: zy(58.3) },
      { id: 's-r6',   src: '/office/sprites/rooms/server-rack-3.webp',  x: 17.3, y: 61.6, w: 8.2, z: zy(61.6) },
      { id: 's-cab',  src: '/office/sprites/rooms/network-cabinet.webp', x: 12.2, y: 65.5, w: 7.5, z: zy(65.5) },
      { id: 's-cart', src: '/office/sprites/rooms/crash-cart.webp',     x: 79.8, y: 66.2, w: 10, z: zy(66.2) },
    ],
    doors: [
      { to: 'corridor-day', label: 'Corridor', x: 64.6, y: 24.0, w: 9.4, h: 29.6 },
    ],
  },
};

// Where each of the 15 stations sits in its room (x, y in %),
// its nameplate position (lx, ly — anchored right beside its furniture), and minimap coords (mx, my in 0–100).
export const STATION_POS = {
  // Bullpen (10 stations, every one anchored to its own desk/cabinet inside the wood floor polygon)
  'dispatch':      { room: 'office-day',       x: 20.0, y: 54.5, lx: 25.0, ly: 56.2, facing: 'front-right', z: zy(54.5), mx: 62, my: 28, plate: '2 · DISPATCH' },
  'records':       { room: 'office-day',       x: 37.5, y: 45.5, lx: 44.5, ly: 43.2, facing: 'front-right', z: zy(45.5), mx: 74, my: 32, plate: '3 · RECORDS' },
  'briefing':      { room: 'office-day',       x: 61.5, y: 49.0, lx: 56.5, ly: 50.2, facing: 'front-left',  z: zy(49.0), mx: 84, my: 36, plate: '5 · BRIEFING' },
  'supply':        { room: 'office-day',       x: 80.5, y: 56.5, lx: 75.0, ly: 51.8, facing: 'front-left',  z: zy(56.5), mx: 62, my: 58, plate: '6 · SUPPLY' },
  'triage':        { room: 'office-day',       x: 31.8, y: 60.5, lx: 37.0, ly: 61.5, facing: 'front-right', z: zy(60.5), mx: 62, my: 44, plate: '4 · TRIAGE' },
  'sergeant':      { room: 'office-day',       x: 69.0, y: 61.5, lx: 64.0, ly: 62.8, facing: 'front-left',  z: zy(61.5), mx: 88, my: 78, plate: '10 · SERGEANT' },
  'front-desk':    { room: 'office-day',       x: 24.5, y: 69.5, lx: 31.0, ly: 70.5, facing: 'front-right', z: zy(69.5), mx: 65, my: 74, plate: '1 · FRONT DESK' },
  'desk-helium':   { room: 'office-day',       x: 84.5, y: 72.5, lx: 71.5, ly: 69.5, facing: 'front-left',  z: zy(72.5), mx: 88, my: 64, plate: '8 · DET. HELIUM' },
  'forensics':     { room: 'office-day',       x: 37.0, y: 77.0, lx: 39.5, ly: 78.2, facing: 'front-right', z: zy(77.0), mx: 74, my: 48, plate: '9 · FORENSICS' },
  'desk-mimo':     { room: 'office-day',       x: 60.0, y: 82.5, lx: 54.0, ly: 84.8, facing: 'front-left',  z: zy(82.5), mx: 75, my: 64, plate: '7 · DET. MIMO' },

  // Interrogation — Lt. Claude stands on open carpet at the right head of the table, clear of table & chairs
  'review':        { room: 'meeting-room-day', x: 70.2, y: 64.5, lx: 30.0, ly: 70.8, facing: 'front-left',  z: zy(64.5), mx: 18, my: 28, plate: '11 · REVIEW' },

  // Corridor — Evidence Locker anchored to filing cabinets in back corner
  'evidence':      { room: 'corridor-day',     x: 42.8, y: 53.5, lx: 41.2, ly: 52.8, facing: 'front-left',  z: zy(53.5), mx: 42, my: 44, plate: '12 · EVIDENCE' },
  'mailroom':      { room: 'corridor-day',     x: 68.5, y: 75.5, lx: 76.5, ly: 76.8, facing: 'front-right', z: zy(75.5), mx: 42, my: 62, plate: '13 · MAILROOM' },

  // Captain's Office
  'case-board':    { room: 'lunch-room-day',   x: 43.2, y: 63.0, lx: 35.5, ly: 63.8, facing: 'front-left',  z: zy(63.0), mx: 18, my: 72, plate: '14 · CASE BOARD' },

  // Server Closet
  'server-closet': { room: 'server-room-day',  x: 48.5, y: 55.5, lx: 30.0, ly: 64.0, facing: 'front-left',  z: zy(55.5), mx: 42, my: 18, plate: '15 · SERVERS' },
};

// Break corner spots in Captain's Office (lunch-room-day) for idle cast drift — all on open floor clear of furniture
export const BREAK_SPOTS = [
  { x: 52.0, y: 50.5, facing: 'front-right', z: zy(50.5) }, // beside water cooler
  { x: 71.0, y: 63.5, facing: 'front-right', z: zy(63.5) }, // clear left of kitchen counter
  { x: 49.0, y: 74.5, facing: 'front-right', z: zy(74.5) }, // clear left of cafe table
  { x: 69.5, y: 74.5, facing: 'front-left',  z: zy(74.5) }, // clear right of cafe table
  { x: 59.5, y: 84.0, facing: 'front-left',  z: zy(84.0) }, // clear in front of cafe table
  { x: 47.5, y: 80.5, facing: 'front-right', z: zy(80.5) }, // open floor lower-left of cafe table
];

export function spriteUrl(spriteSet, facing = 'front-left') {
  if (!spriteSet || spriteSet === 'Helper') {
    return helperFrontLeft;
  }
  const safe = ['front-left', 'front-right', 'rear-left', 'rear-right'].includes(facing) ? facing : 'front-left';
  return `/office/sprites/characters/${spriteSet}-${safe}.webp`;
}

export const STATE_META = {
  idle:    { label: 'Idle',    tone: 'neutral' },
  active:  { label: 'Active',  tone: 'good' },
  waiting: { label: 'Waiting', tone: 'info' },
  warn:    { label: 'Alert',   tone: 'warn' },
  error:   { label: 'Error',   tone: 'bad' },
};

export const EVENT_TONE = {
  run_start: 'info',
  run_end: 'neutral',
  discovery: 'info',
  vet_reject: 'neutral',
  triage: 'info',
  plan: 'info',
  plan_infeasible: 'warn',
  gemini_rate_limited: 'warn',
  setup_ok: 'good',
  setup_fail: 'bad',
  coding: 'info',
  coder_done: 'good',
  queued: 'info',
  retry: 'warn',
  test_pass: 'good',
  test_fail: 'warn',
  gate_reject: 'warn',
  review_start: 'info',
  approve: 'good',
  decline: 'warn',
  pr_opened: 'good',
  pr_merged: 'good',
  pr_closed: 'neutral',
  pr_applied: 'good',
  ci_fail: 'bad',
  ci_fix: 'info',
  followup_reply: 'info',
  withdraw: 'warn',
  needs_you: 'bad',
  claude_paused: 'warn',
  agy_paused: 'warn',
  expired: 'warn',
  error: 'bad',
  log: 'neutral',
};
