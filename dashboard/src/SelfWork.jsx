import { useEffect, useState } from 'react';
import { Hammer, Play, GitMerge, Plus, ExternalLink } from 'lucide-react';

const post = b => fetch('/api/self', { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(b) }).then(r => r.json());
const STATE = { queued: 'queued', coding: 'coding', checking: 'running checks', reviewing: 'Helium reviewing', fixing: 'fixing after review', done: 'done', failed: 'failed', skipped: 'skipped', merged: 'merged', held: 'held' };
const tone = s => ({ done: 'good', merged: 'good', failed: 'bad', held: 'warn', skipped: 'warn' })[s] || 'info';

export function SelfWork({ onIde }) {
  const [d, setD] = useState(null), [msg, setMsg] = useState(''), [title, setTitle] = useState(''), [busy, setBusy] = useState(false);
  const load = () => fetch('/api/self').then(r => r.json()).then(setD).catch(() => { });
  useEffect(() => { load(); const i = setInterval(load, 4000); return () => clearInterval(i); }, []);
  const st = d?.status, running = st?.active && Date.now() - Date.parse(st.updated || 0) < 3 * 3600e3;
  const act = async b => { setBusy(true); const r = await post(b).catch(() => ({ error: 'request failed' })); setBusy(false); setMsg(r.error || (b.action === 'add' ? 'Added to the backlog.' : 'Started.')); if (b.action === 'add' && !r.error) setTitle(''); load(); };
  const labels = p => (p.labels || []).map(l => l.name);
  return (
    <section className="panel span-12 self" aria-labelledby="self-h">
      <h2 id="self-h"><Hammer size={16} aria-hidden="true" /> Self-work <span className="meta">the free coders improve this bot</span>
        <span className="right">
        <button className="btn" onClick={onIde}>Open IDE view</button>
        <button className="btn primary" disabled={busy || running} onClick={() => act({ action: 'start' })}><Play size={14} aria-hidden="true" />{running ? 'Running…' : 'Work on the bot'}</button>
        <button className="btn" disabled={busy || running} onClick={() => act({ action: 'morning' })} title="Claude reviews the Helium-approved PRs and merges the good ones (runs daily at 08:30)"><GitMerge size={14} aria-hidden="true" />Merge pass now</button>
        </span></h2>
      <p className="mute small">Helium codes each backlog issue in its own copy of the project, the bot runs the tests, opens a PR and Helium reviews it. Nothing merges until Claude’s short pass at 08:30.</p>
      {st && <div className="self-status"><b>{running ? 'Now:' : 'Last run:'}</b> {st.phase}{!running && st.updated ? <span className="mute"> · {new Date(st.updated).toLocaleString('en-GB', { timeZone: 'Asia/Kolkata', dateStyle: 'medium', timeStyle: 'short' })}</span> : null}{st.error && <span className="badge bad" style={{ marginLeft: 8 }}>{st.error}</span>}</div>}
      {st?.tasks?.length > 0 && <table><thead><tr><th>Issue</th><th>Coder</th><th>State</th><th>Checks</th><th>Review</th><th>PR</th></tr></thead><tbody>
        {st.tasks.map(t => <tr key={t.issue}><td>#{t.issue} {t.title}{t.dummy ? <span className="badge" style={{ marginLeft: 6 }}>trial</span> : null}</td><td className="mono small">{String(t.coder || '').replace(/^agy:/, '')}</td>
          <td><span className={'badge ' + tone(t.state)}>{STATE[t.state] || t.state}</span>{t.note ? <div className="reason">{t.note}</div> : null}</td>
          <td>{t.checks ? <span className={'badge ' + (t.checks === 'pass' ? 'good' : 'bad')}>{t.checks}</span> : '–'}</td>
          <td>{t.verdict ? <span className={'badge ' + (t.verdict === 'approve' ? 'good' : 'warn')}>{t.verdict === 'approve' ? 'approved' : t.verdict === 'changes' ? 'changes asked' : 'no verdict'}</span> : '–'}{t.protected ? <div className="reason">{t.protected}</div> : null}</td>
          <td>{t.pr ? <a href={t.pr} target="_blank" rel="noreferrer">#{t.pr.split('/').pop()} <ExternalLink size={12} aria-hidden="true" /></a> : '–'}</td></tr>)}
      </tbody></table>}
      <div className="self-cols">
        <div>
          <h3>Backlog ({d?.backlog?.length ?? '…'})</h3>
          <ul className="self-list">{(d?.backlog || []).map(i => <li key={i.number}><a href={i.url} target="_blank" rel="noreferrer">#{i.number}</a> {i.title}{labels(i).includes('dummy') ? <span className="badge" style={{ marginLeft: 6 }}>trial</span> : null}{labels(i).includes('coder:local') ? <span className="badge info" style={{ marginLeft: 6 }}>local model</span> : null}</li>)}</ul>
          <form className="self-add" onSubmit={e => { e.preventDefault(); act({ action: 'add', title }); }}>
            <input value={title} onChange={e => setTitle(e.target.value)} placeholder="Add a task, e.g. “show quota reset time in the header”" aria-label="New backlog task" />
            <button className="btn" disabled={busy || title.trim().length < 4}><Plus size={14} aria-hidden="true" />Add</button>
          </form>
        </div>
        <div>
          <h3>Recent self-work PRs</h3>
          <ul className="self-list">{(d?.prs || []).map(p => { const l = labels(p); return <li key={p.number}><a href={p.url} target="_blank" rel="noreferrer">#{p.number}</a> {p.title}
            <span className={'badge ' + (p.state === 'MERGED' ? 'good' : p.state === 'CLOSED' ? 'bad' : 'info')} style={{ marginLeft: 6 }}>{p.state.toLowerCase()}</span>
            {l.includes('helium-approved') && <span className="badge good" style={{ marginLeft: 4 }}>Helium ok</span>}{l.includes('helium-changes') && <span className="badge warn" style={{ marginLeft: 4 }}>Helium: changes</span>}
            {l.includes('needs-claude') && <span className="badge warn" style={{ marginLeft: 4 }}>protected</span>}{l.includes('claude-held') && <span className="badge bad" style={{ marginLeft: 4 }}>held</span>}{l.includes('dummy') && <span className="badge" style={{ marginLeft: 4 }}>trial</span>}</li>; })}</ul>
        </div>
      </div>
      {msg && <p className="mute small" role="status">{msg}</p>}
    </section>
  );
}
