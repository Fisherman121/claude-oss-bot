// Precinct 7777 room geometry, furniture, doors, 15 stations, and cast spots.
// Coordinates are percentages (0–100) of the 1508 x 1126 isometric room art
// (adapted from Claude Office rooms.ts, MIT).

export const ROOM_ORDER = [
  'office-day',
  'meeting-room-day',
  'corridor-day',
  'lunch-room-day',
  'server-room-day',
];

export const ROOMS = {
  'office-day': {
    id: 'office-day',
    name: 'Bullpen',
    short: 'Bullpen',
    subtitle: 'Intake, planning, coding desks, forensics & gates',
    bg: '/office/rooms/office-day.webp',
    furniture: [
      // Back desk cluster (Dispatch / Records / Briefing / Triage)
      { id: 'd-1a', src: '/office/sprites/furniture/standing-desk-left-rear.webp', x: 42.4, y: 50.4, w: 12, z: 42 },
      { id: 'd-1b', src: '/office/sprites/furniture/standing-desk-left-front.webp', x: 46.7, y: 53.0, w: 12, z: 46 },
      { id: 'd-1c', src: '/office/sprites/furniture/standing-desk-right-front.webp', x: 39.9, y: 55.2, w: 12, z: 48 },
      // Front-left desk cluster (Front Desk / Supply / Forensics)
      { id: 'd-2a', src: '/office/sprites/furniture/standing-desk-left-rear.webp', x: 31.4, y: 64.8, w: 12, z: 60 },
      { id: 'd-2b', src: '/office/sprites/furniture/standing-desk-left-front.webp', x: 35.4, y: 67.5, w: 12, z: 64 },
      { id: 'd-2c', src: '/office/sprites/furniture/standing-desk-right-front.webp', x: 27.9, y: 70.0, w: 12, z: 66 },
      // Right desk cluster (Det. Mimo / Det. Helium / Sergeant)
      { id: 'd-3a', src: '/office/sprites/furniture/standing-desk-left-rear.webp', x: 59.0, y: 73.7, w: 12, z: 72 },
      { id: 'd-3b', src: '/office/sprites/furniture/standing-desk-left-front.webp', x: 62.6, y: 76.0, w: 12, z: 76 },
      { id: 'd-3c', src: '/office/sprites/furniture/standing-desk-right-front.webp', x: 55.4, y: 78.7, w: 12, z: 78 },
      { id: 'd-3d', src: '/office/sprites/furniture/standing-desk-right-rear.webp', x: 66.6, y: 71.1, w: 12, z: 68 },
      // Props
      { id: 'filing', src: '/office/sprites/furniture/filling-closed.webp', x: 45.2, y: 56.5, w: 6.2, z: 50 },
      { id: 'coffee', src: '/office/sprites/appliances/coffee-on.webp', x: 78.5, y: 50.2, w: 4.5, z: 38 },
      { id: 'printer', src: '/office/sprites/decoration/printer-working.webp', x: 85.4, y: 56.8, w: 7, z: 46 },
      { id: 'plant-1', src: '/office/sprites/decoration/monstera-plant.webp', x: 91.5, y: 64.5, w: 5.5, z: 64 },
      { id: 'plant-2', src: '/office/sprites/decoration/snake-plant.webp', x: 43.2, y: 38.2, w: 3.8, z: 24 },
      { id: 'plant-3', src: '/office/sprites/decoration/money-tree.webp', x: 16.5, y: 66.0, w: 4.5, z: 58 },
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
    furniture: [
      { id: 'm-wb', src: '/office/sprites/rooms/whiteboard-mobile.webp', x: 42.4, y: 44.5, w: 13, z: 28 },
      { id: 'm-c1', src: '/office/sprites/rooms/meeting-chair-front-right.webp', x: 32.8, y: 63.9, w: 5.5, z: 30 },
      { id: 'm-c2', src: '/office/sprites/rooms/meeting-chair-front-right.webp', x: 38.1, y: 60.2, w: 5.5, z: 31 },
      { id: 'm-c3', src: '/office/sprites/rooms/meeting-chair-front-right.webp', x: 43.4, y: 56.6, w: 5.5, z: 32 },
      { id: 'm-c4', src: '/office/sprites/rooms/meeting-chair-front-right.webp', x: 48.7, y: 53.0, w: 5.5, z: 33 },
      { id: 'm-table', src: '/office/sprites/rooms/meeting-table.webp', x: 47.9, y: 74.3, w: 34, z: 50 },
      { id: 'm-c5', src: '/office/sprites/rooms/meeting-chair-rear-left.webp', x: 46.8, y: 75.0, w: 5.5, z: 70 },
      { id: 'm-c6', src: '/office/sprites/rooms/meeting-chair-rear-left.webp', x: 52.3, y: 71.2, w: 5.5, z: 71 },
      { id: 'm-c7', src: '/office/sprites/rooms/meeting-chair-rear-left.webp', x: 57.8, y: 67.3, w: 5.5, z: 72 },
      { id: 'm-c8', src: '/office/sprites/rooms/meeting-chair-rear-left.webp', x: 63.3, y: 63.5, w: 5.5, z: 73 },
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
    furniture: [
      { id: 'c-file-1', src: '/office/sprites/furniture/filling-closed.webp', x: 24.5, y: 74.0, w: 7, z: 68 },
      { id: 'c-file-2', src: '/office/sprites/furniture/filling-open.webp', x: 30.8, y: 77.5, w: 7, z: 72 },
      { id: 'c-plant', src: '/office/sprites/decoration/snake-plant.webp', x: 89.5, y: 74.0, w: 4.5, z: 68 },
    ],
    doors: [
      { to: 'meeting-room-day', label: 'Interrogation', x: 25.0, y: 22.9, w: 9.0, h: 28.4 },
      { to: 'server-room-day', label: 'Server Closet', x: 58.8, y: 23.8, w: 8.9, h: 29.8 },
      { to: 'lunch-room-day', label: "Captain's Area", x: 70.8, y: 30.4, w: 9.0, h: 28.2 },
      { to: 'office-day', label: 'Bullpen', x: 83.2, y: 36.8, w: 9.1, h: 30.2 },
    ],
  },

  'lunch-room-day': {
    id: 'lunch-room-day',
    name: "Captain's Area",
    short: 'Captain',
    subtitle: 'Case Board of PRs & break corner for idle staff',
    bg: '/office/rooms/lunch-room-day.webp',
    furniture: [
      { id: 'l-vend', src: '/office/sprites/rooms/vending-machine.webp', x: 46.7, y: 42.1, w: 9, z: 30 },
      { id: 'l-fridge', src: '/office/sprites/rooms/fridge.webp', x: 53.0, y: 45.2, w: 7.5, z: 31 },
      { id: 'l-water', src: '/office/sprites/rooms/water-cooler.webp', x: 58.7, y: 47.8, w: 4.8, z: 32 },
      { id: 'l-counter', src: '/office/sprites/rooms/kitchen-counter.webp', x: 82.1, y: 62.0, w: 16, z: 33 },
      { id: 'l-coffee', src: '/office/sprites/appliances/coffee-on.webp', x: 81.5, y: 54.5, w: 4.5, z: 34 },
      { id: 'l-c1', src: '/office/sprites/rooms/cafe-chair-front-right.webp', x: 33.3, y: 62.0, w: 4.8, z: 55 },
      { id: 'l-c2', src: '/office/sprites/rooms/cafe-chair-front-left.webp', x: 43.5, y: 62.1, w: 4.8, z: 55 },
      { id: 'l-t1', src: '/office/sprites/rooms/cafe-table.webp', x: 39.0, y: 66.8, w: 11, z: 60 },
      { id: 'l-c3', src: '/office/sprites/rooms/cafe-chair-rear-left.webp', x: 44.6, y: 68.7, w: 4.8, z: 66 },
      { id: 'l-c4', src: '/office/sprites/rooms/cafe-chair-rear-right.webp', x: 34.5, y: 68.6, w: 4.8, z: 66 },
      { id: 'l-c5', src: '/office/sprites/rooms/cafe-chair-front-right.webp', x: 55.7, y: 68.8, w: 4.8, z: 65 },
      { id: 'l-c6', src: '/office/sprites/rooms/cafe-chair-front-left.webp', x: 65.9, y: 68.7, w: 4.8, z: 65 },
      { id: 'l-t2', src: '/office/sprites/rooms/cafe-table.webp', x: 61.3, y: 73.5, w: 11, z: 70 },
      { id: 'l-c7', src: '/office/sprites/rooms/cafe-chair-rear-left.webp', x: 67.0, y: 75.4, w: 4.8, z: 76 },
      { id: 'l-c8', src: '/office/sprites/rooms/cafe-chair-rear-right.webp', x: 56.8, y: 75.4, w: 4.8, z: 76 },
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
    furniture: [
      { id: 's-r1', src: '/office/sprites/rooms/server-rack-1.webp', x: 41.4, y: 45.1, w: 8.2, z: 30 },
      { id: 's-r2', src: '/office/sprites/rooms/server-rack-2.webp', x: 36.6, y: 48.4, w: 8.2, z: 31 },
      { id: 's-r3', src: '/office/sprites/rooms/server-rack-3.webp', x: 31.8, y: 51.7, w: 8.2, z: 32 },
      { id: 's-r4', src: '/office/sprites/rooms/server-rack-1.webp', x: 26.9, y: 55.0, w: 8.2, z: 33 },
      { id: 's-r5', src: '/office/sprites/rooms/server-rack-2.webp', x: 22.1, y: 58.3, w: 8.2, z: 34 },
      { id: 's-r6', src: '/office/sprites/rooms/server-rack-3.webp', x: 17.3, y: 61.6, w: 8.2, z: 35 },
      { id: 's-cab', src: '/office/sprites/rooms/network-cabinet.webp', x: 12.2, y: 65.5, w: 7.5, z: 40 },
      { id: 's-cart', src: '/office/sprites/rooms/crash-cart.webp', x: 79.8, y: 66.2, w: 10, z: 45 },
    ],
    doors: [
      { to: 'corridor-day', label: 'Corridor', x: 64.6, y: 24.0, w: 9.4, h: 29.6 },
    ],
  },
};

// Where each of the 15 stations sits in its room (x, y in %),
// its nameplate position (labelX, labelY), and minimap coords (mx, my in 0–100).
export const STATION_POS = {
  'front-desk':    { room: 'office-day',       x: 25.0, y: 69.0, lx: 22.0, ly: 76.0, facing: 'rear-left',   z: 70, mx: 65, my: 74, plate: '1 · FRONT DESK' },
  'dispatch':      { room: 'office-day',       x: 38.0, y: 44.5, lx: 34.0, ly: 39.5, facing: 'front-left',  z: 36, mx: 62, my: 28, plate: '2 · DISPATCH' },
  'records':       { room: 'office-day',       x: 47.8, y: 57.6, lx: 50.5, ly: 59.0, facing: 'front-right', z: 54, mx: 74, my: 32, plate: '3 · RECORDS' },
  'triage':        { room: 'office-day',       x: 38.5, y: 55.2, lx: 31.5, ly: 52.0, facing: 'rear-left',   z: 52, mx: 62, my: 44, plate: '4 · TRIAGE' },
  'briefing':      { room: 'office-day',       x: 48.9, y: 52.0, lx: 54.5, ly: 46.5, facing: 'rear-right',  z: 50, mx: 84, my: 36, plate: '5 · BRIEFING' },
  'supply':        { room: 'office-day',       x: 27.0, y: 59.0, lx: 19.5, ly: 56.5, facing: 'front-left',  z: 48, mx: 62, my: 58, plate: '6 · SUPPLY' },
  'desk-mimo':     { room: 'office-day',       x: 52.7, y: 78.2, lx: 51.0, ly: 84.5, facing: 'rear-left',   z: 84, mx: 75, my: 64, plate: '7 · DET. MIMO' },
  'desk-helium':   { room: 'office-day',       x: 66.2, y: 75.5, lx: 71.0, ly: 81.5, facing: 'rear-right',  z: 82, mx: 88, my: 64, plate: '8 · DET. HELIUM' },
  'forensics':     { room: 'office-day',       x: 37.9, y: 68.0, lx: 39.5, ly: 74.0, facing: 'rear-right',  z: 70, mx: 74, my: 48, plate: '9 · FORENSICS' },
  'sergeant':      { room: 'office-day',       x: 68.5, y: 66.0, lx: 76.5, ly: 65.5, facing: 'front-right', z: 62, mx: 88, my: 78, plate: '10 · SERGEANT' },
  'review':        { room: 'meeting-room-day', x: 43.9, y: 57.1, lx: 50.0, ly: 47.0, facing: 'front-right', z: 42, mx: 18, my: 28, plate: '11 · REVIEW' },
  'evidence':      { room: 'corridor-day',     x: 36.0, y: 72.0, lx: 29.5, ly: 63.0, facing: 'rear-left',   z: 74, mx: 42, my: 44, plate: '12 · EVIDENCE' },
  'mailroom':      { room: 'corridor-day',     x: 69.0, y: 72.0, lx: 72.0, ly: 64.0, facing: 'front-left',  z: 74, mx: 42, my: 62, plate: '13 · MAILROOM' },
  'case-board':    { room: 'lunch-room-day',   x: 74.0, y: 58.0, lx: 78.5, ly: 43.0, facing: 'front-left',  z: 48, mx: 18, my: 72, plate: '14 · CASE BOARD' },
  'server-closet': { room: 'server-room-day',  x: 40.5, y: 55.0, lx: 35.0, ly: 39.0, facing: 'rear-left',   z: 52, mx: 42, my: 18, plate: '15 · SERVERS' },
};

// Break corner spots in Captain's Area (lunch-room-day) for idle cast drift
export const BREAK_SPOTS = [
  { x: 54.2, y: 50.1, facing: 'rear-right', z: 45 }, // water cooler
  { x: 78.1, y: 63.5, facing: 'rear-right', z: 45 }, // coffee counter
  { x: 34.5, y: 62.3, facing: 'front-right', z: 57 },
  { x: 42.6, y: 62.4, facing: 'front-left', z: 57 },
  { x: 56.8, y: 69.1, facing: 'front-right', z: 67 },
  { x: 65.0, y: 69.0, facing: 'front-left', z: 67 },
];

export function spriteUrl(spriteSet, facing = 'front-left') {
  if (!spriteSet || spriteSet === 'Helper') {
    return '/office/sprites/characters/Helper.webp';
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
