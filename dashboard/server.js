// OSS-bot dashboard backend: zero-dependency Node server. Serves dist/ and a JSON API.
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { execFile } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const DIR = path.dirname(fileURLToPath(import.meta.url));
const BOT_OVERRIDE = process.env.BOT_DIR ? path.resolve(process.env.BOT_DIR) : null;
const BOT = BOT_OVERRIDE || path.resolve(DIR, '..');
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
    "$i=Get-ScheduledTaskInfo ClaudeOssBot; $t=Get-ScheduledTask ClaudeOssBot; $r=@(Get-CimInstance Win32_Process -Filter \"Name='powershell.exe'\" | Where-Object { $_.CommandLine -match 'run\\.ps1' -and $_.CommandLine -notmatch '-Prefetch|-DryRun' }).Count; @{state=$(if ($r) { 'Running' } else { [string]$t.State }); last=$i.LastRunTime.ToString('o'); next=$i.NextRunTime.ToString('o'); result=$i.LastTaskResult} | ConvertTo-Json"]);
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
    try { const e = JSON.parse(l); if (e.ev !== 'coder' || e.source === 'replay') continue; const c = coders[e.model] ||= { tries: 0, ok: 0, seconds: 0 }; c.tries++; if (e.ok) c.ok++; c.seconds += e.seconds || 0; } catch { }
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

const parseIst = s => {
  if (!s) return NaN;
  const str = String(s);
  return Date.parse(/(?:Z|[+-]\d\d:?\d\d)$/i.test(str) ? str : str + '+05:30');
};

const hasField = (obj, key) => obj[key] !== undefined && obj[key] !== null;
const isIssueKind = e => {
  const k = typeof e.kind === 'string' ? e.kind.trim().toLowerCase() : '';
  return !k || k === 'issue';
};

function funnel(daysParam, langParam, catParam) {
  const d = Number(daysParam);
  const days = Number.isFinite(d) && d >= 1 ? Math.min(365, Math.floor(d)) : 7;
  const langFilter = String(langParam || '').trim().toLowerCase();
  const catFilter = String(catParam || '').trim().toLowerCase();
  const cut = Date.now() - days * 864e5;
  const events = [], repoLang = new Map(), repoCat = new Map(), langs = new Map(), cats = new Map();

  for (const l of read(path.join(BOT, 'ledger.jsonl'), '').split(/\r?\n/)) {
    if (!l) continue;
    let e;
    try { e = JSON.parse(l); } catch { continue; }
    if (!e || e.source === 'replay') continue;
    const isIssue = isIssueKind(e);
    const rawLang = typeof e.lang === 'string' ? e.lang.trim() : '';
    const rawCat = typeof e.cat === 'string' ? e.cat.trim() : '';
    const lk = rawLang.toLowerCase(), ck = rawCat.toLowerCase();
    if (isIssue) {
      if (e.repo && lk) repoLang.set(e.repo, lk);
      if (e.repo && ck) repoCat.set(e.repo, ck);
      if (lk && !langs.has(lk)) langs.set(lk, rawLang);
      if (ck && !cats.has(ck)) cats.set(ck, rawCat);
    }
    const t = parseIst(e.at);
    if (!Number.isFinite(t) || t < cut) continue;
    events.push({ e, isIssue, lk, ck });
  }

  let planned = 0, coded = 0, testsPassed = 0, approved = 0, prs = 0, merged = 0;
  const other = { approved: 0, pr: 0, merged: 0, byKind: {} };
  const addOther = (kind, field) => {
    other[field]++;
    const entry = other.byKind[kind] ||= { approved: 0, pr: 0, merged: 0 };
    entry[field]++;
  };
  for (const { e, isIssue, lk, ck } of events) {
    const effLang = hasField(e, 'lang') ? lk : (e.repo ? repoLang.get(e.repo) || '' : '');
    const effCat = hasField(e, 'cat') ? ck : (e.repo ? repoCat.get(e.repo) || '' : '');
    if (langFilter && effLang !== langFilter) continue;
    if (catFilter && effCat !== catFilter) continue;
    const isApprovedReview = e.ev === 'review' && (e.status === 'ready' || e.approved === true);
    if (!isIssue) {
      const kind = String(e.kind).trim().toLowerCase();
      if (isApprovedReview) addOther(kind, 'approved');
      else if (e.ev === 'pr') addOther(kind, 'pr');
      else if (e.ev === 'pr_merged') addOther(kind, 'merged');
      continue;
    }
    if (e.ev === 'plan') planned++;
    else if (e.ev === 'coder' && Number(e.commits) > 0) {
      coded++;
      if (e.ok === true) testsPassed++;
    } else if (isApprovedReview) approved++;
    else if (e.ev === 'pr') prs++;
    else if (e.ev === 'pr_merged') merged++;
  }

  const raw = [
    { key: 'planned', label: 'Candidates planned', count: planned },
    { key: 'coded', label: 'Coded with commits', count: coded },
    { key: 'tests_passed', label: 'Tests passed', count: testsPassed },
    { key: 'approved', label: 'Claude approved', count: approved },
    { key: 'pr', label: 'PR opened', count: prs },
    { key: 'merged', label: 'Merged', count: merged },
  ];
  let biggestDrop = null, bestDrop = 0, bestPct = 0;
  const stages = raw.map((s, i) => {
    if (i === 0) return { ...s, convPct: null, drop: 0, dropPct: 0 };
    const prev = raw[i - 1].count;
    const convPct = prev > 0 ? Math.round((s.count / prev) * 100) : null;
    const drop = prev > s.count ? prev - s.count : 0;
    const dropPct = prev > 0 && drop > 0 ? Math.round((drop / prev) * 100) : 0;
    if (drop > bestDrop || (drop > 0 && drop === bestDrop && dropPct > bestPct)) {
      bestDrop = drop; bestPct = dropPct; biggestDrop = s.key;
    }
    return { ...s, convPct, drop, dropPct };
  });

  const opts = m => [...m.entries()].sort((a, b) => a[0].localeCompare(b[0])).map(([value, label]) => ({ value, label }));
  return { days, lang: langFilter, cat: catFilter, languages: opts(langs), categories: opts(cats), stages, biggestDrop, biggestDropBy: 'count', other };
}

function quotaHistory() {
  const cut = Date.now() - 14 * 864e5;
  const history = [];
  for (const l of read(path.join(BOT, 'logs', 'agy-usage-history.jsonl'), '').split(/\r?\n/)) {
    if (!l) continue;
    try {
      const e = JSON.parse(l);
      const t = Date.parse(e.at);
      if (!Number.isFinite(t) || t < cut || !e.window || !Number.isFinite(e.remaining)) continue;
      history.push({ at: e.at, window: e.window, remaining: e.remaining });
    } catch { }
  }
  history.sort((a, b) => Date.parse(a.at) - Date.parse(b.at));
  const lim = json(path.join(BOT, 'logs', 'claude-limit.json'));
  const claudeLimit = lim ? { ...lim, active: Number.isFinite(Date.parse(lim.until)) && Date.parse(lim.until) > Date.now() } : null;
  return { current: json(path.join(BOT, 'logs', 'agy-usage.json')), history, claudeLimit };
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

/* ---------- Precinct / office view ---------- */
const extractUrl = s => (String(s || '').match(/https:\/\/github\.com\/\S+?(?=[),.;\]"']*(?:\s|$))/) || [])[0] || null;
const extractRepo = s => {
  const str = String(s || '');
  // Prefer explicit owner/repo#issue mentions first
  const withIssue = str.match(/\b([A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+)#(\d+)\b/);
  if (withIssue) return { repo: withIssue[1], issue: +withIssue[2] };
  const m = str.match(/\b([A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+)(?=\s|:|,|\)|;|\.|$)/);
  if (!m) return { repo: null, issue: null };
  const [owner, name] = m[1].split('/');
  // Reject abbreviations (CLA/DCO, CI/CD, PR/MR, etc.) and common code/dir prefixes
  if (/^[A-Z]{2,6}\/[A-Z]{2,6}$/.test(m[1])) return { repo: null, issue: null };
  if (/^(http|https|logs|runs|work|Python|Go|TypeScript|Rust|JavaScript|Node|React|a|b|src|lib|pkg|cmd|app|doc|docs|test|tests|model|models|internal|tree|net|org|com|java|main|api|ui|cli|core|util|utils|config|bin|dist|build)$/i.test(owner)) return { repo: null, issue: null };
  if (/^(java|ts|tsx|js|jsx|py|go|rs|md|json|yaml|yml|toml|txt|xml|css|html)$/i.test(name)) return { repo: null, issue: null };
  return { repo: m[1], issue: null };
};
const extractRepoFromUrl = u => {
  const m = String(u || '').match(/github\.com\/([^/\s]+\/[^/\s]+)\/(?:pull|issues)\/(\d+)/);
  return m ? { repo: m[1], issue: +m[2] } : { repo: null, issue: null };
};

function parseBotEvent(line) {
  const m = line.match(/^(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}) IST  (.*)$/);
  if (!m) return null;
  const at = m[1].replace(' ', 'T') + '+05:30';
  const text = m[2].trim();
  const url = extractUrl(text);
  const urlRef = url ? extractRepoFromUrl(url) : { repo: null, issue: null };
  const ref = urlRef.repo ? urlRef : extractRepo(text);
  const mk = (type, station, extra = {}) => ({
    at, type, station, text,
    ...(ref.repo ? { repo: ref.repo } : {}),
    ...(ref.issue != null ? { issue: ref.issue } : {}),
    ...(url ? { url } : {}),
    ...extra,
  });
  const mkNoRepo = (type, station, extra = {}) => ({
    at, type, station, text,
    ...(url ? { url } : {}),
    ...extra,
  });

  if (/^=== Run /.test(text)) return mk('run_start', 'front-desk');
  if (/^(Run done:|No fix this run:|No PR this window|Dry run finished|Three errors already|Bot paused until)/.test(text)) return mk('run_end', 'front-desk');
  if (/^Another run is in progress/.test(text)) return mkNoRepo('log', 'front-desk');
  if (/Starting the next run now/.test(text)) return mk('run_start', 'front-desk');
  if (/^PR merged:/.test(text)) return mk('pr_merged', 'case-board');
  if (/was closed but the maintainer applied/.test(text)) return mk('pr_applied', 'case-board');
  if (/was closed unmerged|was closed by the bot itself|Closed stale PR/.test(text)) return mk('pr_closed', 'case-board');
  if (/^PR opened:/.test(text)) return mk('pr_opened', 'mailroom');
  if (/^Replied on /.test(text)) return mk('followup_reply', 'case-board');
  if (/^Withdrew /.test(text)) return mk('withdraw', 'case-board');
  if (/asks for a CLA\/DCO signature|needs you|may need you/i.test(text)) return mk('needs_you', 'case-board');
  if (/^CI fix pushed|^CI fix:.*looking at/.test(text)) return mk('ci_fix', 'case-board');
  if (/^CI fail/i.test(text)) return mk('ci_fail', 'case-board');
  if (/^Claude plan limit reached|Review interrupted by the Claude plan limit/.test(text)) return mk('claude_paused', 'review');
  if (/agy coders paused|below reserve, agy coders paused/.test(text)) return mk('agy_paused', 'server-closet');
  if (/Gemini rate-limited|Gemini key \d+ rate-limited/.test(text)) return mk('gemini_rate_limited', 'briefing');
  if (/^Expired:/.test(text)) return mk('expired', 'evidence');
  if (/^ERROR:|timed out|gh pr create failed|push to fork failed|could not clone|Clone failed/.test(text)) return mk('error', /gh pr create/.test(text) ? 'mailroom' : /Clone failed|could not clone/.test(text) ? 'supply' : 'front-desk');
  if (/^Review: approved |^Approved /.test(text)) return mk('approve', 'review');
  if (/^Review: declined |^Declined:/.test(text)) return mk('decline', 'review');
  if (/^Reviewer: Claude reviewing|^Claude fallback:/.test(text)) return mk('review_start', 'review');
  if (/^Pre-review check rejected |^Validation failed, PR not opened:/.test(text)) return mk('gate_reject', 'sergeant');
  if (/^Coder: .+ finished in /.test(text)) {
    const ok = /ok=True/.test(text);
    const st = /agy:|Helium/i.test(text) ? 'desk-helium' : 'desk-mimo';
    return mk('coder_done', st, { ok });
  }
  if (/^Coder: tests (actually )?pass/.test(text)) return mk('test_pass', 'forensics');
  if (/^Coder: tests fail/.test(text)) return mk('test_fail', 'forensics');
  if (/retry done|retrying once|retrying .+ with/.test(text)) return mk('retry', /mimo|qwen|local/i.test(text) && !/agy|Helium/i.test(text) ? 'desk-mimo' : /agy|Helium/i.test(text) ? 'desk-helium' : 'forensics');
  if (/working on |^Proactive: .+ fixing /.test(text)) {
    const st = /agy:|Helium/i.test(text) ? 'desk-helium' : 'desk-mimo';
    return mk('coding', st);
  }
  if (/^Local coder: preparing /.test(text)) {
    const tm = text.match(/preparing\s+\S+\s+\((.+)\)\s*$/);
    return mk('coding', 'supply', tm ? { title: tm[1].slice(0, 120) } : {});
  }
  if (/^Setup \(/.test(text)) {
    const fail = /(\d+) failed/.exec(text);
    const ok = /(\d+) ok/.exec(text);
    return mk(fail && +fail[1] > 0 && (!ok || +ok[1] === 0) ? 'setup_fail' : 'setup_ok', 'supply');
  }
  if (/^Planner: not feasible/.test(text)) return mkNoRepo('plan_infeasible', 'briefing');
  if (/^Planner: /.test(text)) return mkNoRepo('plan', 'briefing');
  if (/^(Located code context:|Coder order )/.test(text)) return mkNoRepo('log', 'briefing');
  if (/^Local triage:|^Triage:/.test(text)) return mk('triage', 'triage');
  if (/^Vetted \d+ repos/.test(text)) return mkNoRepo('vet_reject', 'records');
  if (/^Skip |^Repo pool:|^Queued fix .* dropped/.test(text)) return mk('vet_reject', 'records');
  if (/^Global issue search:|^Repo-first fallback|^Issue sources:|^Category |^Repo pool by category|^Proactive: scanning|^Typo scan:|^Typo:|^Using prefetched queue|^Prefetch saved:|^No candidates/.test(text)) return mk('discovery', 'dispatch');
  if (/^Queued for review:/.test(text)) return mk('queued', 'evidence');
  if (/^Queues:|^Backlog full|^Daily PR cap|^Open-PR cap/.test(text)) return mk('log', /Daily PR cap|Open-PR cap/.test(text) ? 'mailroom' : 'evidence');
  if (/^Gemini quota/.test(text)) return mk('log', 'server-closet');
  if (/^Open bot PRs:|^Pinged /.test(text)) return mk('log', 'case-board');
  return mk('log', 'front-desk');
}

function parseVettingCounts(line) {
  const m = line && line.match(/Rejected:\s*(.+)$/);
  if (!m) return null;
  const counts = {};
  for (const part of m[1].split(',')) {
    const kv = part.trim().match(/^(.+?)=(\d+)$/);
    if (kv) counts[kv[1].trim()] = +kv[2];
  }
  return Object.keys(counts).length ? counts : null;
}

function parseTriageTop(line) {
  const m = line && line.match(/Top:\s*(.+)$/);
  if (!m) return [];
  return [...m[1].matchAll(/([A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+)#(\d+)\[(\d+(?:\.\d+)?)\]/g)]
    .map(x => ({ repo: x[1], issue: +x[2], score: +x[3] }));
}

function parsePlannerFiles(line) {
  const m = line && line.match(/^Planner:\s*(.+?)(?:\s*\(~(\d*)\s*lines\))?\.?$/);
  if (!m || /not feasible/i.test(m[1])) return null;
  const files = m[1].split(',').map(s => s.trim()).filter(Boolean).slice(0, 6);
  return { files, estLines: m[2] ? +m[2] : null };
}

function parseDeclinedFixes(ledgerLines) {
  const declined = [];
  for (const l of ledgerLines) {
    try {
      const e = JSON.parse(l);
      if ((e.ev === 'review' && e.status && e.status !== 'ready') || e.ev === 'gate') {
        declined.push({
          at: e.at,
          repo: e.repo,
          issue: e.issue || 0,
          reason: e.reason || e.why || 'declined',
          kind: e.ev,
          model: e.model || null,
        });
      }
    } catch { }
  }
  return declined.slice(-8).reverse();
}

function ledgerToEvents(ledgerLines) {
  const out = [];
  for (const l of ledgerLines) {
    try {
      const e = JSON.parse(l);
      if (!e.at || e.source === 'replay') continue;
      const at = /[Z+]\d*:?\d*$/.test(e.at) ? e.at : e.at + '+05:30';
      const ref = e.repo ? { repo: e.repo, ...(e.issue ? { issue: +e.issue } : {}) } : {};
      if (e.ev === 'pr_merged') out.push({ at, type: 'pr_merged', station: 'case-board', text: `PR merged: ${e.repo || ''}`, url: e.url, ...ref, _src: 'ledger' });
      else if (e.ev === 'pr_closed') out.push({ at, type: 'pr_closed', station: 'case-board', text: `PR closed: ${e.repo || ''}`, url: e.url, ...ref, _src: 'ledger' });
      else if (e.ev === 'pr_applied') out.push({ at, type: 'pr_applied', station: 'case-board', text: `Maintainer applied fix: ${e.repo || ''}`, url: e.url, ...ref, _src: 'ledger' });
    } catch { }
  }
  return out;
}

const isRecent = (iso, ms = 15 * 60e3) => {
  const t = iso ? Date.parse(iso) : NaN;
  return Number.isFinite(t) && Date.now() - t < ms;
};
const safePool = name => {
  const v = json(path.join(BOT, name + '.json'), []);
  return (Array.isArray(v) ? v : [v]).filter(Boolean).map(x => ({
    repo: x.repo || '',
    issue: x.issue || 0,
    title: x.title || '',
    model: x.model || null,
    at: x.at || null,
    kind: x.kind || 'issue',
  }));
};

async function office() {
  const cfg = json(path.join(BOT, 'config.json'), {});
  const state = json(path.join(BOT, 'state.json'), {});
  const agy = json(path.join(BOT, 'logs', 'agy-usage.json'));
  const claudeLim = json(path.join(BOT, 'logs', 'claude-limit.json'));
  const pauseFile = json(path.join(BOT, 'logs', 'pause.json'));
  const pauseActive = pauseFile && Number.isFinite(Date.parse(pauseFile.until)) && Date.parse(pauseFile.until) > Date.now() ? pauseFile : null;
  const claudePausedUntil = claudeLim && Number.isFinite(Date.parse(claudeLim.until)) && Date.parse(claudeLim.until) > Date.now() ? claudeLim.until : null;

  const [t, g, o, lv] = await Promise.all([task(), gpu(), ollama(), live()]);
  const logLines = tail(path.join(BOT, 'logs', 'bot.log'), 400);
  const ledgerLines = tail(path.join(BOT, 'ledger.jsonl'), 150);

  // parse real (non-dry) log lines into events
  const parsedLog = [];
  let inDry = false;
  for (const l of logLines) {
    if (/=== Run /.test(l)) inDry = /\[dry run\]/.test(l);
    if (inDry) continue;
    const ev = parseBotEvent(l);
    if (ev) parsedLog.push(ev);
  }
  const events = parsedLog.slice(-80);
  const lastOf = (...types) => {
    const set = new Set(types);
    for (let i = parsedLog.length - 1; i >= 0; i--) if (set.has(parsedLog[i].type)) return parsedLog[i];
    return null;
  };
  const lastForStation = st => {
    for (let i = parsedLog.length - 1; i >= 0; i--) if (parsedLog[i].station === st) return parsedLog[i];
    return null;
  };

  // Run state
  const lastRunStart = lastOf('run_start');
  const lastRunEnd = lastOf('run_end');
  const chainLine = [...logLines].reverse().find(l => /Starting the next run now/.test(l));
  const running = t?.state === 'Running' || (lastRunStart && (!lastRunEnd || lastRunStart.at > lastRunEnd.at) && isRecent(lastRunStart.at, 45 * 60e3));

  // Gemini rate limit cooldown (10 min from log)
  const gemLimEv = lastOf('gemini_rate_limited');
  const geminiCoolMs = gemLimEv ? Date.parse(gemLimEv.at) + 10 * 60e3 : 0;
  const geminiCoolUntil = geminiCoolMs > Date.now() ? new Date(geminiCoolMs).toISOString() : null;

  // Queues & PRs
  const pending = safePool('pending');
  const ready = safePool('ready');
  const declinedFixes = parseDeclinedFixes(ledgerLines);
  const allPrs = (state.prs || []).map(p => ({
    url: p.url,
    repo: p.repo,
    issue: p.issue || 0,
    state: p.state || 'OPEN',
    at: p.at,
    ci: p.ci || null,
    fb: p.fb || null,
    pinged: p.pinged || null,
    selfClosed: !!p.selfClosed,
    closeNote: p.closeNote || null,
    lastFbBy: p.lastFbBy || null,
    lastFbAt: p.lastFbAt || null,
  }));
  const openPrs = allPrs.filter(p => p.state === 'OPEN').sort((a, b) => String(b.at).localeCompare(String(a.at)));
  const decidedPrs = allPrs.filter(p => p.state !== 'OPEN').sort((a, b) => String(b.at).localeCompare(String(a.at))).slice(0, 20);
  const prs = [...openPrs, ...decidedPrs];
  const needsYouPrs = openPrs.filter(p => p.fb === 'needs-you');
  const ciFailPrs = openPrs.filter(p => p.ci === 'failing');
  const todayIst = new Date(Date.now() + 5.5 * 3600e3).toISOString().slice(0, 10);
  const prsToday = allPrs.filter(p => {
    if (!p.at) return false;
    const ms = Date.parse(p.at);
    return Number.isFinite(ms) && new Date(ms + 5.5 * 3600e3).toISOString().slice(0, 10) === todayIst;
  }).length;

  // Reviews this hour
  let reviewsHour = 0;
  const hourAgo = new Date(Date.now() + 5.5 * 3600e3 - 3600e3).toISOString().slice(0, 19);
  for (const l of ledgerLines) {
    try { const e = JSON.parse(l); if (e.ev === 'review_session' && String(e.at) > hourAgo) reviewsHour++; } catch { }
  }

  // Live coding session
  const s = lv?.session || null;
  const rawSteps = lv?.steps || [];
  const liveFiles = (lv?.work?.files || []).map(f => ({ path: f.file, add: f.add, del: f.del, untracked: !!f.untracked }));
  const liveOut = {
    model: s?.model || null,
    role: s?.role || null,
    repo: s?.repo || null,
    active: !!s?.active,
    started: s?.started || null,
    updated: s?.updated || null,
    steps: rawSteps.slice(-40).map(st => ({
      at: st.at || null,
      kind: st.kind,
      name: st.name || null,
      text: st.text || st.detail || '',
      output: st.output ? clip(st.output, 600) : null,
      error: !!st.error,
    })),
    files: liveFiles,
    diff: lv?.work?.diff ? clip(lv.work.diff, 20000) : '',
  };

  // Meters
  const buckets = agy?.buckets || [];
  const weeklyB = buckets.find(b => b.window === 'weekly');
  const h5B = buckets.find(b => b.window === '5h');
  const agyPausedUntil = agy?.paused && agy?.until && Number.isFinite(Date.parse(agy.until)) && Date.parse(agy.until) > Date.now() ? agy.until : null;
  const meters = {
    heliumWeekly: Number.isFinite(weeklyB?.remaining) ? Math.round(weeklyB.remaining * 1000) / 10 : null,
    helium5h: Number.isFinite(h5B?.remaining) ? Math.round(h5B.remaining * 1000) / 10 : null,
    heliumPaused: !!agyPausedUntil,
    heliumWhy: agy?.why || '',
    heliumUntil: agyPausedUntil,
    claudePausedUntil,
    claudeReason: claudePausedUntil ? (claudeLim?.reason || 'plan limit') : '',
    geminiCoolUntil,
    gpu: g ? { name: g.name, util: g.util, temp: g.temp, usedMiB: g.usedMiB, totalMiB: g.totalMiB } : null,
    ollama: { up: !!o?.up, version: o?.version || null, loaded: o?.loaded || [] },
    prsToday,
    maxPrsPerDay: cfg.maxPrsPerDay ?? 4,
    openPrs: openPrs.length,
    maxOpenBotPRs: cfg.maxOpenBotPRs ?? 10,
    reviewsHour,
    maxReviewsPerHour: cfg.maxReviewsPerHour ?? 3,
    paused: pauseActive,
  };

  // Extract structured snippets for station cards
  const lastVetLine = [...logLines].reverse().find(l => /Vetted \d+ repos.*Rejected:/.test(l));
  const vetCounts = parseVettingCounts(lastVetLine);
  const lastTriageLine = [...logLines].reverse().find(l => /Local triage:.*Top:/.test(l));
  const triageTop = parseTriageTop(lastTriageLine);
  const lastPlanEv = lastOf('plan', 'plan_infeasible');
  const planInfo = lastPlanEv ? parsePlannerFiles(lastPlanEv.text) : null;
  const lastSetupEv = lastOf('setup_ok', 'setup_fail');
  const lastGateEv = lastOf('gate_reject');
  const lastTestEv = lastOf('test_pass', 'test_fail');
  const lastReviewEv = lastOf('review_start', 'approve', 'decline', 'claude_paused');
  const lastErrEv = lastOf('error');

  // Merge ledger PR decided events if missing from recent log tail
  const ledgerEvs = ledgerToEvents(ledgerLines).filter(le => !events.some(e => e.type === le.type && e.url && e.url === le.url));
  const mergedEvents = [...events, ...ledgerEvs.map(({ _src, ...rest }) => rest)]
    .sort((a, b) => String(a.at).localeCompare(String(b.at)))
    .slice(-80);

  // Format helper for IST HH:mm display
  const fmtIstHm = iso => {
    if (!iso) return '';
    const d = new Date(iso);
    if (!Number.isFinite(d.getTime())) return '';
    return d.toLocaleTimeString('en-GB', { timeZone: 'Asia/Kolkata', hour: '2-digit', minute: '2-digit' }) + ' IST';
  };
  if (meters.gpu) meters.gpu.temp = Math.round(meters.gpu.temp);

  // Coder active determination
  const liveIsHelium = /helium|hydrogen|agy/i.test(liveOut.model || '');
  const liveIsClaude = /claude/i.test(liveOut.model || '');
  const liveCoderActive = liveOut.active && liveOut.role !== 'reviewer' && !liveIsClaude;
  const mimoActive = liveCoderActive && !liveIsHelium;
  const heliumActive = liveCoderActive && liveIsHelium;
  const claudeActive = (liveOut.active && (liveOut.role === 'reviewer' || liveIsClaude)) || (running && lastReviewEv?.type === 'review_start' && isRecent(lastReviewEv.at, 10 * 60e3));

  const newestEv = parsedLog.at(-1);
  const activeStation = running && newestEv && isRecent(newestEv.at, 8 * 60e3) ? newestEv.station : null;
  const lastErrIdx = lastErrEv ? parsedLog.lastIndexOf(lastErrEv) : -1;
  const errorCleared = lastErrIdx >= 0 && parsedLog.slice(lastErrIdx + 1).some(e =>
    ['approve', 'pr_opened', 'pr_merged', 'setup_ok', 'test_pass', 'coder_done', 'queued'].includes(e.type) &&
    (e.type !== 'coder_done' || e.ok !== false)
  );
  const hasActiveError = !!(lastErrEv && isRecent(lastErrEv.at, 12 * 60e3) && !errorCleared);
  const recentErrors = parsedLog.filter(e => e.type === 'error' || e.type === 'setup_fail' || e.type === 'ci_fail').slice(-6).reverse();
  const lastCoderDoneEv = lastOf('coder_done');
  const lastQueuedEv = lastOf('queued');
  const lastPrOpenedEv = lastOf('pr_opened');
  const lastPrMergedEv = [...mergedEvents].reverse().find(e => e.type === 'pr_merged') || null;
  const lastDeclineEv = lastOf('decline', 'gate_reject');

  // Enrich coder/planner task info with repo#issue and title from recent preparing/coding events
  const lastPrepEv = [...parsedLog].reverse().find(e => e.type === 'coding' && e.station === 'supply' && e.repo);
  const lastMimoCodingEv = [...parsedLog].reverse().find(e => e.type === 'coding' && e.station === 'desk-mimo' && e.repo);
  const lastHeliumCodingEv = [...parsedLog].reverse().find(e => e.type === 'coding' && e.station === 'desk-helium' && e.repo);
  const fmtTask = (repo, issue, title) => {
    if (!repo) return null;
    const base = `${repo}${issue != null ? '#' + issue : ''}`;
    return title ? `${base} · ${title}` : base;
  };
  const coderTaskFor = (ev) => {
    if (liveOut.repo && ev?.repo === liveOut.repo) {
      const title = lastPrepEv?.repo === ev.repo && lastPrepEv?.issue === ev.issue ? lastPrepEv.title : null;
      return fmtTask(ev.repo, ev.issue, title);
    }
    return liveOut.repo || fmtTask(ev?.repo, ev?.issue, null);
  };
  const lastCoderDoneRepo = (() => {
    if (!lastCoderDoneEv) return null;
    if (lastCoderDoneEv.repo) return { repo: lastCoderDoneEv.repo, issue: lastCoderDoneEv.issue ?? null };
    const idx = parsedLog.lastIndexOf(lastCoderDoneEv);
    for (let i = idx - 1; i >= 0; i--) {
      const e = parsedLog[i];
      if (e.type === 'coding' && e.station === lastCoderDoneEv.station && e.repo) {
        return { repo: e.repo, issue: e.issue ?? null };
      }
    }
    return null;
  })();

  const stDetail = (ev, fb) => ev ? ev.text.slice(0, 180) : fb;
  const stations = [
    {
      id: 'front-desk', num: 1, name: 'Front Desk', room: 'office-day',
      state: pauseActive ? 'warn' : running ? 'active' : hasActiveError ? 'error' : 'idle',
      detail: pauseActive ? `Paused: ${pauseActive.why}` : running ? `Run active · ${stDetail(lastRunStart, 'running')}` : stDetail(lastRunEnd, 'Awaiting next shift'),
      since: (running ? lastRunStart?.at : lastRunEnd?.at) || null,
      counts: { runs: parsedLog.filter(e => e.type === 'run_start').length, chain: !!chainLine },
    },
    {
      id: 'dispatch', num: 2, name: 'Dispatch', room: 'office-day',
      state: activeStation === 'dispatch' ? 'active' : 'idle',
      detail: stDetail(lastForStation('dispatch'), 'Scanning repositories for open issues'),
      since: lastForStation('dispatch')?.at || null,
      counts: { events: parsedLog.filter(e => e.type === 'discovery').length },
    },
    {
      id: 'records', num: 3, name: 'Records', room: 'office-day',
      state: activeStation === 'records' ? 'active' : vetCounts ? 'waiting' : 'idle',
      detail: stDetail(lastForStation('records'), 'Policy, CLA & duplicate checks'),
      since: lastForStation('records')?.at || null,
      counts: vetCounts || {},
    },
    {
      id: 'triage', num: 4, name: 'Triage Desk', room: 'office-day',
      state: activeStation === 'triage' ? 'active' : triageTop.length ? 'waiting' : 'idle',
      detail: triageTop.length ? `Top: ${triageTop.slice(0, 2).map(x => `${x.repo}#${x.issue} [${x.score}]`).join(', ')}` : stDetail(lastForStation('triage'), 'Scoring candidate issues'),
      since: lastForStation('triage')?.at || null,
      counts: { ranked: triageTop.length },
      items: triageTop.slice(0, 5),
    },
    {
      id: 'briefing', num: 5, name: 'Briefing Board', room: 'office-day',
      state: geminiCoolUntil ? 'warn' : activeStation === 'briefing' ? 'active' : lastPlanEv?.type === 'plan_infeasible' ? 'warn' : 'idle',
      detail: geminiCoolUntil ? `Rate-limited · local fallback until ${fmtIstHm(geminiCoolUntil)}` : planInfo ? `Targets: ${planInfo.files.slice(0, 3).join(', ')}` : stDetail(lastPlanEv, 'Gemini planner ready'),
      since: (geminiCoolUntil ? gemLimEv?.at : lastPlanEv?.at) || null,
      counts: planInfo ? { files: planInfo.files.length, estLines: planInfo.estLines || 0 } : {},
      items: planInfo?.files || [],
    },
    {
      id: 'supply', num: 6, name: 'Supply Room', room: 'office-day',
      state: activeStation === 'supply' ? 'active' : lastSetupEv?.type === 'setup_fail' && isRecent(lastSetupEv.at) ? 'error' : 'idle',
      detail: stDetail(lastSetupEv || lastForStation('supply'), 'Dependency & toolchain bench'),
      since: (lastSetupEv || lastForStation('supply'))?.at || null,
    },
    {
      id: 'desk-mimo', num: 7, name: 'Det. Mimo', room: 'office-day',
      state: mimoActive ? 'active' : lastForStation('desk-mimo')?.type === 'coder_done' && lastForStation('desk-mimo')?.ok === false && isRecent(lastForStation('desk-mimo').at) ? 'warn' : 'idle',
      detail: mimoActive ? `Working on ${liveOut.repo || 'issue'} (${liveOut.files.length} file${liveOut.files.length === 1 ? '' : 's'})` : stDetail(lastForStation('desk-mimo'), 'Local Ollama coder standing by'),
      since: mimoActive ? liveOut.started : lastForStation('desk-mimo')?.at || null,
      counts: mimoActive ? { files: liveOut.files.length, steps: liveOut.steps.length } : {},
    },
    {
      id: 'desk-helium', num: 8, name: 'Det. Helium', room: 'office-day',
      state: agyPausedUntil ? 'warn' : heliumActive ? 'active' : lastForStation('desk-helium')?.type === 'coder_done' && lastForStation('desk-helium')?.ok === false && isRecent(lastForStation('desk-helium').at) ? 'warn' : 'idle',
      detail: agyPausedUntil ? `Quota paused: ${agy?.why || 'reserve reached'}` : heliumActive ? `Working on ${liveOut.repo || 'issue'} (${liveOut.files.length} file${liveOut.files.length === 1 ? '' : 's'})` : stDetail(lastForStation('desk-helium'), 'Cloud coder standing by'),
      since: heliumActive ? liveOut.started : lastForStation('desk-helium')?.at || null,
      counts: heliumActive ? { files: liveOut.files.length, steps: liveOut.steps.length } : {},
    },
    {
      id: 'forensics', num: 9, name: 'Forensics', room: 'office-day',
      state: activeStation === 'forensics' ? 'active' : lastTestEv?.type === 'test_fail' && isRecent(lastTestEv.at) ? 'warn' : 'idle',
      detail: stDetail(lastTestEv, 'Test verification lab'),
      since: lastTestEv?.at || null,
      counts: { pass: parsedLog.filter(e => e.type === 'test_pass').length, fail: parsedLog.filter(e => e.type === 'test_fail').length },
    },
    {
      id: 'sergeant', num: 10, name: "Sergeant's Desk", room: 'office-day',
      state: lastGateEv && isRecent(lastGateEv.at, 15 * 60e3) ? 'warn' : activeStation === 'sergeant' ? 'active' : 'idle',
      detail: stDetail(lastGateEv, 'Size & proof gate checks'),
      since: lastGateEv?.at || null,
      counts: { rejected: parsedLog.filter(e => e.type === 'gate_reject').length },
    },
    {
      id: 'review', num: 11, name: 'Review', room: 'meeting-room-day',
      state: claudePausedUntil ? 'warn' : claudeActive ? 'active' : pending.length ? 'waiting' : lastReviewEv?.type === 'decline' && isRecent(lastReviewEv.at) ? 'warn' : 'idle',
      detail: claudePausedUntil ? `Paused: ${meters.claudeReason}` : claudeActive ? `Interrogating ${liveOut.repo || 'fix'}` : pending.length ? `${pending.length} fix(es) awaiting review` : stDetail(lastReviewEv, 'Interrogation table clear'),
      since: (claudePausedUntil ? claudeLim?.at : lastReviewEv?.at) || null,
      counts: { hour: reviewsHour, cap: meters.maxReviewsPerHour, pending: pending.length },
    },
    {
      id: 'evidence', num: 12, name: 'Evidence Locker', room: 'corridor-day',
      state: pending.length + ready.length > 0 ? 'waiting' : 'idle',
      detail: `${pending.length} pending review · ${ready.length} ready · ${declinedFixes.length} held`,
      since: pending[0]?.at || ready[0]?.at || null,
      counts: { pending: pending.length, ready: ready.length, held: declinedFixes.length },
      items: declinedFixes,
    },
    {
      id: 'mailroom', num: 13, name: 'Mailroom', room: 'corridor-day',
      state: prsToday >= meters.maxPrsPerDay || openPrs.length >= meters.maxOpenBotPRs ? 'warn' : activeStation === 'mailroom' ? 'active' : ready.length ? 'waiting' : 'idle',
      detail: `Today ${prsToday}/${meters.maxPrsPerDay} · Open ${openPrs.length}/${meters.maxOpenBotPRs}`,
      since: lastForStation('mailroom')?.at || null,
      counts: { today: prsToday, dayCap: meters.maxPrsPerDay, open: openPrs.length, openCap: meters.maxOpenBotPRs },
    },
    {
      id: 'case-board', num: 14, name: 'Case Board', room: 'lunch-room-day',
      state: needsYouPrs.length ? 'error' : ciFailPrs.length ? 'warn' : openPrs.length ? 'active' : 'idle',
      detail: `${openPrs.length} open · ${needsYouPrs.length} need you · ${ciFailPrs.length} CI failing`,
      since: openPrs[0]?.at || null,
      counts: { open: openPrs.length, merged: allPrs.filter(p => p.state === 'MERGED').length, closed: allPrs.filter(p => p.state === 'CLOSED').length, needsYou: needsYouPrs.length, ciFail: ciFailPrs.length },
    },
    {
      id: 'server-closet', num: 15, name: 'Server Closet', room: 'server-room-day',
      state: !o?.up || agyPausedUntil ? 'warn' : (g?.util > 75 || g?.temp >= 80) ? 'active' : 'idle',
      detail: g ? `${g.util}% GPU · ${Math.round(g.temp)}°C · ${(g.usedMiB / 1024).toFixed(1)}/${(g.totalMiB / 1024).toFixed(0)} GB` : (o?.up ? `Ollama ${o.version}` : 'Telemetry unavailable'),
      since: agy?.at || null,
      counts: { gpuUtil: g?.util ?? null, gpuTemp: g ? Math.round(g.temp) : null, helium5h: meters.helium5h, heliumWeekly: meters.heliumWeekly },
    },
  ];

  // Cast actors
  const moodOf = (st, opts = {}) => {
    if (opts.sleeping) return 'sleeping';
    if (opts.alarm) return 'alarm';
    if (opts.celebrate) return 'celebrate';
    if (st?.state === 'active') return 'working';
    if (st?.state === 'error') return 'alarm';
    return 'idle';
  };
  const stById = Object.fromEntries(stations.map(x => [x.id, x]));
  const recentMerged = lastPrMergedEv && isRecent(lastPrMergedEv.at, 20 * 60e3);
  const actors = [
    {
      id: 'captain', name: 'Captain', role: 'Owner', sprite: 'Me-1', station: 'case-board',
      mood: moodOf(stById['case-board'], { alarm: needsYouPrs.length > 0, celebrate: recentMerged }),
      bubble: needsYouPrs.length ? `${needsYouPrs.length} PR${needsYouPrs.length === 1 ? '' : 's'} need you!` : recentMerged ? 'Case closed!' : null,
      task: needsYouPrs[0] ? `${needsYouPrs[0].repo}#${needsYouPrs[0].issue}` : null,
      since: needsYouPrs[0]?.lastFbAt || null,
    },
    {
      id: 'claude', name: 'Lt. Claude', role: 'Reviewer', sprite: 'Claude-1', station: 'review',
      mood: moodOf(stById.review, { sleeping: !!claudePausedUntil }),
      bubble: claudePausedUntil ? 'Zzz (plan limit)' : claudeActive ? 'Reviewing fix' : pending.length ? `${pending.length} queued` : null,
      task: claudeActive ? liveOut.repo : pending[0] ? fmtTask(pending[0].repo, pending[0].issue, pending[0].title) : null,
      since: claudePausedUntil ? (claudeLim?.at || lastReviewEv?.at || null) : (lastReviewEv?.at || null),
      pausedUntil: claudePausedUntil,
    },
    {
      id: 'mimo', name: 'Det. Mimo', role: 'Local coder', sprite: 'dev-1', station: 'desk-mimo',
      mood: moodOf(stById['desk-mimo']),
      bubble: mimoActive ? (liveOut.files.length > 0 ? `Editing ${liveOut.files.length} file${liveOut.files.length === 1 ? '' : 's'}` : 'Analyzing repo…') : null,
      task: mimoActive ? coderTaskFor(lastMimoCodingEv) : null,
      since: mimoActive ? liveOut.started : lastForStation('desk-mimo')?.at || null,
    },
    {
      id: 'helium', name: 'Det. Helium', role: 'Cloud coder', sprite: 'Frontend-dev-1', station: 'desk-helium',
      mood: moodOf(stById['desk-helium'], { sleeping: !!agyPausedUntil }),
      bubble: agyPausedUntil ? 'Zzz (quota)' : heliumActive ? (liveOut.files.length > 0 ? `Editing ${liveOut.files.length} file${liveOut.files.length === 1 ? '' : 's'}` : 'Analyzing repo…') : null,
      task: heliumActive ? coderTaskFor(lastHeliumCodingEv) : null,
      since: heliumActive ? liveOut.started : agyPausedUntil ? (agy?.at || lastForStation('desk-helium')?.at || null) : lastForStation('desk-helium')?.at || null,
      pausedUntil: agyPausedUntil,
    },
    {
      id: 'gemini', name: 'Analyst Gemini', role: 'Planner', sprite: 'employee-2', station: 'briefing',
      mood: moodOf(stById.briefing, { sleeping: !!geminiCoolUntil }),
      bubble: geminiCoolUntil ? 'Zzz (429)' : activeStation === 'briefing' ? 'Planning fix' : null,
      task: lastPrepEv ? fmtTask(lastPrepEv.repo, lastPrepEv.issue, lastPrepEv.title) : null,
      since: (geminiCoolUntil ? gemLimEv?.at : lastPlanEv?.at) || null,
      pausedUntil: geminiCoolUntil,
    },
    {
      id: 'dispatcher', name: 'Dispatcher', role: 'Discovery', sprite: 'explore-1', station: 'dispatch',
      mood: moodOf(stById.dispatch),
      bubble: activeStation === 'dispatch' ? 'Scanning repos' : null,
      task: activeStation === 'dispatch' ? lastForStation('dispatch')?.text?.slice(0, 60) : null,
      since: lastForStation('dispatch')?.at || null,
    },
    {
      id: 'records', name: 'Records Clerk', role: 'Vetting', sprite: 'security-audit-1', station: 'records',
      mood: moodOf(stById.records),
      bubble: activeStation === 'records' ? 'Checking policy' : null,
      task: lastForStation('records')?.repo || null,
      since: lastForStation('records')?.at || null,
    },
    {
      id: 'triage', name: 'Triage Officer', role: 'Scoring', sprite: 'employee-1', station: 'triage',
      mood: moodOf(stById.triage),
      bubble: activeStation === 'triage' ? 'Ranking issues' : null,
      task: triageTop[0] ? `${triageTop[0].repo}#${triageTop[0].issue}` : null,
      since: lastForStation('triage')?.at || null,
    },
    {
      id: 'sergeant', name: 'Sergeant', role: 'Gates', sprite: 'employee-3', station: 'sergeant',
      mood: moodOf(stById.sergeant),
      bubble: lastGateEv && isRecent(lastGateEv.at, 10 * 60e3) ? 'Gate rejected!' : null,
      task: lastGateEv?.repo ? `${lastGateEv.repo}${lastGateEv.issue ? '#' + lastGateEv.issue : ''}` : null,
      since: lastGateEv?.at || null,
    },
    {
      id: 'tech', name: 'Tech', role: 'Setup, Forensics & Servers', sprite: 'dev-2',
      station: activeStation === 'forensics'
        ? 'forensics'
        : activeStation === 'supply'
          ? 'supply'
          : (stById['server-closet']?.state === 'active' || stById['server-closet']?.state === 'warn')
            ? 'server-closet'
            : 'supply',
      mood: moodOf(activeStation === 'forensics'
        ? stById.forensics
        : activeStation === 'supply'
          ? stById.supply
          : (stById['server-closet']?.state === 'active' || stById['server-closet']?.state === 'warn')
            ? stById['server-closet']
            : stById.supply),
      bubble: activeStation === 'forensics'
        ? 'Running tests'
        : activeStation === 'supply'
          ? 'Setting up deps'
          : stById['server-closet']?.state === 'active'
            ? `GPU ${g?.util ?? 0}% · ${Math.round(g?.temp ?? 0)}°C`
            : stById['server-closet']?.state === 'warn'
              ? 'Checking servers'
              : null,
      task: activeStation === 'forensics'
        ? lastTestEv?.repo || null
        : activeStation === 'supply'
          ? lastSetupEv?.repo || null
          : stById['server-closet']?.state === 'active'
            ? (o?.loaded?.[0]?.name || (g ? `${g.util}% GPU` : null))
            : null,
      since: activeStation === 'forensics'
        ? lastTestEv?.at || null
        : activeStation === 'supply'
          ? lastSetupEv?.at || null
          : stById['server-closet']?.since || lastSetupEv?.at || null,
    },
    {
      id: 'mail', name: 'Mail Clerk', role: 'PR Publishing', sprite: 'Helper', station: 'mailroom',
      mood: moodOf(stById.mailroom, { celebrate: lastOf('pr_opened') && isRecent(lastOf('pr_opened').at, 10 * 60e3) }),
      bubble: ready.length ? `${ready.length} ready to send` : null,
      task: ready[0] ? `${ready[0].repo}#${ready[0].issue}` : null,
      since: lastForStation('mailroom')?.at || null,
    },
  ];

  return {
    now: new Date().toISOString(),
    precinctName: 'Precinct 7777',
    stations,
    actors,
    events: mergedEvents,
    live: liveOut,
    queues: { pending, ready, declined: declinedFixes },
    prs,
    meters,
    run: {
      running: !!running,
      startedAt: lastRunStart?.at || null,
      lastEnd: lastRunEnd ? lastRunEnd.text : null,
      next: t?.next || null,
      chain: !!chainLine,
      error: !!hasActiveError,
      errorText: hasActiveError ? lastErrEv.text : null,
      errorAt: hasActiveError ? lastErrEv.at : null,
      errorStation: hasActiveError ? lastErrEv.station : null,
      recentErrors: recentErrors.map(e => ({ at: e.at, type: e.type, station: e.station, text: e.text.slice(0, 140) })),
      lastCoderDone: lastCoderDoneEv ? { at: lastCoderDoneEv.at, station: lastCoderDoneEv.station, ok: !!lastCoderDoneEv.ok, repo: lastCoderDoneRepo?.repo || null, issue: lastCoderDoneRepo?.issue ?? null } : null,
      lastQueuedAt: lastQueuedEv?.at || null,
      lastPrOpenedAt: lastPrOpenedEv?.at || null,
      lastPrMergedAt: lastPrMergedEv?.at || null,
      lastDeclineAt: lastDeclineEv?.at || null,
    },
  };
}

const MIME = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.css': 'text/css; charset=utf-8', '.woff2': 'font/woff2', '.woff': 'font/woff', '.svg': 'image/svg+xml', '.json': 'application/json; charset=utf-8', '.webp': 'image/webp', '.png': 'image/png', '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.gif': 'image/gif', '.ico': 'image/x-icon' };
const handler = async (req, res) => {
  const url = new URL(req.url, 'http://x');
  try {
    if (url.pathname === '/api/office') {
      res.writeHead(200, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' });
      return res.end(JSON.stringify(await cached('office', 2000, office)));
    }
    if (url.pathname === '/api/status') {
      res.writeHead(200, { 'content-type': 'application/json', 'cache-control': 'no-store' });
      return res.end(JSON.stringify(await status()));
    }
    if (url.pathname === '/api/quota-history' && req.method === 'GET') {
      res.writeHead(200, { 'content-type': 'application/json', 'cache-control': 'no-store' });
      return res.end(JSON.stringify(quotaHistory()));
    }
    if (url.pathname === '/api/funnel' && req.method === 'GET') {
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
      return res.end(JSON.stringify({ coders: cfg.coders || [], primary: cfg.primaryCoder || null, publishMode: cfg.publishMode === 'hold' ? 'hold' : 'normal', bench: Array.isArray(bench) ? bench : [bench] }));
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
    if (url.pathname === '/api/publish-mode' && req.method === 'POST') {
      const origin = req.headers.origin;
      if ((origin && !/^http:\/\/(localhost|127\.0\.0\.1|\[::1\]):\d+$/.test(origin)) || !String(req.headers['content-type'] || '').startsWith('application/json')) { res.writeHead(403); return res.end(); }
      let body = ''; for await (const ch of req) { body += ch; if (body.length > 2000) break; }
      let mode; try { mode = JSON.parse(body).mode; } catch { }
      if (mode !== 'normal' && mode !== 'hold') { res.writeHead(400, { 'content-type': 'application/json' }); return res.end(JSON.stringify({ error: 'invalid mode' })); }
      const file = path.join(BOT, 'config.json');
      const cfg = JSON.parse(read(file, '{}'));
      cfg.publishMode = mode;
      fs.writeFileSync(file, '\uFEFF' + JSON.stringify(cfg, null, 4), 'utf8');
      res.writeHead(200, { 'content-type': 'application/json' });
      return res.end(JSON.stringify({ ok: true, mode }));
    }
    if (url.pathname === '/api/log') {
      const which = url.searchParams.get('f') === 'ollama' ? 'setup-ollama.log' : 'bot.log';
      res.writeHead(200, { 'content-type': 'application/json', 'cache-control': 'no-store' });
      return res.end(JSON.stringify(tail(path.join(BOT, 'logs', which), Math.min(500, +url.searchParams.get('n') || 200))));
    }
    if (url.pathname === '/api/digest' && req.method === 'GET') {
      res.writeHead(200, { 'content-type': 'application/json', 'cache-control': 'no-store' });
      return res.end(JSON.stringify(json(path.join(BOT, 'logs', 'digest.json'))));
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
const note = (kind, e) => { if (BOT_OVERRIDE) return; try { fs.appendFileSync(crashLog, `${new Date().toISOString()} ${kind}: ${e?.stack || e}\n`); } catch { } };
process.on('uncaughtException', e => note('uncaughtException', e));
process.on('unhandledRejection', e => note('unhandledRejection', e));
process.on('SIGINT', () => { note('exit', 'SIGINT (console closed or Ctrl+C)'); process.exit(0); });
process.on('SIGBREAK', () => { note('exit', 'SIGBREAK'); process.exit(0); });
note('start', `pid ${process.pid}`);

// listen on IPv4 and IPv6 loopback: browsers often resolve "localhost" to ::1
http.createServer(handler).listen(PORT, '127.0.0.1', () => console.log(`dashboard on http://localhost:${PORT}`));
http.createServer(handler).listen(PORT, '::1').on('error', () => {});
