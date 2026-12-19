import { useEffect, useMemo, useRef, useState } from 'react';
import {
  ExternalLink, X, Minus, Maximize2, FileCode2, Brain, Terminal, MessageSquareText, FilePlus2, Pencil, FileSearch,
  ChevronRight, CircleCheck, CircleX, GitCommitHorizontal, Wrench,
} from 'lucide-react';

/* ---------- shared ---------- */
function usePoll(url, ms) {
  const [data, setData] = useState(null);
  useEffect(() => {
    let alive = true;
    const tick = () => fetch(url).then(r => r.json()).then(d => alive && setData(d)).catch(() => { });
    tick(); const id = setInterval(tick, ms);
    return () => { alive = false; clearInterval(id); };
  }, [url, ms]);
  return data;
}
const hms = d => d ? new Date(d).toLocaleTimeString('en-GB', { timeZone: 'Asia/Kolkata' }) : '';
const dur = ms => { const s = Math.max(0, Math.round(ms / 1000)); return s < 60 ? `${s}s` : `${Math.floor(s / 60)} min ${s % 60}s`; };
const short = m => String(m || '').replace(/^agy:/, '').replace(/ \(High\)$/, '');

/* keeps a scroll box pinned to the bottom unless the reader scrolled up */
function useStick(dep) {
  const ref = useRef(null), stick = useRef(true);
  useEffect(() => { const el = ref.current; if (el && stick.current) el.scrollTop = el.scrollHeight; }, [dep]);
  const onScroll = e => { const el = e.currentTarget; stick.current = el.scrollHeight - el.scrollTop - el.clientHeight < 60; };
  return [ref, onScroll];
}

/* ---------- floating window ---------- */
export function FloatWin({ title, sub, view, onClose, initial, children }) {
  const [pos, setPos] = useState(initial);
  const [min, setMin] = useState(false);
  const drag = useRef(null);
  const down = e => {
    if (e.target.closest('button')) return;
    drag.current = { x: e.clientX - pos.x, y: e.clientY - pos.y };
    e.currentTarget.setPointerCapture(e.pointerId);
  };
  const move = e => { if (!drag.current) return; setPos(p => ({ ...p, x: Math.max(0, Math.min(window.innerWidth - 160, e.clientX - drag.current.x)), y: Math.max(0, Math.min(window.innerHeight - 44, e.clientY - drag.current.y)) })); };
  const up = () => { drag.current = null; };
  const popOut = () => { window.open(`/?view=${view}`, `ossbot-${view}`, 'popup,width=1180,height=820'); onClose(); };
  return (
    <div className={'fwin' + (min ? ' min' : '')} style={{ left: pos.x, top: pos.y, width: min ? 320 : pos.w, height: min ? 'auto' : pos.h }} role="dialog" aria-label={title}>
      <div className="fwin-bar" onPointerDown={down} onPointerMove={move} onPointerUp={up}>
        <span className="fwin-title">{title}</span>{sub && <span className="fwin-sub">{sub}</span>}
        <span className="spacer" />
        <button className="icon-btn" onClick={() => setMin(m => !m)} aria-label={min ? 'Restore' : 'Minimise'} title={min ? 'Restore' : 'Minimise'}>{min ? <Maximize2 size={15} /> : <Minus size={15} />}</button>
        <button className="icon-btn" onClick={popOut} aria-label="Open in its own window" title="Open in its own window"><ExternalLink size={15} /></button>
        <button className="icon-btn" onClick={onClose} aria-label="Close" title="Close"><X size={15} /></button>
      </div>
      {!min && <div className="fwin-body">{children}</div>}
    </div>
  );
}

/* ---------- live coder ---------- */
const TOOL_ICON = n => /edit|write|replace|create/i.test(n) ? Pencil : /read|view/i.test(n) ? FileCode2 : /grep|glob|search|find|list/i.test(n) ? FileSearch : /bash|command|shell|run/i.test(n) ? Terminal : Wrench;

function Step({ s }) {
  const [open, setOpen] = useState(false);
  if (s.kind === 'think') return <div className="lstep think"><Brain size={14} aria-hidden="true" /><div><div className="who">Thinking</div><p>{s.text}</p></div></div>;
  if (s.kind === 'say') return <div className="lstep say"><MessageSquareText size={14} aria-hidden="true" /><div><div className="who">Says{s.streaming && <span className="typing"> · typing</span>}</div><p>{s.text}</p></div></div>;
  const Ic = TOOL_ICON(s.name);
  return (
    <div className={'lstep tool' + (s.error ? ' err' : '')}>
      <Ic size={14} aria-hidden="true" />
      <div>
        <button className="tool-line" onClick={() => setOpen(o => !o)} aria-expanded={open} disabled={!s.output}>
          <b>{s.name}</b> <span className="mono">{s.detail}</span>{s.output && <ChevronRight size={13} className={'chev' + (open ? ' open' : '')} aria-hidden="true" />}
        </button>
        {open && s.output && <pre className="out">{s.output}</pre>}
      </div>
    </div>
  );
}

function Diff({ work, pick, setPick }) {
  const chunks = useMemo(() => (work?.diff || '').split(/(?=^diff --git )/m).filter(Boolean).map(c => ({ file: (c.match(/^diff --git a\/(.+?) b\//) || [])[1], body: c })), [work?.diff]);
  if (!work) return <div className="empty">No working copy for this session yet.</div>;
  if (!work.files.length) return <div className="empty"><b>No changes yet.</b> Edits appear here the moment the model saves a file.</div>;
  const shown = pick ? chunks.filter(c => c.file === pick) : chunks;
  return (
    <>
      <ul className="files">
        <li><button aria-pressed={!pick} onClick={() => setPick(null)}>All files <span className="n">{work.files.length}</span></button></li>
        {work.files.map(f => <li key={f.file}><button aria-pressed={pick === f.file} onClick={() => setPick(f.file)} title={f.file}>
          {f.untracked ? <FilePlus2 size={13} aria-hidden="true" /> : <FileCode2 size={13} aria-hidden="true" />}<span className="fname">{f.file}</span>
          <span className="add">+{f.add}</span><span className="del">−{f.del}</span></button></li>)}
      </ul>
      {work.commits?.length > 0 && <div className="commits">{work.commits.map(c => <div key={c}><GitCommitHorizontal size={13} aria-hidden="true" /> <span className="mono">{c}</span></div>)}</div>}
      <div className="diff mono">
        {shown.map(c => <div key={c.file} className="dfile">
          <div className="dhead">{c.file}</div>
          {c.body.split('\n').filter(l => !/^(diff --git|index |--- |\+\+\+ |new file)/.test(l)).map((l, i) =>
            <div key={i} className={'dl ' + (l.startsWith('@@') ? 'hunk' : l[0] === '+' ? 'ins' : l[0] === '-' ? 'rem' : '')}>{l || ' '}</div>)}
        </div>)}
      </div>
    </>
  );
}

export function LiveCoder() {
  const d = usePoll('/api/live', 2000);
  const [pick, setPick] = useState(null);
  const [showThink, setShowThink] = useState(true);
  const steps = (d?.steps || []).filter(s => showThink || s.kind !== 'think');
  const [ref, onScroll] = useStick(steps.length + (steps.at(-1)?.text?.length || 0));
  const s = d?.session;
  const [, tick] = useState(0); useEffect(() => { const i = setInterval(() => tick(x => x + 1), 1000); return () => clearInterval(i); }, []);
  if (!d) return <div className="live-empty"><div className="skeleton" style={{ height: 18, width: 240 }} /></div>;
  if (!s) return <div className="live-empty empty"><b>No coding session recorded yet.</b> When a run reaches the fix stage, the model’s steps stream here on the left and its file changes on the right. Runs start at the top of each hour.</div>;
  const edits = steps.filter(x => x.kind === 'tool' && /edit|write|replace|create/i.test(x.name)).length;
  return (
    <div className="live">
      <div className="live-head">
        <span className={'dot ' + (s.active ? 'good live' : '')} />
        <b>{short(s.model)}</b>
        <span className="mute">{s.active ? 'working' : 'finished'}{s.repo ? <> on <span className="mono">{s.repo}</span></> : null}</span>
        <span className="mute">· {s.active ? `running ${dur(Date.now() - Date.parse(s.started))}` : `ended ${hms(s.updated)}`}</span>
        <span className="mute">· {steps.filter(x => x.kind === 'tool').length} tool calls, {edits} edits</span>
        <span className="spacer" />
        <label className="chk"><input type="checkbox" checked={showThink} onChange={e => setShowThink(e.target.checked)} /> Show thinking</label>
      </div>
      <div className="live-cols">
        <div className="timeline" ref={ref} onScroll={onScroll} tabIndex={0} aria-label="Model steps">
          {steps.length ? steps.map((x, i) => <Step key={i} s={x} />) : <div className="empty">Waiting for the model’s first step…</div>}
          {d.result && <div className={'lstep final ' + (d.result.ok ? 'ok' : 'bad')}>{d.result.ok ? <CircleCheck size={14} /> : <CircleX size={14} />}
            <div><div className="who">{d.result.ok ? 'Finished' : 'Stopped'}{d.result.turns ? ` after ${d.result.turns} turns` : ''}{d.result.cost ? ` · $${d.result.cost.toFixed(2)}` : ''}</div>{d.result.text && <p>{d.result.text}</p>}</div></div>}
        </div>
        <div className="changes-pane"><Diff work={d.work} pick={pick} setPick={setPick} /></div>
      </div>
    </div>
  );
}

/* ---------- all-model activity ---------- */
const family = m => /gemini-|flash/i.test(m) ? 'Gemini API' : /helium|hydrogen/i.test(m) ? 'Gemini Helium' : /claude/i.test(m) ? 'Claude' : 'Local (Ollama)';
const KIND = { call: 'call', tool: 'tool', say: 'says', think: 'thinks', done: 'done' };

function Ev({ e }) {
  const [open, setOpen] = useState(false);
  const has = e.kind === 'call' || e.output;
  return (
    <div className={'ev k-' + e.kind + (e.error ? ' err' : '')}>
      <time>{hms(e.at)}</time>
      <span className={'who f-' + family(e.model).replace(/\W/g, '')}>{short(e.model)}</span>
      <div className="what">
        <button className="ev-line" onClick={() => has && setOpen(o => !o)} aria-expanded={has ? open : undefined} disabled={!has}>
          <span className="kind">{e.kind === 'call' ? e.task : e.kind === 'tool' ? e.name : KIND[e.kind]}</span>
          <span className="txt">{e.kind === 'call' ? `${e.repo ? e.repo + ' · ' : ''}${e.seconds}s · ${String(e.reply || '').slice(0, 160)}` : e.text}</span>
          {has && <ChevronRight size={13} className={'chev' + (open ? ' open' : '')} aria-hidden="true" />}
        </button>
        {open && (e.kind === 'call'
          ? <div className="io"><div><div className="lbl">Prompt</div><pre>{e.prompt}</pre></div><div><div className="lbl">Reply</div><pre>{e.reply}</pre></div></div>
          : <pre className="out">{e.output}</pre>)}
      </div>
    </div>
  );
}

export function Activity() {
  const all = usePoll('/api/activity?n=600', 3000);
  const [fam, setFam] = useState('All');
  const [kinds, setKinds] = useState({ call: true, tool: true, say: true, think: false, done: true });
  const fams = ['All', 'Gemini API', 'Local (Ollama)', 'Gemini Helium', 'Claude'];
  const ev = (all || []).filter(e => (fam === 'All' || family(e.model) === fam) && kinds[e.kind] !== false);
  const [ref, onScroll] = useStick(ev.length);
  return (
    <div className="act">
      <div className="act-bar">
        <span className="tabs" role="group" aria-label="Model">
          {fams.map(f => <button key={f} aria-pressed={fam === f} onClick={() => setFam(f)}>{f}</button>)}
        </span>
        <span className="spacer" />
        {Object.keys(kinds).map(k => <label key={k} className="chk"><input type="checkbox" checked={kinds[k]} onChange={e => setKinds(o => ({ ...o, [k]: e.target.checked }))} /> {k === 'call' ? 'Calls' : k === 'tool' ? 'Tools' : k === 'say' ? 'Messages' : k === 'think' ? 'Thinking' : 'Results'}</label>)}
      </div>
      <div className="act-list" ref={ref} onScroll={onScroll} tabIndex={0} aria-label="Model activity">
        {!all ? <div className="skeleton" style={{ height: 18, margin: 12 }} />
          : ev.length ? ev.map((e, i) => <Ev key={i} e={e} />)
            : <div className="empty" style={{ margin: 12 }}><b>Nothing yet.</b> Every triage, planning and vetting call (Gemini or Ollama) and every step a coder or Claude takes is recorded from the next run on.</div>}
      </div>
    </div>
  );
}
