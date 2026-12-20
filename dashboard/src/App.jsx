import { useEffect, useMemo, useRef, useState } from 'react';
import {
  GitPullRequest, GitMerge, MessageSquare, Minus, CirclePause, CircleX, Check, CircleDot, Circle, Clock, Cpu,
  CalendarClock, ChevronRight, TriangleAlert, CircleCheck,
  Eye, Activity as ActivityIcon, Code2, Shield,
} from 'lucide-react';
import { FloatWin, LiveCoder, Activity, Ide } from './Live.jsx';
import { SelfWork } from './SelfWork.jsx';
import { Precinct } from './precinct/Precinct.jsx';

/* ---------- data hooks & formatting ---------- */
function usePoll(url, ms) {
  const [data, setData] = useState(null);
  const [err, setErr] = useState(false);
  useEffect(() => {
    let alive = true;
    const tick = () => fetch(url).then(r => r.json()).then(d => { if (alive) { setData(d); setErr(false); } }).catch(() => alive && setErr(true));
    tick(); const id = setInterval(tick, ms);
    return () => { alive = false; clearInterval(id); };
  }, [url, ms]);
  return [data, err];
}
function useNow(ms = 1000) { const [n, setN] = useState(Date.now()); useEffect(() => { const i = setInterval(() => setN(Date.now()), ms); return () => clearInterval(i); }, [ms]); return n; }

const IST = 5.5 * 3600e3;
const ist = (d, o) => new Date(d).toLocaleString('en-GB', { timeZone: 'Asia/Kolkata', ...o });
const hm = d => ist(d, { hour: '2-digit', minute: '2-digit' });
const dayHm = d => ist(d, { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' });
const money = v => '$' + (v || 0).toFixed(2);
const pad = n => String(n).padStart(2, '0');
const istDate = ms => new Date(ms + IST).toISOString().slice(0, 10);
const ago = (t, now) => { const m = Math.round((now - new Date(t).getTime()) / 60e3); return m < 1 ? 'just now' : m < 60 ? `${m} min ago` : `${Math.floor(m / 60)} h ${m % 60} min ago`; };

const OUTCOME = {
  pr: { label: 'PR opened', Icon: GitPullRequest },
  followup: { label: 'Answered review', Icon: MessageSquare },
  none: { label: 'No PR', Icon: Minus },
  capped: { label: 'Capped', Icon: CirclePause },
  error: { label: 'Error', Icon: CircleX },
};
const KIND = { issue: 'Issue fix', typo: 'Typo fix', proactive: 'Lint fix', fallback: 'Claude fix' };

/* plain-language description of the newest log line */
function describe(text = '') {
  let m;
  if ((m = text.match(/(\S+(?: \S+)*?) working on (\S+\/\S+?)#(\d+)/))) return <>{m[1].replace(/^agy:/, '')} is writing a fix for <mark>{m[2]} #{m[3]}</mark></>;
  if ((m = text.match(/preparing (\S+\/\S+?)#(\d+)/))) return <>Preparing <mark>{m[1]} #{m[2]}</mark></>;
  if ((m = text.match(/Reviewer: Claude reviewing (.+)/))) return <>Claude is reviewing the fix for <mark>{m[1].replace(/#/, ' #')}</mark></>;
  if (/Claude fallback/.test(text)) return <>Claude is attempting a fix itself</>;
  if ((m = text.match(/^Planner: (.+)/))) return <>Planning the fix: {m[1]}</>;
  if (/Setup \(/.test(text)) return <>Installing the project’s dependencies</>;
  if (/Global issue search|Repo pool|Skip .*restrict AI|Vetted/.test(text)) return <>Searching GitHub for fixable issues</>;
  if (/Local triage/.test(text)) return <>Ranking candidate issues</>;
  if (/^Typo/.test(text)) return <>Checking documentation for typos</>;
  if (/^Proactive/.test(text)) return <>Running static analysis on vetted repos</>;
  if ((m = text.match(/^PR opened: (\S+)/))) return <>Opened a pull request: <a href={m[1]} target="_blank" rel="noreferrer">{m[1].replace('https://github.com/', '')}</a></>;
  return text;
}

/* ---------- window tracks (24 h per row, 2 h windows) ---------- */
function windowSegments(dayMs, starts) {
  const s = [...starts].sort((a, b) => a - b);
  const len = h => { const i = s.indexOf(h); const nx = s[(i + 1) % s.length]; return nx > h ? nx - h : nx + 24 - h; };
  const segs = [];
  const prevDay = istDate(dayMs - 864e5), day = istDate(dayMs);
  for (const h of s) {
    const L = len(h);
    if (h + L > 24) segs.push({ id: `${prevDay}@${pad(h)}`, from: 0, to: h + L - 24, startMs: dayMs - 864e5 + h * 3600e3, L });
    segs.push({ id: `${day}@${pad(h)}`, from: h, to: Math.min(24, h + L), startMs: dayMs + h * 3600e3, L });
  }
  return segs.sort((a, b) => a.from - b.from);
}

function Tracks({ st, now, setTip }) {
  const wmap = Object.fromEntries(st.state.windows.map(w => [w.id, w]));
  const todayStart = Date.parse(istDate(now) + 'T00:00:00+05:30');
  const rows = [{ label: 'Today', ms: todayStart }, { label: 'Yesterday', ms: todayStart - 864e5 }];
  const nowH = (now - todayStart) / 3600e3;
  return (
    <section className="panel span-12" aria-labelledby="tracks-h">
      <h2 id="tracks-h">Windows <span className="meta">one PR at most per two-hour window · times in IST</span></h2>
      <div className="tracks">
        <span />
        <div className="hours" aria-hidden="true">{[...Array(24)].map((_, h) => <span key={h}>{h % 3 === 0 ? pad(h) : ''}</span>)}</div>
        {rows.map(r => (
          <Row key={r.label} r={r} st={st} wmap={wmap} now={now} nowH={nowH} setTip={setTip} />
        ))}
      </div>
      <div className="legend">
        {Object.entries(OUTCOME).map(([k, o]) => <span key={k}><i className={'seg ' + k} style={{ display: 'inline-block', padding: 0 }} />{o.label}</span>)}
        <span><i style={{ background: 'transparent', borderStyle: 'dashed' }} />Upcoming</span>
        <span><i style={{ background: 'var(--marker)', borderColor: '#e0c443' }} />Current window</span>
      </div>
    </section>
  );
}
function Row({ r, st, wmap, now, nowH, setTip }) {
  const segs = windowSegments(r.ms, st.window.starts);
  return (
    <>
      <div className="day">{r.label}<br /><span style={{ color: 'var(--ink-3)', fontSize: 12 }}>{ist(r.ms, { day: 'numeric', month: 'short' })}</span></div>
      <div className="track">
        {segs.map(sg => {
          const o = wmap[sg.id]; const meta = o && OUTCOME[o.outcome];
          const isCur = sg.id === st.window.id, future = sg.startMs > now;
          const cls = ['seg', o?.outcome || (future ? 'future' : ''), isCur ? 'current' : ''].join(' ');
          const span = sg.to - sg.from;
          return (
            <div key={sg.id + sg.from} className={cls} style={{ gridColumn: `${sg.from + 1} / span ${span}` }} tabIndex={0}
              aria-label={`${hm(sg.startMs)} window: ${meta?.label || (future ? 'upcoming' : 'not run')}`}
              onMouseMove={e => setTip({ x: e.clientX, y: e.clientY, body: <><b>{dayHm(sg.startMs)}–{hm(sg.startMs + sg.L * 3600e3)}</b><br />{meta?.label || (future ? 'Upcoming' : isCur ? 'In progress' : 'Not run (PC off or asleep)')}{o?.attempts ? <span className="dim"> · {o.attempts} attempt{o.attempts > 1 ? 's' : ''}</span> : null}{o?.detail ? <><br /><span className="dim">{String(o.detail).slice(0, 260)}</span></> : null}</> })}
              onMouseLeave={() => setTip(null)}>
              {span >= 2 && meta && <meta.Icon size={14} aria-hidden="true" />}
              {span >= 2 && <span>{meta ? meta.label : isCur ? 'Now' : ''}</span>}
            </div>
          );
        })}
        {r.label === 'Today' && <div className="needle" style={{ left: `calc(${(nowH / 24) * 100}% - 1px)` }} aria-hidden="true" />}
      </div>
    </>
  );
}

/* ---------- now + funnel ---------- */
function Now({ st, now }) {
  const p = st.pipeline || {};
  const running = st.task?.state === 'Running';
  const cur = p.current;
  const next = st.task?.next;
  const left = next ? Math.max(0, Date.parse(next) - now) : 0;
  const cd = `${pad(Math.floor(left / 3600e3))}:${pad(Math.floor(left / 60e3) % 60)}:${pad(Math.floor(left / 1e3) % 60)}`;
  const cap = st.config.maxPrsPerDay;
  const steps = [
    { n: p.runs ?? 0, l: 'runs' },
    { n: p.reposVetted ?? 0, l: 'repos vetted' },
    { n: p.candidates ?? 0, l: 'candidate issues' },
    { n: p.coderTries ?? 0, sub: `${p.coderOk ?? 0} ok`, l: 'fix attempts' },
    { n: p.reviews ?? 0, sub: `${p.reviewsHour ?? 0}/${st.config.maxReviewsPerHour ?? 3} this hour`, l: 'Claude reviews' },
    { n: p.pending?.length ?? 0, l: 'waiting for review', title: (p.pending || []).map(x => `${x.repo}#${x.issue}`).join('\n') },
    { n: p.ready?.length ?? 0, l: 'approved, queued', title: (p.ready || []).map(x => `${x.repo}#${x.issue}`).join('\n') },
    { n: p.prs ?? 0, sub: cap ? `of ${cap}` : '', l: 'PRs opened', goal: true },
  ];
  return (
    <section className="panel span-12" aria-live="polite">
      <div className="now">
        <div>
          <div className="state-line">
            <span className={'dot ' + (running ? 'good live' : 'good')} />
            {running ? <>Run in progress{cur?.runStarted && <> · started {hm(cur.runStarted)}</>}</> : <>Idle · window {hm(st.window.start)}–{hm(st.window.end)}</>}
          </div>
          <h2 className="headline">
            {running && cur ? describe(cur.text) : <>Next run in <span className="countdown">{cd}</span></>}
          </h2>
          <div className="subline">
            {running && cur ? <>Last activity {ago(cur.at, now)}<span className="sep">/</span>window {hm(st.window.start)}–{hm(st.window.end)}</>
              : p.lastEnd ? <>Last run: <span className="reason">{p.lastEnd.replace(/^\S+ \S+ IST\s+/, '').slice(0, 220)}</span></> : 'No runs yet today.'}
          </div>
        </div>
        <div>
          <div className="funnel" role="list" aria-label="Pipeline today">
            {steps.map(s => <div key={s.l} role="listitem" className={'step' + (s.goal ? ' goal' : '')} title={s.title || undefined}>
              <div className="n">{s.n}{s.sub && <small>{s.sub}</small>}</div><div className="l">{s.l}</div></div>)}
          </div>
          <div className="funnel-cap">Today, {ist(now, { day: 'numeric', month: 'short' })} · runs back to back while there is work · one PR per window, {cap ?? '—'} a day, at most {st.config.maxTypoPrsPerDay ?? 2} typo fixes</div>
        </div>
      </div>
    </section>
  );
}

/* ---------- pipeline funnel ---------- */
function PipelineFunnel() {
  const [days, setDays] = useState(7);
  const [lang, setLang] = useState('');
  const [cat, setCat] = useState('');
  const qs = useMemo(() => {
    const p = new URLSearchParams({ days: String(days) });
    if (lang) p.set('lang', lang);
    if (cat) p.set('cat', cat);
    return p.toString();
  }, [days, lang, cat]);
  const [state, setState] = useState({ qs: null, data: null, err: false });
  const [opts, setOpts] = useState({ languages: [], categories: [] });
  useEffect(() => {
    let alive = true;
    setState(prev => (prev.qs === qs ? prev : { qs, data: null, err: false }));
    const tick = () => fetch(`/api/funnel?${qs}`)
      .then(r => { if (!r.ok) throw new Error(`HTTP ${r.status}`); return r.json(); })
      .then(d => {
        if (!alive) return;
        setState({ qs, data: d, err: false });
        setOpts({ languages: d.languages || [], categories: d.categories || [] });
      })
      .catch(() => { if (alive) setState(prev => ({ qs, data: prev.qs === qs ? prev.data : null, err: true })); });
    tick();
    const id = setInterval(tick, 30000);
    return () => { alive = false; clearInterval(id); };
  }, [qs]);
  const data = state.qs === qs ? state.data : null;
  const err = state.qs === qs ? state.err : false;
  const stages = data?.stages || [];
  const max = Math.max(1, ...stages.map(s => s.count));
  const total = stages[0]?.count || 0;
  const biggest = data?.biggestDrop;
  const langs = data?.languages || opts.languages;
  const cats = data?.categories || opts.categories;
  const otherKinds = Object.entries(data?.other?.byKind || {}).filter(([, v]) => v.approved || v.pr || v.merged);
  return (
    <section className="panel span-12" aria-labelledby="pf-h">
      <div className="pf-head">
        <h2 id="pf-h">Pipeline funnel <span className="meta">issue pipeline · last {days} day{days === 1 ? '' : 's'}{total ? ` · ${total} planned` : ''}</span></h2>
        <div className="pf-filters">
          <span className="tabs" role="group" aria-label="Time window">
            {[1, 7, 30].map(d => <button key={d} type="button" aria-pressed={days === d} onClick={() => setDays(d)}>{d}d</button>)}
          </span>
          <select aria-label="Filter by language" value={lang} onChange={e => setLang(e.target.value)}>
            <option value="">All languages</option>
            {langs.map(o => <option key={o.value} value={o.value}>{o.label}</option>)}
          </select>
          <select aria-label="Filter by category" value={cat} onChange={e => setCat(e.target.value)}>
            <option value="">All categories</option>
            {cats.map(o => <option key={o.value} value={o.value}>{o.label}</option>)}
          </select>
        </div>
      </div>
      {!data ? (err ? <div className="empty" role="alert">Could not load pipeline funnel for this filter.</div> : <div className="skeleton" style={{ height: 180 }} />)
        : stages.every(s => s.count === 0) ? <div className="empty">No pipeline events recorded for this filter.</div>
          : (
            <div className="pf-rows" role="list" aria-label="Pipeline funnel stages">
              {stages.map(s => {
                const isDrop = biggest === s.key;
                const w = Math.min(100, Math.round((s.count / max) * 100));
                return (
                  <div key={s.key} role="listitem" className={'pf-row' + (isDrop ? ' drop' : '')}>
                    <div className="pf-label">
                      <span>{s.label}</span>
                      {isDrop && <span className="badge bad" title="Largest drop by raw count between consecutive stages">largest count drop −{s.drop} ({s.dropPct}%)</span>}
                    </div>
                    <div className="pf-bar-wrap" aria-hidden="true">
                      <div className="pf-bar" style={{ width: `${w}%` }} />
                    </div>
                    <div className="pf-num">{s.count}</div>
                    <div className="pf-conv">{s.convPct === null ? '—' : `${s.convPct}%`}</div>
                  </div>
                );
              })}
            </div>
          )}
      {data && err && (
        <div className="funnel-cap" role="alert">Could not refresh pipeline funnel; showing the last loaded data for this filter.</div>
      )}
      {data && otherKinds.length > 0 && (
        <div className="funnel-cap">
          Excluded from issue funnel:{' '}
          {otherKinds.map(([k, v], i) => (
            <span key={k}>
              {i > 0 ? ' · ' : ''}
              {k} ({[v.approved && `${v.approved} approved`, v.pr && `${v.pr} PR${v.pr === 1 ? '' : 's'}`, v.merged && `${v.merged} merged`].filter(Boolean).join(', ')})
            </span>
          ))}
        </div>
      )}
      {data && (lang || cat) && (
        <div className="funnel-cap">Events missing language or category inherit from matching issue entries for the same repo; explicit empty values and unmatched events are excluded.</div>
      )}
    </section>
  );
}

/* ---------- live log ---------- */
function Log() {
  const [f, setF] = useState('bot');
  const [key, setKey] = useState(false);
  const [lines] = usePoll(`/api/log?f=${f}&n=400`, 2000);
  const ref = useRef(null); const stick = useRef(true);
  useEffect(() => { const el = ref.current; if (el && stick.current) el.scrollTop = el.scrollHeight; }, [lines, key]);
  const cls = l => /=== Run/.test(l) ? 'run' : /ERROR|failed|timed out|rate-limited/i.test(l) ? 'err' : /PR opened|Replied|ok=True|tests actually pass/i.test(l) ? 'ok'
    : /^.{25}(Skip|No PR|Daily PR cap|Open-PR cap|not feasible|stopped early)/.test(l) || /No PR this window|stopped early|not feasible/.test(l) ? 'warn'
      : /Local coder:|Reviewer|Planner|Claude fallback|Typo:|Proactive:|Vetted|Global issue search|Using prefetched/.test(l) ? 'hl' : '';
  const shown = (lines || []).map(l => ({ l, c: cls(l) })).filter(x => !key || x.c);
  return (
    <section className="panel span-7 log-panel" aria-labelledby="log-h">
      <h2 id="log-h">Live log
        <span className="right">
          <span className="tabs" role="group" aria-label="Filter">
            <button aria-pressed={!key} onClick={() => setKey(false)}>All lines</button>
            <button aria-pressed={key} onClick={() => setKey(true)}>Key events</button>
          </span>
          <span className="tabs" role="group" aria-label="Log file">
            {['bot', 'ollama'].map(k => <button key={k} aria-pressed={f === k} onClick={() => setF(k)}>{k === 'bot' ? 'Bot' : 'Ollama setup'}</button>)}
          </span>
        </span>
      </h2>
      <div className="log" ref={ref} tabIndex={0} aria-label="Log output"
        onScroll={e => { const el = e.currentTarget; stick.current = el.scrollHeight - el.scrollTop - el.clientHeight < 40; }}>
        {shown.map(({ l, c }, i) => {
          const m = l.match(/^\S+ (\d\d:\d\d:\d\d)(?: IST)?\s+(.*)$/);
          const Ic = c === 'err' ? TriangleAlert : c === 'ok' ? Check : c === 'run' ? CircleDot : null;
          return <div key={i} className={'ln ' + c}><span className="ts">{m ? m[1] : ''}</span><span className="ic">{Ic && <Ic size={13} aria-hidden="true" />}</span><span className="tx">{m ? m[2] : l}</span></div>;
        })}
        {!lines && <div style={{ padding: '4px 12px' }}><div className="skeleton" style={{ height: 14, width: '60%' }} /></div>}
      </div>
    </section>
  );
}

/* ---------- PRs, coders ---------- */
function Prs({ st }) {
  const prs = [...st.state.prs].reverse();
  const state = p => p.state === 'MERGED' ? <span className="badge good"><GitMerge size={12} aria-hidden="true" />merged</span>
    : p.state === 'CLOSED' ? <span className="badge bad"><CircleX size={12} aria-hidden="true" />closed</span>
      : <span className="badge info"><GitPullRequest size={12} aria-hidden="true" />open</span>;
  const merged = prs.filter(p => p.state === 'MERGED').length, decided = prs.filter(p => p.state !== 'OPEN').length;
  const needYou = prs.filter(p => p.state === 'OPEN' && p.fb === 'needs-you').length;
  const FB = { waiting: ['', 'no reply yet'], 'needs-reply': ['warn', 'maintainer replied, bot answering'], replied: ['', 'bot replied'], approved: ['good', 'approved'], 'needs-you': ['bad', 'needs you'] };
  const fb = p => {
    if (p.state === 'CLOSED') return p.closeNote ? <span className="fbnote" title={p.closeNote}>“{p.closeNote}”</span> : <span className="reason">no reason given</span>;
    if (p.state !== 'OPEN' || !p.fb) return <span className="reason">–</span>;
    const [cls, label] = FB[p.fb] || ['', p.fb];
    return <span title={p.lastFbBy ? `last from ${p.lastFbBy}, ${dayHm(p.lastFbAt)}` : undefined}>{cls ? <span className={'badge ' + cls}>{label}</span> : <span className="reason">{label}</span>}</span>;
  };
  return (
    <section className="panel" aria-labelledby="prs-h">
      <h2 id="prs-h">Pull requests <span className="meta">{prs.length} total{decided ? ` · ${merged}/${decided} merged` : ''} · open cap {st.config.maxOpenBotPRs}</span>
        {needYou ? <span className="right"><span className="badge bad">{needYou} need{needYou === 1 ? 's' : ''} you</span></span> : null}</h2>
      {prs.length ? <table><thead><tr><th>Repository</th><th>State</th><th>Maintainer</th><th className="num">Opened</th></tr></thead><tbody>
        {prs.slice(0, 10).map(p => <tr key={p.url}>
          <td><a href={p.url} target="_blank" rel="noreferrer">{p.repo}</a>{p.issue ? <span className="reason"> #{p.issue}</span> : null}</td>
          <td>{state(p)}{p.state === 'OPEN' && p.ci === 'failing' ? <span className="badge bad" style={{ marginLeft: 6 }}>CI failing</span> : null}{p.state === 'OPEN' && p.pinged ? <span className="reason"> · pinged</span> : null}</td><td className="fbcell">{fb(p)}</td><td className="num">{dayHm(p.at)}</td></tr>)}
      </tbody></table>
        : <div className="empty"><b>No pull requests yet.</b> One opens only after a fix passes its tests and Claude’s review, or a typo fix passes the vetting model. Up to {st.config.maxPrsPerDay} a day.</div>}
    </section>
  );
}

function PrimaryCoder() {
  const [d, setD] = useState(null);
  const [msg, setMsg] = useState('');
  const load = () => fetch('/api/coders').then(r => r.json()).then(setD).catch(() => { });
  useEffect(() => { load(); }, []);
  if (!d) return null;
  const bench = Object.fromEntries((d.bench || []).map(b => [b.model, b]));
  const hold = d.publishMode === 'hold';
  const pick = async e => {
    const model = e.target.value; setMsg('Saving…');
    const r = await fetch('/api/primary-coder', { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ model }) }).catch(() => null);
    setMsg(r?.ok ? 'Saved. Applies from the next fix attempt.' : 'Could not save.'); load();
  };
  const togglePublish = async () => {
    const mode = hold ? 'normal' : 'hold'; setMsg('Saving…');
    const r = await fetch('/api/publish-mode', { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ mode }) }).catch(() => null);
    setMsg(r?.ok ? (mode === 'hold' ? 'Publishing on hold from the next run.' : 'Publishing resumed from the next run.') : 'Could not save.'); load();
  };
  return (
    <div className="primary-coder">
      <label htmlFor="primary-coder">First coder</label>
      <div className="primary-coder-row">
        <select id="primary-coder" value={d.primary || d.coders[0] || ''} onChange={pick}>
          {d.coders.map(m => <option key={m} value={m}>{m.replace(/^agy:/, '')}{bench[m] ? `  (benchmark ${bench[m].passed}, ${bench[m].seconds}s)` : ''}</option>)}
        </select>
        <button type="button" className="btn" aria-pressed={hold} onClick={togglePublish}>
          {hold ? 'Publishing on hold' : 'Hold PRs'}
        </button>
      </div>
      <span className="hint" role="status">{msg || `The others are tried next if it fails: ${d.coders.filter(m => m !== (d.primary || d.coders[0])).map(m => m.replace(/^agy:/, '')).join(', ')}`}</span>
    </div>
  );
}

function Coders({ st }) {
  const c = st.pipeline?.coders || {};
  const rows = Object.entries(c).sort((a, b) => b[1].tries - a[1].tries);
  const g = st.gpu, o = st.ollama, gem = st.pipeline?.geminiLimitedAt;
  const gemLimited = gem && Date.now() - Date.parse(gem) < 10 * 60e3;
  return (
    <section className="panel" aria-labelledby="coders-h">
      <h2 id="coders-h">Coders <span className="meta">all-time attempts</span></h2>
      <PrimaryCoder />
      {rows.length ? <table><thead><tr><th>Model</th><th className="num">Tries</th><th>Success</th><th className="num">Avg</th></tr></thead><tbody>
        {rows.map(([m, v]) => { const r = v.ok / Math.max(1, v.tries); return <tr key={m}>
          <td className="mono">{m.replace(/^agy:/, '')}</td><td className="num">{v.tries}</td>
          <td><div className="rate"><div className="meter" role="meter" aria-valuenow={Math.round(r * 100)} aria-valuemin={0} aria-valuemax={100} aria-label={`${m} success rate`}><div style={{ width: `${r * 100}%` }} /></div><span className="num">{Math.round(r * 100)}%</span></div></td>
          <td className="num">{Math.round(v.seconds / Math.max(1, v.tries) / 60)} min</td></tr>; })}
      </tbody></table> : <div className="empty">No coding attempts recorded yet.</div>}
      <dl className="kv" style={{ marginTop: 16 }}>
        {g && <><dt>GPU</dt><dd>{g.name.replace('NVIDIA GeForce ', '')} · {(g.usedMiB / 1024).toFixed(1)} of {(g.totalMiB / 1024).toFixed(0)} GB · {g.util}% · {g.temp}°C
          <div className="meter" style={{ marginTop: 6 }} role="meter" aria-valuenow={g.usedMiB} aria-valuemax={g.totalMiB} aria-label="GPU memory"><div style={{ width: `${100 * g.usedMiB / g.totalMiB}%` }} /></div></dd></>}
        <dt>In memory</dt><dd>{o?.loaded?.length ? o.loaded.map(l => `${l.name} (${l.vramGB} GB)`).join(', ') : 'none'}</dd>
        <dt>Gemini</dt><dd>{gemLimited ? <span className="badge warn">rate-limited at {hm(gem)}, using local model</span> : `${st.config.geminiModel} · triage, planning, typo vetting`}</dd>
        <dt>Local coders</dt><dd>{st.config.localCodersEnabled ? 'on, after Gemini' : 'off (qwen does triage and checks only)'}</dd>
        <dt>Gemini quota</dt><dd>{st.pipeline?.agyQuota ? <>{st.pipeline.agyQuota.buckets.map(b => `${b.window === '5h' ? '5-hour' : b.window} ${Math.round(b.remaining * 100)}%`).join(' · ')}{st.pipeline.agyQuota.paused && <span className="badge warn" style={{ marginLeft: 8 }}>paused until {dayHm(st.pipeline.agyQuota.until)}</span>}</> : 'checked at the next run'}</dd>
        <dt>Claude</dt><dd>{st.pipeline?.claudeLimit ? <span className="badge warn">plan limit, reviews resume {hm(st.pipeline.claudeLimit.until)}</span> : <>reviews with {st.config.claudeModel || 'default model'} · {st.pipeline?.reviewsHour ?? 0}/{st.config.maxReviewsPerHour} this hour</>}</dd>
      </dl>
    </section>
  );
}

function Categories({ st }) {
  const c = st.pipeline?.categories;
  const rows = c ? Object.entries(c).sort((a, b) => b[1].weight - a[1].weight) : [];
  return (
    <section className="panel" aria-labelledby="cat-h">
      <h2 id="cat-h">Where it looks first <span className="meta">success estimate, learns from results</span></h2>
      {rows.length ? <table><thead><tr><th>Area</th><th className="num">Tried</th><th className="num">Approved</th><th className="num">Merged</th><th className="num">Closed</th><th>Estimate</th></tr></thead><tbody>
        {rows.map(([id, v], i) => <tr key={id}>
          <td>{v.name}{v.explore ? <span className="badge info" style={{ marginLeft: 6 }}>trying this run</span> : null}</td><td className="num">{v.tried}</td><td className="num">{v.approved}</td><td className="num">{v.merged}</td><td className="num">{v.closed ?? 0}</td>
          <td><div className="rate"><div className="meter" role="meter" aria-valuenow={Math.round(v.weight * 100)} aria-valuemin={0} aria-valuemax={100} aria-label={`${v.name} estimate`}><div style={{ width: `${Math.min(100, v.weight * 200)}%`, background: i === 0 ? 'var(--good)' : undefined }} /></div><span className="num">{Math.round(v.weight * 100)}%</span></div></td></tr>)}
      </tbody></table> : <div className="empty">Category estimates appear after the next discovery run.</div>}
    </section>
  );
}

const safeDayHm = v => (v != null && Number.isFinite(typeof v === 'number' ? v : Date.parse(v))) ? dayHm(v) : null;

function quotaRunwayText(pts, bucket, now) {
  const resetMs = bucket?.reset ? Date.parse(bucket.reset) : NaN;
  if (Number.isFinite(resetMs) && resetMs <= now) return 'reset passed (data may be stale)';
  const cut24 = now - 24 * 3600e3;
  const recent = pts.filter(p => p.t >= cut24 && p.t <= now && Number.isFinite(p.rem));
  if (recent.length < 2) return 'not enough 24 h history yet';
  const spanH = (now - recent[0].t) / 3600e3;
  const sampleSpanH = (recent[recent.length - 1].t - recent[0].t) / 3600e3;
  if (spanH < 1 || sampleSpanH < 0.5) return 'not enough 24 h history yet';
  let drop = 0;
  for (let i = 1; i < recent.length; i++) {
    const d = recent[i - 1].rem - recent[i].rem;
    if (d > 0) drop += d;
  }
  const rate = drop / spanH;
  const rem = Number.isFinite(bucket?.remaining) ? bucket.remaining : recent[recent.length - 1].rem;
  if (!Number.isFinite(rem)) return 'current quota unknown';
  if (rem <= 0) return 'runs out in 0 h';
  if (rate <= 0) return 'lasts until the reset';
  const hoursLeft = rem / rate;
  const hoursToReset = Number.isFinite(resetMs) ? (resetMs - now) / 3600e3 : Infinity;
  if (hoursLeft >= hoursToReset) return 'lasts until the reset';
  const h = hoursLeft < 10 ? hoursLeft.toFixed(1) : Math.round(hoursLeft);
  return `at the last 24 h burn rate, runs out in ${h} h`;
}

function QuotaChart({ winKey, label, pts, bucket, now, setTip }) {
  const t1 = now, t0 = now - 7 * 864e5;
  const W = 520, H = 148, P = { l: 40, r: 10, t: 10, b: 24 };
  const x = t => P.l + (W - P.l - P.r) * Math.max(0, Math.min(1, (t - t0) / (t1 - t0)));
  const y = v => P.t + (H - P.t - P.b) * (1 - Math.max(0, Math.min(1, v)));
  const { prior, inRange, tipPts, pathD, areaD, runway } = useMemo(() => {
    let pr = null;
    const ir = [];
    for (const p of pts) {
      if (!Number.isFinite(p.rem)) continue;
      if (p.t < t0) pr = p;
      else if (p.t <= t1) ir.push(p);
    }
    const draw = pr ? [{ t: t0, rem: pr.rem }, ...ir] : ir;
    const pD = draw.length
      ? draw.map((p, i) => (i ? `H${x(p.t).toFixed(1)}V${y(p.rem).toFixed(1)}` : `M${x(p.t).toFixed(1)} ${y(p.rem).toFixed(1)}`)).join('')
        + (draw[draw.length - 1].t < t1 ? `H${x(t1).toFixed(1)}` : '')
      : '';
    const aD = pD ? `${pD}V${y(0).toFixed(1)}H${x(draw[0].t).toFixed(1)}Z` : '';
    return { prior: pr, inRange: ir, tipPts: pr ? [pr, ...ir] : ir, pathD: pD, areaD: aD, runway: quotaRunwayText(pts, bucket, now) };
  }, [pts, bucket, now]);
  const rem = Number.isFinite(bucket?.remaining) ? bucket.remaining : tipPts.length ? tipPts[tipPts.length - 1].rem : null;
  const resetStr = safeDayHm(bucket?.reset);
  const onMove = e => {
    if (!tipPts.length) return;
    const rect = e.currentTarget.getBoundingClientRect();
    const t = t0 + ((e.clientX - rect.left) / rect.width - P.l / W) / ((W - P.l - P.r) / W) * (t1 - t0);
    if (t < tipPts[0].t) { setTip(null); return; }
    let best = tipPts[0];
    for (const p of tipPts) { if (p.t <= t) best = p; else break; }
    setTip({ x: e.clientX, y: e.clientY, body: <><b>{label}</b><br />{Math.round(best.rem * 100)}% remaining<br /><span className="dim">{dayHm(best.t)}</span></> });
  };
  return (
    <div className="quota-card">
      <div className="quota-head">
        <b>{label}</b>
        <span className="mono">{rem !== null ? `${Math.round(rem * 100)}% left` : '—'}</span>
      </div>
      <div className="quota-meta">
        <span>{resetStr ? `Resets ${resetStr}` : 'Reset time unknown'}</span>
        <span>{runway}</span>
      </div>
      {tipPts.length ? (
        <div className="chart">
          <svg viewBox={`0 0 ${W} ${H}`} role="img" aria-label={`${label} Gemini quota over the last 7 days`} onMouseMove={onMove} onMouseLeave={() => setTip(null)}>
            {[0, 0.5, 1].map(t => <g key={t}><line className="grid-line" x1={P.l} x2={W - P.r} y1={y(t)} y2={y(t)} /><text className="axis" x={P.l - 6} y={y(t) + 4} textAnchor="end">{Math.round(t * 100)}%</text></g>)}
            {areaD && <path d={areaD} fill="var(--shelf)" />}
            {pathD && <path d={pathD} fill="none" stroke="var(--bar)" strokeWidth="1.75" />}
            {inRange.length > 0 && <circle cx={x(inRange[inRange.length - 1].t)} cy={y(inRange[inRange.length - 1].rem)} r={inRange.length === 1 && !prior ? 3.5 : 3} fill="var(--bar)" />}
            <text className="axis" x={P.l} y={H - 6}>{ist(t0, { day: 'numeric', month: 'short' })}</text>
            <text className="axis" x={W - P.r} y={H - 6} textAnchor="end">now</text>
          </svg>
        </div>
      ) : <div className="empty">No {winKey} quota history recorded yet.</div>}
    </div>
  );
}

function QuotaRunway({ setTip }) {
  const [data, err] = usePoll('/api/quota-history', 30000);
  const tick = useNow(60000);
  const now = useMemo(() => Date.now(), [data, tick]);
  const byWin = useMemo(() => {
    const out = { weekly: [], '5h': [] };
    for (const e of data?.history || []) {
      const t = Date.parse(e.at);
      if (!Number.isFinite(t) || !Number.isFinite(e.remaining)) continue;
      (out[e.window] ||= []).push({ t, rem: e.remaining });
    }
    for (const k of Object.keys(out)) out[k].sort((a, b) => a.t - b.t);
    return out;
  }, [data]);
  const buckets = data?.current?.buckets || [];
  const lim = data?.claudeLimit;
  const limUntil = safeDayHm(lim?.until);
  return (
    <section className="panel span-12" aria-labelledby="quota-h">
      <h2 id="quota-h">Gemini quota runway <span className="meta">last 7 days · step chart</span>
        <span className="right">
          {!data ? (err ? <span className="badge bad">Claude status unavailable</span> : <span className="badge">Loading…</span>)
            : lim?.active
              ? <span className="badge warn" title={lim.reason || undefined}>Claude paused{limUntil ? ` until ${limUntil}` : ''}</span>
              : <span className="badge good">Claude available{limUntil ? ` · last limit ${limUntil}` : ''}</span>}
        </span>
      </h2>
      {!data ? (err ? <div className="empty">Could not load quota history.</div> : <div className="skeleton" style={{ height: 140 }} />) : (
        <>
          {lim?.active && lim.reason && <div className="quota-claude reason">Claude limit: {lim.reason}</div>}
          <div className="quota-grid">
            {[['weekly', 'Weekly'], ['5h', '5-hour']].map(([k, lbl]) => (
              <QuotaChart key={k} winKey={k} label={lbl} pts={byWin[k] || []} bucket={buckets.find(b => b.window === k)} now={now} setTip={setTip} />
            ))}
          </div>
        </>
      )}
    </section>
  );
}

/* ---------- spend chart + runs ---------- */
function Spend({ runs, setTip }) {
  const data = runs.filter(r => r.claude);
  const total = data.reduce((a, r) => a + r.claude.cost, 0);
  if (!data.length) return <section className="panel span-5"><h2>Claude usage</h2><div className="empty">No Claude sessions yet.</div></section>;
  const W = 520, H = 200, P = { l: 44, r: 6, t: 10, b: 26 };
  const max = Math.max(0.5, ...data.map(d => d.claude.cost)) * 1.12;
  const step = (W - P.l - P.r) / data.length, bw = Math.max(4, Math.min(26, step - 3));
  const x = i => P.l + i * step + (step - bw) / 2, y = v => P.t + (H - P.t - P.b) * (1 - v / max);
  const ticks = [0, max / 2, max];
  return (
    <section className="panel span-5" aria-labelledby="spend-h">
      <h2 id="spend-h">Claude usage <span className="meta">{data.length} sessions · {money(total)} at API prices, covered by your plan</span></h2>
      <div className="chart">
        <svg viewBox={`0 0 ${W} ${H}`} role="img" aria-label={`Claude cost per session, total ${money(total)}`}>
          {ticks.map(t => <g key={t}><line className="grid-line" x1={P.l} x2={W - P.r} y1={y(t)} y2={y(t)} /><text className="axis" x={P.l - 8} y={y(t) + 4} textAnchor="end">{money(t)}</text></g>)}
          {data.map((d, i) => { const top = y(d.claude.cost), h = Math.max(2, y(0) - top);
            return <g key={d.id} onMouseMove={e => setTip({ x: e.clientX, y: e.clientY, body: <><b>{dayHm(d.at)}</b><br />{money(d.claude.cost)} · {d.claude.turns} turns{d.result?.status && <><br /><span className="dim">{d.result.status === 'ready' ? 'approved' : 'declined'}{d.result.repo ? ` · ${d.result.repo}` : ''}</span></>}</> })} onMouseLeave={() => setTip(null)}>
              <rect x={P.l + i * step} y={P.t} width={step} height={H - P.t - P.b} fill="transparent" />
              <path d={`M${x(i)} ${y(0)} V${y(0) - h + 3} Q${x(i)} ${y(0) - h} ${x(i) + 3} ${y(0) - h} H${x(i) + bw - 3} Q${x(i) + bw} ${y(0) - h} ${x(i) + bw} ${y(0) - h + 3} V${y(0)} Z`} fill="var(--bar)" />
            </g>; })}
          <text className="axis" x={P.l} y={H - 6}>{dayHm(data[0].at)}</text>
          <text className="axis" x={W - P.r} y={H - 6} textAnchor="end">{dayHm(data[data.length - 1].at)}</text>
        </svg>
      </div>
    </section>
  );
}

function Runs({ runs }) {
  const rows = [...runs].reverse().filter(r => r.claude || r.local || r.result).slice(0, 7);
  return (
    <section className="panel span-7" aria-labelledby="runs-h">
      <h2 id="runs-h">Recent decisions</h2>
      {rows.length ? <table><thead><tr><th>When</th><th>Coded by</th><th>Verdict</th></tr></thead><tbody>
        {rows.map(r => <tr key={r.id}>
          <td style={{ whiteSpace: 'nowrap' }}>{dayHm(r.at)}</td>
          <td className="mono" style={{ whiteSpace: 'nowrap' }}>{r.local ? r.local.model.replace(/^agy:/, '') : r.claude ? 'Claude' : '—'}</td>
          <td>{r.result ? <span className={'badge ' + (r.result.status === 'ready' ? 'good' : '')}>{r.result.status === 'ready' ? 'approved' : 'declined'}</span> : <span className="badge">no fix</span>}{' '}
            <span className="reason clip">{r.result?.reason || r.result?.title || ''}</span></td></tr>)}
      </tbody></table> : <div className="empty">No runs with a decision yet.</div>}
    </section>
  );
}

function MorningDigest() {
  const [d, err] = usePoll('/api/digest', 60000);
  const lines = Array.isArray(d?.lines) ? d.lines : [];
  return (
    <section className="panel span-12" aria-labelledby="digest-h">
      <h2 id="digest-h">Morning digest <span className="meta">{d?.at ? `updated ${dayHm(d.at)} IST` : 'daily at 08:45 IST'}</span></h2>
      {err ? <div className="empty">Could not load morning digest.</div>
        : lines.length ? (
          <ul className="self-list">
            {lines.map((l, i) => <li key={i}>{l}</li>)}
          </ul>
        ) : <div className="empty">No morning digest yet. It runs daily at 08:45 IST.</div>}
    </section>
  );
}

function Changes({ progress }) {
  return (
    <section className="panel span-12">
      <details className="changes">
        <summary><ChevronRight className="chev" size={16} aria-hidden="true" />Change log <span className="meta">{progress.length} entries · latest {progress.length ? hm(progress[progress.length - 1].at) : '—'}</span></summary>
        <ul className="steps">{[...progress].reverse().map((p, i) => <li key={i} className={p.state}>
          {p.state === 'done' ? <CircleCheck size={16} aria-label="done" /> : p.state === 'running' ? <CircleDot size={16} aria-label="in progress" /> : <Circle size={16} aria-label="pending" />}
          <span>{p.step}</span><time>{hm(p.at)}</time></li>)}</ul>
      </details>
    </section>
  );
}

/* ---------- page ---------- */
function Standalone({ view }) {
  const name = { live: 'Live coder', ide: 'IDE', office: 'Precinct 7777' }[view] || 'Model activity';
  useEffect(() => { document.title = 'OSS Bot · ' + name; }, [name]);
  return (
    <div className="standalone">
      <header className="top slim"><div className="brand"><h1>{name}</h1><span>OSS Bot</span></div></header>
      {view === 'live' ? <LiveCoder /> : view === 'ide' ? <Ide /> : view === 'office' ? <Precinct /> : <Activity />}
    </div>
  );
}

export default function App() {
  const view = new URLSearchParams(location.search).get('view');
  if (view === 'live' || view === 'activity' || view === 'ide' || view === 'office') return <Standalone view={view} />;
  return <Dashboard />;
}

function Dashboard() {
  const [st, err] = usePoll('/api/status', 3000);
  const [wins, setWins] = useState({ live: false, act: false, ide: false, office: false });
  const toggle = k => setWins(w => ({ ...w, [k]: !w[k] }));
  const now = useNow();
  const [tip, setTip] = useState(null);
  const running = st?.task?.state === 'Running';
  return (
    <div className="app">
      <header className="top">
        <div className="brand"><h1>OSS Bot</h1><span>autonomous open-source contributor</span></div>
        <div className="spacer" />
        <div className="win-btns">
          <button className="btn" aria-pressed={wins.live} onClick={() => toggle('live')}><Eye size={15} aria-hidden="true" />Live coder</button>
          <button className="btn" aria-pressed={wins.act} onClick={() => toggle('act')}><ActivityIcon size={15} aria-hidden="true" />Model activity</button>
          <button className="btn" aria-pressed={wins.ide} onClick={() => toggle('ide')}><Code2 size={15} aria-hidden="true" />IDE</button>
          <button className="btn" aria-pressed={wins.office} onClick={() => toggle('office')}><Shield size={15} aria-hidden="true" />Precinct</button>
        </div>
        {st && <div className="health">
          <span className="item"><span className={'dot ' + (err ? 'bad' : 'good')} />{err ? 'Dashboard offline' : 'Live'}</span>
          {st.config?.publishMode === 'hold' && <span className="item paused"><CirclePause size={15} aria-hidden="true" />Publishing on hold</span>}
          {st.pipeline?.pause && <a className="item paused" href={st.pipeline.pause.url} target="_blank" rel="noreferrer" title={st.pipeline.pause.why}><TriangleAlert size={15} aria-hidden="true" />Paused until {dayHm(st.pipeline.pause.until)}: {st.pipeline.pause.why}</a>}
          <span className="item"><CalendarClock size={15} aria-hidden="true" />Scheduler {st.task ? (running ? 'running' : 'ready') : 'missing'}</span>
          <span className="item"><Cpu size={15} aria-hidden="true" /><span className={'dot ' + (st.ollama?.up ? 'good' : 'bad')} />Ollama {st.ollama?.up ? st.ollama.version : 'down'}</span>
          <span className="item"><Clock size={15} aria-hidden="true" /><span className="clock">{ist(now, { weekday: 'short', day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit', second: '2-digit' })} IST</span></span>
        </div>}
      </header>
      {!st ? (err ? <div className="empty"><b>Can’t reach the dashboard server.</b> It starts at logon (task ClaudeOssBotDashboard). Run <code>node server.js</code> in the dashboard folder to start it now.</div>
        : <div className="grid"><div className="panel span-12"><div className="skeleton" style={{ height: 80 }} /></div></div>) : (
        <main className="grid">
          <Now st={st} now={now} />
          <Tracks st={st} now={now} setTip={setTip} />
          <PipelineFunnel />
          <Log />
          <div className="span-5 side">
            <Prs st={st} />
            <Coders st={st} />
            <Categories st={st} />
          </div>
          <Runs runs={st.runs} />
          <Spend runs={st.runs} setTip={setTip} />
          <QuotaRunway setTip={setTip} />
          <SelfWork onIde={() => setWins(w => ({ ...w, ide: true }))} />
          <MorningDigest />
          <Changes progress={st.progress || []} />
        </main>
      )}
      {wins.live && <FloatWin title="Live coder" sub="steps and file changes as they happen" view="live" onClose={() => toggle('live')}
        initial={{ x: Math.max(16, window.innerWidth - 1120), y: 80, w: Math.min(1080, window.innerWidth - 32), h: Math.min(680, window.innerHeight - 110) }}><LiveCoder /></FloatWin>}
      {wins.act && <FloatWin title="Model activity" sub="every call and step, all models" view="activity" onClose={() => toggle('act')}
        initial={{ x: 24, y: Math.max(80, window.innerHeight - 560), w: Math.min(900, window.innerWidth - 48), h: 500 }}><Activity /></FloatWin>}
      {wins.ide && <FloatWin title="IDE" sub="the working copy the model is editing, live" view="ide" onClose={() => toggle('ide')}
        initial={{ x: 16, y: 64, w: window.innerWidth - 32, h: window.innerHeight - 90 }}><Ide /></FloatWin>}
      {wins.office && <FloatWin title="Precinct" sub="Precinct 7777 — live pixel-art pipeline view" view="office" onClose={() => toggle('office')}
        initial={{ x: 24, y: 56, w: Math.min(1260, window.innerWidth - 48), h: Math.min(780, window.innerHeight - 84) }}><Precinct /></FloatWin>}
      {tip && <div className="tip" role="tooltip" style={{ left: Math.min(tip.x + 14, window.innerWidth - 380), top: tip.y + 16 }}>{tip.body}</div>}
    </div>
  );
}
