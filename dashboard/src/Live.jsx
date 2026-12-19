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
        {view && <button className="icon-btn" onClick={popOut} aria-label="Open in its own window" title="Open in its own window"><ExternalLink size={15} /></button>}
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

/* ---------- IDE: explorer, editor with changed lines, agent steps; follows the model live ---------- */
function buildTree(files) {
  const root = { dirs: {}, files: [] };
  for (const f of files) { const parts = f.split('/'); let n = root; for (const p of parts.slice(0, -1)) n = n.dirs[p] ||= { dirs: {}, files: [] }; n.files.push(f); }
  return root;
}
function TreeNode({ node, name, depth, cur, open, changed }) {
  const dirs = Object.keys(node.dirs).sort();
  const body = <>
    {dirs.map(d => <TreeNode key={d} node={node.dirs[d]} name={d} depth={depth + 1} cur={cur} open={open} changed={changed} />)}
    {node.files.sort().map(f => <button key={f} className={'ide-file' + (cur === f ? ' cur' : '') + (changed[f] ? ' chg' : '')} style={{ paddingLeft: 10 + (depth + 1) * 12 }} onClick={() => open(f)} title={f}>
      <FileCode2 size={13} aria-hidden="true" /><span>{f.split('/').pop()}</span>{changed[f] && <i className="dot-chg" aria-label="changed" />}</button>)}
  </>;
  if (depth < 0) return body;
  const hasChg = Object.keys(changed).some(f => f.startsWith(name + '/') || f.includes('/' + name + '/'));
  return <details open={hasChg || depth < 0}><summary style={{ paddingLeft: 10 + depth * 12 }}>{name}</summary>{body}</details>;
}
export function Ide() {
  const d = usePoll('/api/live', 2000);
  const tree = usePoll('/api/live/tree', 5000);
  const [tabs, setTabs] = useState([]), [cur, setCur] = useState(null), [follow, setFollow] = useState(true), [file, setFile] = useState(null);
  const changed = useMemo(() => Object.fromEntries((d?.work?.files || []).map(f => [f.file, f])), [d?.work?.files]);
  const open = f => { setTabs(t => t.includes(f) ? t : [...t.slice(-7), f]); setCur(f); };
  const closeTab = f => { setTabs(t => t.filter(x => x !== f)); if (cur === f) setCur(tabs.filter(x => x !== f).at(-1) || null); };
  // follow mode: open the file the model touched last
  const steps = d?.steps || [];
  const lastFile = useMemo(() => {
    const all = tree?.files || [];
    for (let i = steps.length - 1; i >= 0; i--) { const s = steps[i]; if (s.kind !== 'tool') continue;
      const det = String(s.detail || '').replace(/\\/g, '/');
      const hit = all.filter(f => det.endsWith(f) || det.includes('/' + f) || det === f).sort((a, b) => b.length - a.length)[0];
      if (hit) return hit; }
    return null;
  }, [steps.length, tree?.files?.length]);
  useEffect(() => { if (follow && lastFile && lastFile !== cur) open(lastFile); }, [follow, lastFile]);
  useEffect(() => {
    if (!cur) { setFile(null); return; }
    let alive = true; const tick = () => fetch('/api/live/file?f=' + encodeURIComponent(cur)).then(r => r.json()).then(x => alive && setFile(x)).catch(() => { });
    tick(); const id = setInterval(tick, 2500); return () => { alive = false; clearInterval(id); };
  }, [cur]);
  const edRef = useRef(null);
  const firstAdded = file?.added?.[0];
  useEffect(() => { if (follow && firstAdded && edRef.current) { const el = edRef.current.querySelector(`[data-ln="${firstAdded}"]`); el?.scrollIntoView({ block: 'center' }); } }, [cur, firstAdded, follow]);
  const [ref, onScroll] = useStick(steps.length + (steps.at(-1)?.text?.length || 0));
  const s = d?.session;
  if (!d) return <div className="live-empty"><div className="skeleton" style={{ height: 18, width: 240 }} /></div>;
  if (!s) return <div className="live-empty empty"><b>No session yet.</b> When a coder or reviewer starts, its working copy opens here.</div>;
  const addSet = new Set(file?.added || []);
  const lines = file?.text != null ? file.text.split(/\r?\n/) : [];
  return (
    <div className="ide">
      <div className="ide-bar">
        <span className={'dot ' + (s.active ? 'good live' : '')} /><b>{short(s.model)}</b>
        <span className="mute">{s.role || 'coder'} · {s.active ? 'working' : 'finished'}{s.repo ? <> on <span className="mono">{s.repo}</span></> : null}</span>
        <span className="mute">· {(d.work?.files || []).length} changed file(s){d.work?.commits?.length ? `, ${d.work.commits.length} commit(s)` : ''}</span>
        <span className="spacer" />
        <label className="chk"><input type="checkbox" checked={follow} onChange={e => setFollow(e.target.checked)} /> Follow the model</label>
      </div>
      <div className="ide-cols">
        <nav className="ide-explorer" aria-label="Files">
          <div className="ide-h">Changed</div>
          {(d.work?.files || []).length ? d.work.files.map(f => <button key={f.file} className={'ide-file' + (cur === f.file ? ' cur' : '')} onClick={() => { setFollow(false); open(f.file); }} title={f.file}>
            {f.untracked ? <FilePlus2 size={13} aria-hidden="true" /> : <Pencil size={13} aria-hidden="true" />}<span>{f.file}</span><span className="add">+{f.add}</span><span className="del">−{f.del}</span></button>)
            : <div className="mute ide-none">nothing yet</div>}
          <div className="ide-h">{tree?.root || 'Files'}</div>
          {tree?.files?.length ? <TreeNode node={buildTree(tree.files)} name="" depth={-1} cur={cur} open={f => { setFollow(false); open(f); }} changed={changed} /> : <div className="mute ide-none">no working copy</div>}
        </nav>
        <section className="ide-editor" aria-label="Editor">
          <div className="ide-tabs" role="tablist">{tabs.map(t => <div key={t} role="tab" aria-selected={t === cur} className={'ide-tab' + (t === cur ? ' cur' : '') + (changed[t] ? ' chg' : '')}>
            <button onClick={() => { setFollow(false); setCur(t); }}>{t.split('/').pop()}</button><button className="x" aria-label={'Close ' + t} onClick={() => closeTab(t)}><X size={12} /></button></div>)}</div>
          {!cur ? <div className="empty ide-none">Pick a file on the left. With “Follow the model” on, the file it is working on opens by itself.</div>
            : file?.error ? <div className="empty ide-none">{cur}: {file.error}</div>
              : <div className="ide-code mono" ref={edRef} tabIndex={0}>{lines.map((l, i) => <div key={i} data-ln={i + 1} className={'cl' + (addSet.has(i + 1) ? ' add' : '') + (file.removedAt?.[i + 1] ? ' remb' : '')}
                title={file.removedAt?.[i + 1] ? `${file.removedAt[i + 1]} line(s) removed above` : undefined}><span className="ln">{i + 1}</span><span className="tx">{l || ' '}</span></div>)}</div>}
          <div className="ide-status mono">{cur ? <>{cur} · {lines.length} lines{file?.added?.length ? ` · ${file.added.length} changed` : ''}{file?.mtime ? ` · saved ${hms(file.mtime)}` : ''}</> : ' '}</div>
        </section>
        <aside className="ide-agent" ref={ref} onScroll={onScroll} aria-label="Model steps">
          {steps.length ? steps.map((x, i) => <Step key={i} s={x} />) : <div className="empty">Waiting for the first step…</div>}
          {d.result && <div className={'lstep final ' + (d.result.ok ? 'ok' : 'bad')}>{d.result.ok ? <CircleCheck size={14} /> : <CircleX size={14} />}<div><div className="who">{d.result.ok ? 'Finished' : 'Stopped'}</div>{d.result.text && <p>{d.result.text}</p>}</div></div>}
        </aside>
      </div>
    </div>
  );
}
