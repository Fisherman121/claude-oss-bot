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

function runItems(dir, id, r, lc, cands) {
  let fl = []; try { fl = fs.readdirSync(dir); } catch { }
  const revs = fl.filter(f => /^review-\d+\.json$/.test(f)).sort().map(f => json(path.join(dir, f))).filter(Boolean);
  const issueUrl = (repo, issue) => repo && +issue > 0 ? `https://github.com/${repo}/issues/${issue}` : null;
  const toItem = (x, fallbackStatus) => {
    const sk = x.skipped?.[0] || {};
    const repo = x.repo || sk.repo || null;
    const issue = x.issue ?? sk.issue ?? null;
    const status = x.status === 'ready' ? 'approved' : (fallbackStatus || 'declined');
    return { repo, issue, status, reason: x.reason || sk.why || null, title: x.title || null, url: issueUrl(repo, issue), runId: id };
  };
  if (revs.length) return revs.map(x => toItem(x));
  if (r) return [toItem(r)];
  if (lc && !lc.ok && Array.isArray(cands)) {
    const ids = new Set(fl.map(f => (f.match(/^local-(?:result-)?(\d+)(?:\.json|-)/) || [])[1]).filter(Boolean));
    return cands.filter(c => ids.has(String(c.issue))).map(c => {
      const lr = json(path.join(dir, `local-result-${c.issue}.json`));
      return { repo: c.repo, issue: c.issue, status: 'failed', reason: lr?.summary || 'coder failed', title: c.title || null, url: c.url || issueUrl(c.repo, c.issue), runId: id };
    });
  }
  return [];
}

function runs() {
  const root = path.join(BOT, 'runs');
  let dirs = [];
  try { dirs = fs.readdirSync(root).sort(); } catch { }
  return dirs.slice(-60).map(d => {
    const dir = path.join(root, d);
    const c = json(path.join(dir, 'claude.json'));
    const r = json(path.join(dir, 'result.json'));
    const lc = json(path.join(dir, 'local-coder.json'));
    const cands = json(path.join(dir, 'candidates.json'), []);
    return {
      id: d,
      at: d.replace(/^(\d{4})(\d{2})(\d{2})-(\d{2})(\d{2})(\d{2})$/, '$1-$2-$3T$4:$5:$6+05:30'),
      candidates: Array.isArray(cands) ? cands.length : 0,
      claude: c ? { cost: c.total_cost_usd || 0, turns: c.num_turns, tokensIn: (c.usage?.input_tokens || 0) + (c.usage?.cache_read_input_tokens || 0) + (c.usage?.cache_creation_input_tokens || 0), tokensOut: c.usage?.output_tokens || 0 } : null,
      local: lc ? { model: lc.model, turns: lc.num_turns, seconds: lc.seconds, ok: lc.ok } : null,
      result: r ? { status: r.status, reason: r.reason, repo: r.repo, issue: r.issue, title: r.title } : null,
      items: runItems(dir, d, r, lc, cands),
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

// ---------- read-only run inspector ----------
const GH_URL = /^https:\/\/github\.com\/([\w.-]+\/[\w.-]+)\/(pull|issues)\/(\d+)\/?$/i;
const safeBotPath = (p, sub) => {
  if (!p || typeof p !== 'string') return null;
  const full = path.resolve(p), root = path.resolve(sub ? path.join(BOT, sub) : BOT) + path.sep;
  return full.toLowerCase().startsWith(root.toLowerCase()) && !SECRET.test(full) ? full : null;
};
const safeRead = (p, fb = null) => { const f = safeBotPath(p); return f ? read(f, fb) : fb; };
const safeJson = (p, fb = null) => { try { const t = safeRead(p); return t ? JSON.parse(t) : fb; } catch { return fb; } };
const safeRunId = id => (typeof id === 'string' && /^[A-Za-z0-9._-]+$/.test(id)) ? id : null;
const readLedger = () => read(path.join(BOT, 'ledger.jsonl'), '').split(/\r?\n/).map(l => { try { return JSON.parse(l); } catch { return null; } }).filter(Boolean);

async function cachedPrDiff(url) {
  const key = 'prdiff:' + url, c = cache[key];
  if (c && Date.now() - c.t < (c.v ? 1800e3 : 60e3)) return c.v;
  const v = await run('gh', ['pr', 'diff', url], 20000);
  const res = v && v.trim() ? clip(v, 120000) : null;
  cache[key] = { t: Date.now(), v: res };
  return res;
}
async function workPathDiff(localPath, base) {
  const full = safeBotPath(localPath, 'work');
  if (!full || !fs.existsSync(path.join(full, '.git'))) return null;
  const br = base && /^[\w./-]+$/.test(base) ? base : 'main';
  const d = await git(full, ['diff', '--no-color', '-U3', `origin/${br}...HEAD`]);
  return d && d.trim() ? clip(d, 120000) : null;
}
function extractStreamDiff(streamFile, repo, issue) {
  const txt = safeRead(streamFile, ''); if (!txt) return null;
  const slug = `${String(repo).split('/').pop()}-${issue}`.toLowerCase();
  const cmds = {};
  for (const line of txt.split(/\r?\n/)) {
    if (!line) continue;
    let e; try { e = JSON.parse(line); } catch { continue; }
    if (e.type === 'assistant') for (const c of e.message?.content || []) if (c.type === 'tool_use' && c.input?.command) cmds[c.id] = c.input.command;
    if (e.type === 'user') for (const c of e.message?.content || []) if (c.type === 'tool_result') {
      const cmd = String(cmds[c.tool_use_id] || '');
      if (!/diff/i.test(cmd) || !cmd.toLowerCase().includes(slug)) continue;
      const body = Array.isArray(c.content) ? c.content.map(x => x.text || '').join('\n') : String(c.content || '');
      if (!body.includes('diff --git ')) continue;
      const parts = body.split(/\n={4,}\n/);
      const targets = cmd.toLowerCase().split(/\bgit\s+-C\s+/).slice(1).map(s => s.split(/\s/)[0]);
      const ti = targets.findIndex(t => t.includes(slug));
      const pick = parts.length > 1 && ti >= 0 && parts[ti]?.includes('diff --git ') ? parts[ti] : parts.find(p => p.includes('diff --git ')) || body;
      return clip(pick.slice(pick.indexOf('diff --git ')), 120000);
    }
  }
  return null;
}
function reviewEntries(dir) {
  let fl = []; try { fl = fs.readdirSync(dir); } catch { return []; }
  return fl.filter(f => f === 'result.json' || /^review-\d+\.json$/.test(f)).sort().map(f => safeJson(path.join(dir, f))).filter(Boolean);
}
function matchReview(entries, repo, issue) {
  for (const e of entries) {
    if (e.repo === repo && (issue == null || +e.issue === +issue)) return { entry: e, skip: null };
    const sk = (e.skipped || []).find(s => s.repo === repo && (issue == null || +s.issue === +issue));
    if (sk) return { entry: e, skip: sk };
  }
  return null;
}
function promptMeta(dir, repo, issue) {
  const txt = safeRead(path.join(dir, 'review-prompt.md'), '');
  const m = txt.match(new RegExp(`### Fix \\d+ of \\d+: ${repo.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}#${issue}[\\s\\S]*?- PATH: \`([^\`]+)\`[\\s\\S]*?BASE: \`([^\`]+)\``));
  return m ? { localPath: m[1], base: m[2] } : {};
}
async function inspect(rawUrl, runHint) {
  const m = String(rawUrl || '').trim().match(GH_URL);
  if (!m) return { error: 'invalid GitHub PR or issue URL', code: 400 };
  const repo = m[1], kind = m[2].toLowerCase(), num = +m[3];
  const ledger = readLedger(), prs = json(path.join(BOT, 'state.json'), {}).prs || [];
  let prUrl = kind === 'pull' ? `https://github.com/${repo}/pull/${num}` : null;
  let prState = prUrl ? prs.find(p => p.url?.toLowerCase() === prUrl.toLowerCase()) : prs.find(p => p.repo === repo && +p.issue === num);
  let issue = kind === 'issues' ? num : (prState?.issue != null ? +prState.issue : null);
  if (!prUrl && prState?.url) prUrl = prState.url;
  const prEv = prUrl ? ledger.find(e => e.ev === 'pr' && e.url?.toLowerCase() === prUrl.toLowerCase()) : null;
  const runsRoot = path.join(BOT, 'runs');
  let dirs = []; try { dirs = fs.readdirSync(runsRoot).sort().reverse(); } catch { }
  const hint = safeRunId(runHint);
  const order = hint ? [hint, ...dirs.filter(d => d !== hint)] : dirs;
  let runId = null, rev = null, skip = null, localRes = null, cand = null;
  for (const d of order) {
    if (!safeRunId(d)) continue;
    const dir = path.join(runsRoot, d);
    const hit = matchReview(reviewEntries(dir), repo, issue);
    if (hit) { runId = d; rev = hit.entry; skip = hit.skip; if (issue == null && hit.entry.issue != null) issue = +hit.entry.issue; break; }
  }
  if (!runId && prEv?.run && safeRunId(prEv.run)) runId = prEv.run;
  if (!runId && issue != null) {
    for (const d of order) {
      if (!safeRunId(d)) continue;
      const dir = path.join(runsRoot, d), cs = safeJson(path.join(dir, 'candidates.json'), []);
      const c = Array.isArray(cs) ? cs.find(x => x.repo === repo && +x.issue === issue) : null;
      if (c && (safeBotPath(path.join(dir, `local-result-${issue}.json`)) && fs.existsSync(path.join(dir, `local-result-${issue}.json`)) || ledger.some(e => e.ev === 'coder' && e.run === d && e.repo === repo && String(e.tag) === String(issue)))) {
        runId = d; cand = c; break;
      }
    }
  }
  const runDir = runId ? path.join(runsRoot, runId) : null;
  if (runDir) {
    if (issue != null) {
      localRes = safeJson(path.join(runDir, `local-result-${issue}.json`));
      const cs = safeJson(path.join(runDir, 'candidates.json'), []);
      cand ||= Array.isArray(cs) ? cs.find(x => x.repo === repo && +x.issue === issue) : null;
    }
    rev ||= (prEv && issue === 0 ? matchReview(reviewEntries(runDir), repo, 0)?.entry : null);
  }
  const lRev = [...ledger].reverse().find(e => e.ev === 'review' && e.repo === repo && (issue == null || +e.issue === issue) && (!runId || e.run === runId))
    || [...ledger].reverse().find(e => e.ev === 'review' && e.repo === repo && (issue == null || +e.issue === issue));
  const lCoder = [...ledger].reverse().find(e => e.ev === 'coder' && e.repo === repo && (issue == null || String(e.tag) === String(issue)) && (!runId || e.run === runId));
  const claude = runDir ? safeJson(path.join(runDir, 'claude.json')) : null;
  const pm = runDir && issue != null ? promptMeta(runDir, repo, issue) : {};
  let diff = null, diffSource = null;
  if (prUrl) { diff = await cachedPrDiff(prUrl); if (diff) diffSource = 'gh pr diff'; }
  const fallbackWork = issue > 0 ? path.join(BOT, 'work', `${repo.split('/').pop()}-${issue}`) : null;
  if (!diff && (rev?.localPath || pm.localPath || fallbackWork)) { diff = await workPathDiff(rev?.localPath || pm.localPath || fallbackWork, rev?.baseBranch || pm.base || cand?.defaultBranch); if (diff) diffSource = 'local worktree'; }
  if (!diff && runDir && issue != null) { diff = extractStreamDiff(path.join(runDir, 'claude.stream.jsonl'), repo, issue); if (diff) diffSource = `runs/${runId}/claude.stream.jsonl`; }
  return {
    repo, issue, title: rev?.title || cand?.title || null,
    status: prUrl ? (prState?.state?.toLowerCase() || 'opened') : rev ? (rev.status === 'ready' ? 'approved' : 'declined') : lCoder ? (lCoder.ok ? 'coded' : 'failed') : 'unknown',
    runId, prUrl, issueUrl: issue > 0 ? `https://github.com/${repo}/issues/${issue}` : null,
    model: prState?.model || lCoder?.model || null,
    diff, diffSource,
    testsRun: rev?.testsRun || localRes?.testsRun || null,
    testsPassed: rev?.testsPassed ?? localRes?.testsPassed ?? localRes?.ok ?? lCoder?.ok ?? null,
    reviewReason: rev?.reason || skip?.why || lRev?.reason || null,
    reviewSummary: claude?.result ? clip(claude.result, 6000) : null,
    summary: localRes?.summary || null,
    at: prState?.at || lRev?.at || lCoder?.at || null,
  };
}

const MIME = { '.html': 'text/html', '.js': 'text/javascript', '.css': 'text/css', '.woff2': 'font/woff2', '.woff': 'font/woff', '.svg': 'image/svg+xml', '.json': 'application/json' };
const handler = async (req, res) => {
  const url = new URL(req.url, 'http://x');
  try {
    if (url.pathname === '/api/inspect' && req.method === 'GET') {
      const out = await inspect(url.searchParams.get('url'), url.searchParams.get('run'));
      res.writeHead(out.code || 200, { 'content-type': 'application/json', 'cache-control': 'no-store' });
      return res.end(JSON.stringify(out));
    }
    if (url.pathname === '/api/status') {
      res.writeHead(200, { 'content-type': 'application/json', 'cache-control': 'no-store' });
      return res.end(JSON.stringify(await status()));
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
