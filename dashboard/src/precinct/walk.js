// walk.js — Walk-cycle frames and isometric room pathfinding for Precinct 7777.
// Adapted from Claude Office src/walk.ts & Character.tsx (MIT).

export const WALK_FRAME_MS = 140;
export const WALK_FRAMES = 4;
export const WALK_SPEED_PER_SEC = 11.5; // % of room per second (smooth, readable stride)
export const MAX_FPS_MS = 34; // <= ~30 fps animation loop cap

// Doorway floor entry points per room (% of room art)
export const DOOR_ENTRY = {
  'office-day':       { x: 67.5, y: 49.0, facing: 'front-left' },
  'meeting-room-day': { x: 67.5, y: 50.0, facing: 'front-left' },
  'corridor-day':     { x: 56.0, y: 61.0, facing: 'front-left' },
  'lunch-room-day':   { x: 67.0, y: 52.0, facing: 'front-left' },
  'server-room-day':  { x: 68.0, y: 54.0, facing: 'front-left' },
};

// Aisle waypoints to help characters route around desk clusters in the Bullpen
const BULLPEN_AISLES = {
  center: { x: 52.0, y: 61.0 },
  upper:  { x: 54.5, y: 48.0 },
  left:   { x: 42.5, y: 61.5 },
  lower:  { x: 46.5, y: 71.0 },
};

// Known sprites that have 4-frame walk cycles vendored under /office/sprites/characters/.
// Helper uses a single cropped static sprite; *-rear-right.webp has no walk1..4 files.
export function hasWalkFrames(src) {
  if (!src || typeof src !== 'string') return false;
  if (src.includes('helper-front-left') || src.endsWith('/Helper.webp') || src.startsWith('data:')) return false;
  if (/-rear-right\.webp$/.test(src)) return false;
  if (/-walk\d\.webp$/.test(src)) return false;
  return /\.webp$/.test(src);
}

/**
 * The four walk-cycle frame URLs for `src`, or null if unavailable.
 */
export function walkFramePaths(src) {
  if (!hasWalkFrames(src)) return null;
  const m = /^(.*)\.(png|webp)$/.exec(src);
  if (!m) return null;
  return Array.from({ length: WALK_FRAMES }, (_, i) => `${m[1]}-walk${i + 1}.webp`);
}

const preloaded = new Set();

export function preloadWalkSet(spriteSet) {
  if (!spriteSet || spriteSet === 'Helper' || preloaded.has(spriteSet)) return;
  preloaded.add(spriteSet);
  const dirs = ['front-left', 'front-right', 'rear-left'];
  for (const d of dirs) {
    for (let i = 1; i <= WALK_FRAMES; i++) {
      const img = new Image();
      img.src = `/office/sprites/characters/${spriteSet}-${d}-walk${i}.webp`;
    }
  }
}

/**
 * Returns the standing sprite or current walk-cycle frame while moving.
 */
export function walkFrame(src, stepping, now) {
  if (!stepping) return src;
  const frames = walkFramePaths(src);
  if (!frames) return src;
  return frames[Math.floor(now / WALK_FRAME_MS) % WALK_FRAMES];
}

/**
 * Maps an isometric movement delta to one of the character's walk directions.
 * (rear-right has no walk frames, so down-left uses front-left as in Claude Office.)
 */
export function directionFromDelta(dx, dy) {
  if (dy < 0 && dx >= 0) return 'front-left';   // up-right
  if (dy < 0 && dx < 0) return 'front-right';   // up-left
  if (dy >= 0 && dx >= 0) return 'rear-left';   // down-right
  return 'front-left';                          // down-left
}

function dist(a, b) {
  return Math.hypot(b.x - a.x, b.y - a.y);
}

/**
 * Builds an array of intermediate waypoints between two points in the same room.
 */
export function buildWaypoints(roomId, from, to) {
  if (dist(from, to) < 12) return [{ x: to.x, y: to.y }];

  if (roomId === 'office-day') {
    const pts = [];
    // If crossing vertically across desk clusters, detour via the center aisle
    const crossDesk =
      (from.x < 45 && to.x > 50) ||
      (from.x > 50 && to.x < 45) ||
      Math.abs(from.y - to.y) > 20;
    if (crossDesk) {
      if (from.y < 52 || to.y < 52) pts.push({ ...BULLPEN_AISLES.upper });
      pts.push({ ...BULLPEN_AISLES.center });
      if (to.x < 40 && to.y > 60) pts.push({ ...BULLPEN_AISLES.left });
      if (to.x > 48 && to.y > 70) pts.push({ ...BULLPEN_AISLES.lower });
    }
    pts.push({ x: to.x, y: to.y });
    return pts;
  }

  if (roomId === 'meeting-room-day') {
    // Route around the interrogation table
    const pts = [];
    if ((from.y > 62 && to.y < 60) || (from.y < 60 && to.y > 62)) {
      pts.push({ x: 63.0, y: 58.0 });
    }
    pts.push({ x: to.x, y: to.y });
    return pts;
  }

  return [{ x: to.x, y: to.y }];
}

/**
 * Advances a single actor state toward its target by `dtSec`.
 * Mutates `st` in place for zero-GC animation ticks; returns true if anything changed.
 */
export function stepWalker(st, dtSec, speedMult = 1) {
  if (!st.target) return false;
  const speed = WALK_SPEED_PER_SEC * speedMult;
  let stepDist = speed * dtSec;
  let moved = false;

  // Switching rooms? Walk to current room's door first, then transition.
  if (st.room !== st.target.room) {
    if (!st.path || st.path.length === 0 || st._pathFor !== `door:${st.room}->${st.target.room}`) {
      const doorOut = DOOR_ENTRY[st.room] || { x: 50, y: 55 };
      st.path = buildWaypoints(st.room, st, doorOut);
      st._pathFor = `door:${st.room}->${st.target.room}`;
    }
  } else if (!st.path || st._pathFor !== `spot:${st.target.room}:${st.target.x.toFixed(1)},${st.target.y.toFixed(1)}`) {
    const d = dist(st, st.target);
    if (d > 0.35) {
      st.path = buildWaypoints(st.room, st, st.target);
      st._pathFor = `spot:${st.target.room}:${st.target.x.toFixed(1)},${st.target.y.toFixed(1)}`;
    } else {
      st.path = [];
      st._pathFor = null;
    }
  }

  while (stepDist > 0 && st.path && st.path.length > 0) {
    const next = st.path[0];
    const dx = next.x - st.x;
    const dy = next.y - st.y;
    const d = Math.hypot(dx, dy);
    if (d <= stepDist || d < 0.2) {
      st.x = next.x;
      st.y = next.y;
      stepDist -= d;
      st.path.shift();
      if (Math.abs(dx) > 0.01 || Math.abs(dy) > 0.01) {
        st.facing = directionFromDelta(dx, dy);
      }
      moved = true;
    } else {
      const ratio = stepDist / d;
      st.x += dx * ratio;
      st.y += dy * ratio;
      st.facing = directionFromDelta(dx, dy);
      stepDist = 0;
      moved = true;
    }
  }

  // Arrived at door -> enter target room
  if (st.room !== st.target.room && (!st.path || st.path.length === 0)) {
    const doorIn = DOOR_ENTRY[st.target.room] || { x: 50, y: 55, facing: 'front-left' };
    st.room = st.target.room;
    st.x = doorIn.x;
    st.y = doorIn.y;
    st.facing = doorIn.facing || 'front-left';
    st.path = buildWaypoints(st.room, st, st.target);
    st._pathFor = `spot:${st.target.room}:${st.target.x.toFixed(1)},${st.target.y.toFixed(1)}`;
    moved = true;
  }

  // Arrived at final spot
  if (st.room === st.target.room && (!st.path || st.path.length === 0)) {
    st.x = st.target.x;
    st.y = st.target.y;
    st.z = st.target.z;
    if (st.stepping) {
      st.facing = st.target.facing;
      st.stepping = false;
      moved = true;
    } else if (st.facing !== st.target.facing) {
      st.facing = st.target.facing;
      moved = true;
    }
  } else {
    st.stepping = true;
    st.z = Math.max(200, Math.min(980, Math.round(st.y * 10)));
  }

  return moved;
}
