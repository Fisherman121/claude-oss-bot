// OSS-bot dashboard backend: zero-dependency Node server. Serves dist/ and a JSON API.
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { execFile } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const DIR = path.dirname(fileURLToPath(import.meta.url));
const BOT = path.resolve(DIR, '..');
const PORT = Number(process.env.PORT || 7777);
const read = (p, fb = null) => { try { return fs.readFileSync(p, 'utf8').replace(/^\uFEFF/, ''); } catch { return fb; } };
const json = (p, fb = null) => { try { return JSON.parse(read(p)); } catch { return fb; } };
const run = (cmd, args, ms = 15000) => new Promise(r => execFile(cmd, args, { timeout: ms, windowsHide: true }, (e, out) => r(e ? null : out)));

// slow sources are cached
const cache = {};
async function cached(key, ttlMs, fn) {
  const c = cache[key];
  if (c && Date.now() - c.t < ttlMs) return c.v;
  const v = await fn().catch(() => null);
  cache[key] = { t: Date.now(), v };
  return v;
}

const task = () => cached('task', 30000, async () => {
  const out = await run('powershell.exe', ['-NoProfile', '-Command',
    "$i=Get-ScheduledTaskInfo ClaudeOssBot; $t=Get-ScheduledTask ClaudeOssBot; @{state=[string]$t.State; last=$i.LastRunTime.ToString('o'); next=$i.NextRunTime.ToString('o'); result=$i.LastTaskResult} | ConvertTo-Json"]);
  return out ? JSON.parse(out) : null;
});
const gpu = () => cached('gpu', 5000, async () => {
  const out = await run('nvidia-smi', ['--query-gpu=name,memory.used,memory.total,utilization.gpu,temperature.gpu', '--format=csv,noheader,nounits']);
  if (!out) return null;
  const [name, used, total, util, temp] = out.trim().split(',').map(s => s.trim());
  return { name, usedMiB: +used, totalMiB: +total, util: +util, temp: +temp };
});
const ollama = () => cached('ollama', 5000, async () => {
  const get = async u => (await fetch('http://localhost:11434' + u, { signal: AbortSignal.timeout(2000) })).json();
  const [tags, ps, ver] = await Promise.all([get('/api/tags'), get('/api/ps'), get('/api/version')]);
  return {
    up: true, version: ver.version,
    models: tags.models.map(m => ({ name: m.name, sizeGB: +(m.size / 1e9).toFixed(1), quant: m.details?.quantization_level, params: m.details?.parameter_size })),
    loaded: ps.models.map(m => ({ name: m.name, vramGB: +(m.size_vram / 1e9).toFixed(1), until: m.expires_at })),
  };
}).then(v => v || { up: false });

function runs() {
  const root = path.join(BOT, 'runs');
  let dirs = [];
  try { dirs = fs.readdirSync(root).sort(); } catch { }
  return dirs.slice(-60).map(d => {
    const c = json(path.join(root, d, 'claude.json'));
    const r = json(path.join(root, d, 'result.json'));
    const lc = json(path.join(root, d, 'local-coder.json'));
    const cands = json(path.join(root, d, 'candidates.json'), []);
    return {
      id: d,
      at: d.replace(/^(\d{4})(\d{2})(\d{2})-(\d{2})(\d{2})(\d{2})$/, '$1-$2-$3T$4:$5:$6+05:30'),
      candidates: Array.isArray(cands) ? cands.length : 0,
      claude: c ? { cost: c.total_cost_usd || 0, turns: c.num_turns, tokensIn: (c.usage?.input_tokens || 0) + (c.usage?.cache_read_input_tokens || 0) + (c.usage?.cache_creation_input_tokens || 0), tokensOut: c.usage?.output_tokens || 0 } : null,
      local: lc ? { model: lc.model, turns: lc.num_turns, seconds: lc.seconds, ok: lc.ok } : null,
      result: r ? { status: r.status, reason: r.reason, repo: r.repo, issue: r.issue, title: r.title } : null,
    };
  });
}

// IST windows anchored at 19:00
function windows(starts = [19, 0, 5, 10, 15]) {
  const s = [...starts].sort((a, b) => a - b);
  const ist = new Date(Date.now() + 5.5 * 3600e3); // UTC fields now read as IST
  const h = ist.getUTCHours() + ist.getUTCMinutes() / 60;
  let cur = s.filter(x => x <= h).pop();
  const dayStart = Date.UTC(ist.getUTCFullYear(), ist.getUTCMonth(), ist.getUTCDate()) - 5.5 * 3600e3;
  let startMs, endMs;
  if (cur === undefined) { cur = s[s.length - 1]; startMs = dayStart - 864e5 + cur * 3600e3; }
  else startMs = dayStart + cur * 3600e3;
  const i = s.indexOf(cur);
  endMs = i < s.length - 1 ? startMs - cur * 3600e3 + s[i + 1] * 3600e3 : startMs - cur * 3600e3 + 864e5 + s[0] * 3600e3;
  const d = new Date(startMs + 5.5 * 3600e3);
  const id = `${d.getUTCFullYear()}-${String(d.getUTCMonth() + 1).padStart(2, '0')}-${String(d.getUTCDate()).padStart(2, '0')}@${String(cur).padStart(2, '0')}`;
  return { id, start: new Date(startMs).toISOString(), end: new Date(endMs).toISOString(), starts: s };
}

// today's pipeline, read from bot.log (IST date prefix) + all-time coder stats from ledger.jsonl
function pipeline() {
  const today = new Date(Date.now() + 5.5 * 3600e3).toISOString().slice(0, 10);
  const lines = read(path.join(BOT, 'logs', 'bot.log'), '').split(/\r?\n/);
  // keep only lines from real runs: a "[dry run]" header (prefetch/test) switches counting off until the next real header
  const t = []; let dry = false;
  for (const l of lines) {
    if (!l.startsWith(today)) continue;
    if (/=== Run /.test(l)) dry = /\[dry run\]/.test(l);
    if (!dry) t.push(l);
  }
  const nums = (rx) => t.map(l => l.match(rx)).filter(Boolean);
  const sum = (arr, i = 1) => arr.reduce((a, m) => a + Number(m[i]), 0);
  const runs = t.filter(l => /=== Run /.test(l)).length;
  const vetted = nums(/Vetted (\d+) repos.*?; (\d+) candidate issues/);
  const coder = nums(/[Cc]oder: (\S+(?: \S+)*?) finished in (\d+)s.*ok=(True|False)/);
  const reviews = t.filter(l => /Reviewer: Claude reviewing|Claude fallback: model=/.test(l)).length;
  const approved = t.filter(l => /Review: approved /.test(l)).length;
  const prs = t.filter(l => /PR opened: /.test(l)).length;
  // what is happening right now: last line of the newest real run
  let current = null;
  for (let i = lines.length - 1; i >= 0 && i > lines.length - 400; i--) {
    const m = lines[i].match(/^(\S+ \S+) IST  (.*)$/); if (!m) continue;
    if (/\[dry run\]|Dry run finished|Prefetch saved/.test(m[2])) continue;
    current = current || { at: m[1].replace(' ', 'T') + '+05:30', text: m[2] };
    if (/^=== Run /.test(m[2])) { current.runStarted = m[1].replace(' ', 'T') + '+05:30'; break; }
  }
  const lastEnd = [...lines].reverse().find(l => /No PR this window|PR opened|ERROR|Already tried|PR already made|Daily PR cap|Open-PR cap|Another run/.test(l));
  const gem = [...lines].reverse().find(l => /Gemini rate-limited/.test(l));
  const coders = {};
  for (const l of read(path.join(BOT, 'ledger.jsonl'), '').split(/\r?\n/)) {
    try { const e = JSON.parse(l); if (e.ev !== 'coder') continue; const c = coders[e.model] ||= { tries: 0, ok: 0, seconds: 0 }; c.tries++; if (e.ok) c.ok++; c.seconds += e.seconds || 0; } catch { }
  }
  const pool = n => { const v = json(path.join(BOT, n + '.json'), []); return (Array.isArray(v) ? v : [v]).filter(Boolean).map(x => ({ repo: x.repo, issue: x.issue, title: x.title, model: x.model, at: x.at })); };
  let reviewsHour = 0;
  const hourAgo = new Date(Date.now() + 5.5 * 3600e3 - 3600e3).toISOString().slice(0, 19);
  for (const l of tail(path.join(BOT, 'ledger.jsonl'), 300)) { try { const e = JSON.parse(l); if (e.ev === 'review_session' && String(e.at) > hourAgo) reviewsHour++; } catch { } }
  return {
    pending: pool('pending'), ready: pool('ready'), reviewsHour,
    categories: json(path.join(BOT, 'logs', 'categories.json')),
    agyQuota: json(path.join(BOT, 'logs', 'agy-usage.json')),
    pause: (() => { const p = json(path.join(BOT, 'logs', 'pause.json')); return p && Date.parse(p.until) > Date.now() ? p : null; })(),
    claudeLimit: (() => { const l = json(path.join(BOT, 'logs', 'claude-limit.json')); return l && Date.parse(l.until) > Date.now() ? l : null; })(),
    today, runs, candidates: sum(vetted, 2), reposVetted: sum(vetted, 1),
    coderTries: coder.length, coderOk: coder.filter(m => m[3] === 'True').length,
    reviews, approved, prs, current, lastEnd: lastEnd || null,
    geminiLimitedAt: gem ? gem.slice(0, 19).replace(' ', 'T') + '+05:30' : null,
    coders: Object.keys(coders).length ? coders : coderStatsFromLog(lines),
  };
}
function coderStatsFromLog(lines) {
  const out = {};
  for (const l of lines) { const m = l.match(/(?:Local )?[Cc]oder: (\S+(?: \S+)*?) finished in (\d+)s.*ok=(True|False)/); if (!m) continue;
    const c = out[m[1]] ||= { tries: 0, ok: 0, seconds: 0 }; c.tries++; if (m[3] === 'True') c.ok++; c.seconds += +m[2]; }
  return out;
}

// pipeline funnel from ledger.jsonl with optional days (1/7/30), lang, cat filters
const parseAt = s => {
  if (!s) return NaN;
  const str = String(s);
  return Date.parse(/[Zz]|[+-]\d{2}:?\d{2}$/.test(str) ? str : str + '+05:30');
};
const FUNNEL_EVS = new Set(['plan', 'coder', 'review', 'pr', 'pr_merged']);
const isProactive = e => String(e.tag || '').trim().toLowerCase() === 'proactive' || /^lint:/i.test(String(e.source || '').trim());
const issueKey = (r, id, run, idx) => (r && id !== undefined && id !== null && String(id).trim() !== '' && String(id).trim() !== '0')
  ? `${r}#${String(id).trim().toLowerCase()}`
  : `${r || ''}:${run || ''}:${idx}`;
let ledgerCache = { mtime: -1, size: -1, events: [] };
function readLedger() {
  const file = path.join(BOT, 'ledger.jsonl');
  let st; try { st = fs.statSync(file); } catch { ledgerCache = { mtime: -1, size: -1, events: [] }; return []; }
  if (st.mtimeMs === ledgerCache.mtime && st.size === ledgerCache.size) return ledgerCache.events;
  const events = [];
  for (const l of read(file, '').split(/\r?\n/)) {
    if (!l.trim()) continue;
    try { const e = JSON.parse(l); if (e && typeof e === 'object') events.push(e); } catch { }
  }
  ledgerCache = { mtime: st.mtimeMs, size: st.size, events };
  return events;
}
function funnel(daysParam, langParam = '', catParam = '') {
  const d = Number(daysParam);
  const days = d === 1 || d === 7 || d === 30 ? d : 7;
  const lang = String(langParam || '').trim(), langLow = lang.toLowerCase();
  const cat = String(catParam || '').trim(), catLow = cat.toLowerCase();
  const cfg = json(path.join(BOT, 'config.json'), {});
  const catNames = Object.fromEntries((cfg.categories || []).filter(c => c?.id).map(c => [String(c.id).trim().toLowerCase(), String(c.name || c.id)]));
  if (!catNames.general) catNames.general = 'General (language search)';
  const events = readLedger();
  const repoLang = new Map(), repoCat = new Map();
  for (const e of events) {
    const r = e.repo ? String(e.repo).trim().toLowerCase() : '';
    const el = e.lang ? String(e.lang).trim() : '';
    const ec = e.cat ? String(e.cat).trim() : '';
    if (r && el) repoLang.set(r, el);
    if (r && ec) repoCat.set(r, ec);
  }
  const cutoff = Date.now() - days * 864e5;
  const langMap = new Map(), catMap = new Map();
  const sets = { planned: new Set(), coded: new Set(), testsPassed: new Set(), approved: new Set(), prOpened: new Set(), merged: new Set() };
  let totalEvents = 0;
  for (let i = 0; i < events.length; i++) {
    const e = events[i];
    const t = parseAt(e.at);
    if (Number.isNaN(t) || t < cutoff || !FUNNEL_EVS.has(e.ev)) continue;
    const r = e.repo ? String(e.repo).trim().toLowerCase() : '';
    const evLang = e.lang ? String(e.lang).trim() : (r ? repoLang.get(r) || '' : '');
    const evCat = e.cat ? String(e.cat).trim() : (r ? repoCat.get(r) || '' : '');
    if (evLang) { const lo = evLang.toLowerCase(); if (!langMap.has(lo)) langMap.set(lo, evLang); }
    if (evCat) { const lo = evCat.toLowerCase(); if (!catMap.has(lo)) catMap.set(lo, evCat); }
    if (langLow && evLang.toLowerCase() !== langLow) continue;
    if (catLow && evCat.toLowerCase() !== catLow) continue;
    totalEvents++;
    if (e.ev === 'plan') sets.planned.add(issueKey(r, e.issue, e.run, i));
    else if (e.ev === 'coder') {
      const k = issueKey(r, e.tag, e.run, i);
      if (Number(e.commits) > 0) sets.coded.add(k);
      // proactive coder runs use $needTests=$false, so ok===true alone does not prove tests passed
      if (e.testsPassed === true || (e.testsPassed === undefined && e.ok === true && !isProactive(e))) sets.testsPassed.add(k);
    } else if (e.ev === 'review' && (e.status === 'ready' || e.approved === true)) {
      sets.approved.add(issueKey(r, e.issue, e.run, i));
    } else if (e.ev === 'pr') {
      sets.prOpened.add(e.url ? String(e.url).trim().toLowerCase() : `${r}:${e.run || ''}:${i}`);
    } else if (e.ev === 'pr_merged') {
      sets.merged.add(e.url ? String(e.url).trim().toLowerCase() : `${r}:${e.run || ''}:${i}`);
    }
  }
  const counts = Object.fromEntries(Object.entries(sets).map(([k, s]) => [k, s.size]));
  const defs = [
    ['planned', 'Candidates planned'], ['coded', 'Coded with commits'], ['testsPassed', 'Tests passed'],
    ['approved', 'Claude approved'], ['prOpened', 'PR opened'], ['merged', 'Merged'],
  ];
  let dropIdx = -1, maxDrop = 0, maxDropPct = 0;
  const stages = defs.map(([key, label], i) => {
    const count = counts[key];
    const prev = i > 0 ? counts[defs[i - 1][0]] : null;
    const conv = prev && prev > 0 ? Math.round((count / prev) * 100) : null;
    const drop = prev !== null && prev > count ? prev - count : 0;
    const dropPct = prev && prev > 0 && drop > 0 ? Math.round((drop / prev) * 100) : 0;
    if (drop > maxDrop || (drop > 0 && drop === maxDrop && dropPct > maxDropPct)) {
      maxDrop = drop; maxDropPct = dropPct; dropIdx = i;
    }
    return { key, label, count, conv, drop, biggestDrop: false };
  });
  if (dropIdx >= 0) stages[dropIdx].biggestDrop = true;
  const langs = [...langMap.values()].sort((a, b) => a.localeCompare(b));
  const cats = [...catMap.values()].sort((a, b) => a.localeCompare(b)).map(id => ({ id, name: catNames[id.toLowerCase()] || id }));
  return { days, lang, cat, totalEvents, langs, cats, stages, biggestDrop: dropIdx >= 0 ? stages[dropIdx].key : null };
}

async function status() {
  const cfg = json(path.join(BOT, 'config.json'), {});
  const state = json(path.join(BOT, 'state.json'), {});
  const [t, g, o] = await Promise.all([task(), gpu(), ollama()]);
  return {
    now: new Date().toISOString(),
    window: windows(cfg.windowStartHours),
    config: cfg, task: t, gpu: g, ollama: o, pipeline: pipeline(),
    state: { windows: state.windows || [], prs: state.prs || [], blockedRepos: state.blockedRepos || [], attempted: (state.attemptedIssues || []).length },
    runs: runs(),
    bench: json(path.join(BOT, 'bench', 'results.json')),
    progress: (() => { const p = json(path.join(DIR, 'progress.json'), []); return Array.isArray(p) ? p : []; })(),
  };
}

function tail(file, n) {
  const t = read(file, '');
  return t.split(/\r?\n/).filter(Boolean).slice(-n);
}

/* ---------- live coding + model activity ---------- */
const clip = (s, n) => { s = String(s ?? ''); return s.length > n ? s.slice(0, n) + ' …' : s; };
const rel = (p, root) => root && typeof p === 'string' ? p.replace(root + '\\', '').replace(root + '/', '').replace(root, '.') : p;
function toolDetail(name, inp = {}, root) {
  const i = inp || {};
  const f = i.file_path || i.Path || i.path || i.AbsolutePath || i.TargetFile;
  if (i.command || i.CommandLine) return clip(i.command || i.CommandLine, 300);
  if (i.pattern || i.Query) return `${i.pattern || i.Query}${i.path ? '  in ' + rel(i.path, root) : ''}`;
  if (f) return rel(f, root) + (i.old_string ? `  (replace ${String(i.old_string).split('\n').length} line${String(i.old_string).split('\n').length > 1 ? 's' : ''})` : '');
  return clip(JSON.stringify(i), 300);
}
// Parse one coder stream (Claude Code stream-json or agy stream-json) into readable steps.
function parseStream(file, root) {
  const txt = read(file, ''); if (!txt) return { steps: [], result: null };
  let t0 = 0; try { t0 = fs.statSync(file).birthtimeMs || fs.statSync(file).ctimeMs; } catch { }
  let clock = t0; const steps = []; let result = null; const agyText = {};
  for (const line of txt.split(/\r?\n/)) {
    if (!line || line.includes('"thinking_tokens"') && line.includes('"subtype"')) continue;
    let e; try { e = JSON.parse(line); } catch { continue; }
    if (e.timestamp) clock = Date.parse(e.timestamp) || clock;
    const at = new Date(clock).toISOString();
    if (e.type === 'assistant') {
      for (const c of e.message?.content || []) {
        if (c.type === 'text' && c.text?.trim()) steps.push({ at, kind: 'say', text: clip(c.text, 4000) });
        else if (c.type === 'thinking' && c.thinking?.trim()) steps.push({ at, kind: 'think', text: clip(c.thinking, 2000) });
        else if (c.type === 'tool_use') steps.push({ at, kind: 'tool', id: c.id, name: c.name, detail: toolDetail(c.name, c.input, root) });
      }
    } else if (e.type === 'user') {
      for (const c of e.message?.content || []) if (c.type === 'tool_result') {
        const body = Array.isArray(c.content) ? c.content.map(x => x.text || '').join('\n') : c.content;
        const tool = steps.findLast?.(s => s.id === c.tool_use_id);
        if (tool) { tool.output = clip(body, 2500); tool.error = !!c.is_error; }
      }
    } else if (e.type === 'result' || (e.total_cost_usd !== undefined && !e.type)) {
      result = { ok: !e.is_error, turns: e.num_turns, cost: e.total_cost_usd, text: clip(e.result, 2000) };
    } else if (e.event === 'step_update') {
      const s = e.step_update; if (s.duration_seconds) clock += s.duration_seconds * 1000;
      if (s.step_type === 'agent_response') {
        agyText[s.step_index] = (agyText[s.step_index] || '') + (s.text_delta || '');
        if (s.state === 'DONE' && agyText[s.step_index]?.trim()) steps.push({ at: new Date(clock).toISOString(), kind: 'say', text: clip(agyText[s.step_index], 4000) });
      } else if (s.step_type === 'tool' && s.state === 'DONE') {
        const ti = s.tool_info || {};
        steps.push({ at: new Date(clock).toISOString(), kind: 'tool', name: s.tool_name, detail: toolDetail(s.tool_name, ti.parameters, root), output: clip(ti.output || ti.result || s.output || '', 2500), error: s.error ? true : false });
      }
    } else if (e.event === 'result') {
      const r = e.result || {}; result = { ok: r.status === 'SUCCESS', turns: r.num_turns, text: clip(r.response || r.error, 2000) };
    }
  }
  // agy: an unfinished response still streaming
  for (const [k, v] of Object.entries(agyText)) if (v.trim() && !steps.some(s => s.kind === 'say' && s.text === clip(v, 4000))) { steps.push({ at: new Date(clock).toISOString(), kind: 'say', text: clip(v, 4000), streaming: true }); break; }
  return { steps: steps.slice(-400), result };
}
const git = (cwd, args) => new Promise(r => execFile('git', ['-C', cwd, ...args], { timeout: 8000, windowsHide: true, maxBuffer: 8 << 20 }, (e, out) => r(e ? '' : out)));
async function workDiff(wp) {
  if (!wp || !fs.existsSync(path.join(wp, '.git'))) return null;
  const base = ((await git(wp, ['for-each-ref', '--format=%(objectname)', 'refs/remotes'])).split(/\s+/)[0]) || 'HEAD';
  const [stat, diff, untracked, head] = await Promise.all([
    git(wp, ['diff', '--numstat', base]), git(wp, ['diff', '--no-color', '-U3', base]),
    git(wp, ['ls-files', '--others', '--exclude-standard']), git(wp, ['log', '--oneline', `${base}..HEAD`]),
  ]);
  const files = stat.split(/\r?\n/).filter(Boolean).map(l => { const [a, d, f] = l.split('\t'); return { file: f, add: +a || 0, del: +d || 0 }; });
  const extra = untracked.split(/\r?\n/).filter(f => f && !/^\.venv|node_modules|__pycache__|BOT_RESULT|\.pytest_cache/.test(f)).slice(0, 20);
  let newFiles = '';
  for (const f of extra) { const c = read(path.join(wp, f), '').replace(/\r?\n$/, ''); if (c.length < 60000) { const ls = c.split(/\r?\n/); files.push({ file: f, add: ls.length, del: 0, untracked: true }); newFiles += `diff --git a/${f} b/${f}\nnew file\n--- /dev/null\n+++ b/${f}\n@@ -0,0 +1,${ls.length} @@\n` + ls.slice(0, 300).map(x => '+' + x).join('\n') + '\n'; } }
  return { files, diff: clip(diff + newFiles, 300000), commits: head.split(/\r?\n/).filter(Boolean) };
}

// ---------- IDE view: file tree and file contents of the live session's working copy ----------
const SECRET = /(^|[\\/])(gemini\.key|[^\\/]*\.key|ntfy\.topic|\.env[^\\/]*|state\.json|ledger\.jsonl)$/i;
async function liveTree() {
  const lv = json(path.join(BOT, 'logs', 'live.json')); const wp = lv?.workPath;
  if (!wp || !fs.existsSync(path.join(wp, '.git'))) return { files: [] };
  const [tracked, other] = await Promise.all([git(wp, ['ls-files']), git(wp, ['ls-files', '--others', '--exclude-standard'])]);
  const files = [...tracked.split(/\r?\n/), ...other.split(/\r?\n/)].filter(f => f && !SECRET.test(f) && !/^(\.venv|node_modules)\//.test(f)).slice(0, 4000);
  return { root: path.basename(wp), files };
}
async function liveFile(rel) {
  const lv = json(path.join(BOT, 'logs', 'live.json')); const wp = lv?.workPath;
  if (!wp || !rel || SECRET.test(rel)) return { error: 'not available' };
  const full = path.resolve(wp, rel);
  if (!full.startsWith(path.resolve(wp) + path.sep)) return { error: 'outside the working copy' };
  let st; try { st = fs.statSync(full); } catch { return { error: 'deleted', deleted: true } }
  if (st.isDirectory() || st.size > 600000) return { error: st.isDirectory() ? 'folder' : 'file too large to show' };
  const text = read(full, '');
  if (/\u0000/.test(text.slice(0, 4000))) return { error: 'binary file' };
  const base = ((await git(wp, ['for-each-ref', '--format=%(objectname)', 'refs/remotes'])).split(/\s+/)[0]) || 'HEAD';
  const d = await git(wp, ['diff', '-U0', '--no-color', base, '--', rel]);
  const added = [], removedAt = {};
  for (const m of d.matchAll(/^@@ -\d+(?:,(\d+))? \+(\d+)(?:,(\d+))? @@/gm)) {
    const del = m[1] === undefined ? 1 : +m[1], start = +m[2], n = m[3] === undefined ? 1 : +m[3];
    for (let i = 0; i < n; i++) added.push(start + i);
    if (del) removedAt[n ? start : start + 1] = (removedAt[n ? start : start + 1] || 0) + del;
  }
  const isNew = !(await git(wp, ['ls-files', '--', rel])).trim();
  return { path: rel, text, added: isNew ? text.split(/\r?\n/).map((_, i) => i + 1) : added, removedAt, size: st.size, mtime: st.mtime.toISOString() };
}

// ---------- self-work mode ----------
const SELF_REPO = () => (json(path.join(BOT, 'config.json'), {}).selfRepo || '');
const selfPrs = () => cached('selfprs', 45000, async () => {
  const o = await run('gh', ['pr', 'list', '-R', SELF_REPO(), '--label', 'self-work', '--state', 'all', '--limit', '15', '--json', 'number,title,state,url,labels,createdAt,headRefName'], 20000);
  return o ? JSON.parse(o) : [];
});
const selfBacklog = () => cached('selfbl', 45000, async () => {
  const o = await run('gh', ['issue', 'list', '-R', SELF_REPO(), '--label', 'self-work', '--state', 'open', '--limit', '30', '--json', 'number,title,labels,url'], 20000);
  return o ? JSON.parse(o) : [];
});
async function live() {
  const lv = json(path.join(BOT, 'logs', 'live.json'));
  if (!lv) return { session: null };
  const fresh = lv.updated && Date.now() - Date.parse(lv.updated) < 3 * 3600e3;
  const st = parseStream(lv.stream, lv.workPath);
  let lastWrite = null; try { lastWrite = fs.statSync(lv.stream).mtime.toISOString(); } catch { }
  return { session: { ...lv, active: !!lv.active && fresh, lastWrite }, ...st, work: await cached('diff:' + lv.workPath, 2500, () => workDiff(lv.workPath)) };
}
// everything every model did, newest last: small-model calls + coder/reviewer steps from recent runs
function activity(n = 300) {
  const ev = [];
  for (const l of tail(path.join(BOT, 'logs', 'models.jsonl'), 400)) { try { const e = JSON.parse(l); ev.push({ at: e.at, model: e.model, kind: 'call', task: e.task, repo: e.repo, seconds: e.seconds, prompt: e.prompt, reply: e.reply }); } catch { } }
  let dirs = []; try { dirs = fs.readdirSync(path.join(BOT, 'runs')).sort().slice(-6); } catch { }
  for (const d of dirs) {
    const dir = path.join(BOT, 'runs', d); let fl = []; try { fl = fs.readdirSync(dir).filter(f => f.endsWith('.stream.jsonl')); } catch { }
    for (const f of fl) {
      const model = f === 'claude.stream.jsonl' ? 'Claude' : (f.match(/^local-\d+-(.+?)\.json\.stream/)?.[1] || f).replace(/_/g, '.').replace(/^agy\./, '');
      const { steps, result } = parseStream(path.join(dir, f));
      for (const s of steps) ev.push({ at: s.at, model, kind: s.kind, run: d, name: s.name, text: s.text || s.detail, output: s.output, error: s.error });
      if (result) ev.push({ at: steps.at?.(-1)?.at || null, model, kind: 'done', run: d, text: `${result.ok ? 'finished' : 'failed'}${result.turns ? ` · ${result.turns} turns` : ''}${result.cost ? ` · $${result.cost.toFixed(2)}` : ''}`, output: result.text });
    }
  }
  return ev.filter(e => e.at).sort((a, b) => a.at.localeCompare(b.at)).slice(-n);
}

const MIME = { '.html': 'text/html', '.js': 'text/javascript', '.css': 'text/css', '.woff2': 'font/woff2', '.woff': 'font/woff', '.svg': 'image/svg+xml', '.json': 'application/json' };
const handler = async (req, res) => {
  const url = new URL(req.url, 'http://x');
  try {
    if (url.pathname === '/api/status') {
      res.writeHead(200, { 'content-type': 'application/json', 'cache-control': 'no-store' });
      return res.end(JSON.stringify(await status()));
    }
    if (url.pathname === '/api/funnel') {
      res.writeHead(200, { 'content-type': 'application/json', 'cache-control': 'no-store' });
      return res.end(JSON.stringify(funnel(url.searchParams.get('days'), url.searchParams.get('lang'), url.searchParams.get('cat'))));
    }
    if (url.pathname === '/api/live') {
      res.writeHead(200, { 'content-type': 'application/json', 'cache-control': 'no-store' });
      return res.end(JSON.stringify(await live()));
    }
    if (url.pathname === '/api/live/tree') {
      res.writeHead(200, { 'content-type': 'application/json', 'cache-control': 'no-store' });
      return res.end(JSON.stringify(await cached('tree', 4000, liveTree)));
    }
    if (url.pathname === '/api/live/file') {
      res.writeHead(200, { 'content-type': 'application/json', 'cache-control': 'no-store' });
      return res.end(JSON.stringify(await liveFile(url.searchParams.get('f') || '')));
    }
    if (url.pathname === '/api/self' && req.method === 'GET') {
      const [prs, backlog] = await Promise.all([selfPrs(), selfBacklog()]);
      res.writeHead(200, { 'content-type': 'application/json', 'cache-control': 'no-store' });
      return res.end(JSON.stringify({ status: json(path.join(BOT, 'logs', 'self-work.json')), prs, backlog }));
    }
    if (url.pathname === '/api/self' && req.method === 'POST') {
      const origin = req.headers.origin;
      if ((origin && !/^http:\/\/(localhost|127\.0\.0\.1|\[::1\]):\d+$/.test(origin)) || !String(req.headers['content-type'] || '').startsWith('application/json')) { res.writeHead(403); return res.end(); }
      let body = ''; for await (const ch of req) { body += ch; if (body.length > 8000) break; }
      let b = {}; try { b = JSON.parse(body); } catch { }
      const reply = (code, o) => { res.writeHead(code, { 'content-type': 'application/json' }); return res.end(JSON.stringify(o)); };
      if (b.action === 'start' || b.action === 'morning') {
        const st = json(path.join(BOT, 'logs', 'self-work.json'));
        if (st?.active && Date.now() - Date.parse(st.updated || 0) < 3 * 3600e3) return reply(409, { error: 'self-work is already running' });
        const name = b.action === 'start' ? 'ClaudeOssBotSelfWork' : 'ClaudeOssBotSelfMerge';
        const ok = await run('powershell.exe', ['-NoProfile', '-Command', `Start-ScheduledTask -TaskName ${name}; 'ok'`]);
        return reply(ok ? 200 : 500, ok ? { ok: true } : { error: 'could not start the task' });
      }
      if (b.action === 'add') {
        const title = String(b.title || '').trim().slice(0, 200), text = String(b.body || '').trim().slice(0, 6000);
        if (title.length < 4) return reply(400, { error: 'title too short' });
        const o = await run('gh', ['issue', 'create', '-R', SELF_REPO(), '--title', title, '--body', text || title, '--label', 'self-work'], 20000);
        delete cache.selfbl;
        return reply(o ? 200 : 500, o ? { ok: true, url: o.trim() } : { error: 'gh issue create failed' });
      }
      return reply(400, { error: 'unknown action' });
    }
    if (url.pathname === '/api/activity') {
      res.writeHead(200, { 'content-type': 'application/json', 'cache-control': 'no-store' });
      return res.end(JSON.stringify(activity(Math.min(1000, +url.searchParams.get('n') || 300))));
    }
    if (url.pathname === '/api/coders' && req.method === 'GET') {
      const cfg = json(path.join(BOT, 'config.json'), {});
      const bench = json(path.join(BOT, 'bench', 'results.json'), []);
      res.writeHead(200, { 'content-type': 'application/json', 'cache-control': 'no-store' });
      return res.end(JSON.stringify({ coders: cfg.coders || [], primary: cfg.primaryCoder || null, bench: Array.isArray(bench) ? bench : [bench] }));
    }
    if (url.pathname === '/api/primary-coder' && req.method === 'POST') {
      // local dashboard only: same-origin, JSON body (forces a CORS preflight for other sites), value must be a configured coder
      const origin = req.headers.origin;
      if ((origin && !/^http:\/\/(localhost|127\.0\.0\.1|\[::1\]):\d+$/.test(origin)) || !String(req.headers['content-type'] || '').startsWith('application/json')) { res.writeHead(403); return res.end(); }
      let body = ''; for await (const ch of req) { body += ch; if (body.length > 2000) break; }
      let model; try { model = JSON.parse(body).model; } catch { }
      const file = path.join(BOT, 'config.json');
      const cfg = JSON.parse(read(file, '{}'));
      if (!model || !(cfg.coders || []).includes(model)) { res.writeHead(400, { 'content-type': 'application/json' }); return res.end(JSON.stringify({ error: 'unknown coder' })); }
      cfg.primaryCoder = model;
      fs.writeFileSync(file, '\uFEFF' + JSON.stringify(cfg, null, 4), 'utf8');
      res.writeHead(200, { 'content-type': 'application/json' });
      return res.end(JSON.stringify({ ok: true, primary: model }));
    }
    if (url.pathname === '/api/log') {
      const which = url.searchParams.get('f') === 'ollama' ? 'setup-ollama.log' : 'bot.log';
      res.writeHead(200, { 'content-type': 'application/json', 'cache-control': 'no-store' });
      return res.end(JSON.stringify(tail(path.join(BOT, 'logs', which), Math.min(500, +url.searchParams.get('n') || 200))));
    }
    let p = path.join(DIR, 'dist', decodeURIComponent(url.pathname));
    if (!p.startsWith(path.join(DIR, 'dist'))) { res.writeHead(403); return res.end(); }
    if (!fs.existsSync(p) || fs.statSync(p).isDirectory()) p = path.join(DIR, 'dist', 'index.html');
    res.writeHead(200, { 'content-type': MIME[path.extname(p)] || 'application/octet-stream' });
    fs.createReadStream(p).pipe(res);
  } catch (e) {
    res.writeHead(500); res.end(String(e));
  }
};
// never die on a stray error: log it and keep serving (the scheduler restarts us if we do exit)
const crashLog = path.join(BOT, 'logs', 'dashboard.log');
const note = (kind, e) => { try { fs.appendFileSync(crashLog, `${new Date().toISOString()} ${kind}: ${e?.stack || e}\n`); } catch { } };
process.on('uncaughtException', e => note('uncaughtException', e));
process.on('unhandledRejection', e => note('unhandledRejection', e));
process.on('SIGINT', () => { note('exit', 'SIGINT (console closed or Ctrl+C)'); process.exit(0); });
process.on('SIGBREAK', () => { note('exit', 'SIGBREAK'); process.exit(0); });
note('start', `pid ${process.pid}`);

// listen on IPv4 and IPv6 loopback: browsers often resolve "localhost" to ::1
http.createServer(handler).listen(PORT, '127.0.0.1', () => console.log(`dashboard on http://localhost:${PORT}`));
http.createServer(handler).listen(PORT, '::1').on('error', () => {});
