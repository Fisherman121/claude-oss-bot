import { useEffect, useMemo, useState } from 'react';
import { ExternalLink, CircleCheck, CircleX } from 'lucide-react';

const tone = s => ({ merged: 'good', approved: 'good', open: 'info', opened: 'info', closed: 'bad', failed: 'bad', declined: 'warn' })[s] || '';

function DiffView({ diff }) {
  const chunks = useMemo(() => (diff || '').split(/(?=^diff --git )/m).filter(Boolean).map(c => ({ file: (c.match(/^diff --git a\/(.+?) b\//) || [])[1] || 'diff', body: c })), [diff]);
  if (!chunks.length) return <div className="empty">No diff recorded for this fix.</div>;
  return (
    <div className="diff mono">
      {chunks.map((c, ci) => (
        <div key={ci} className="dfile">
          <div className="dhead">{c.file}</div>
          {c.body.split('\n').filter(l => !/^(diff --git|index |--- |\+\+\+ |new file)/.test(l)).map((l, i) => (
            <div key={i} className={'dl ' + (l.startsWith('@@') ? 'hunk' : l[0] === '+' ? 'ins' : l[0] === '-' ? 'rem' : '')}>{l || ' '}</div>
          ))}
        </div>
      ))}
    </div>
  );
}

export function Inspector({ url, runId }) {
  const [d, setD] = useState(null);
  const [err, setErr] = useState(null);
  useEffect(() => {
    let alive = true;
    setD(null); setErr(null);
    const q = '/api/inspect?url=' + encodeURIComponent(url) + (runId ? '&run=' + encodeURIComponent(runId) : '');
    fetch(q).then(async r => { const j = await r.json(); if (!r.ok) throw new Error(j.error || 'request failed'); return j; })
      .then(j => alive && setD(j)).catch(e => alive && setErr(String(e.message || e)));
    return () => { alive = false; };
  }, [url, runId]);
  if (err) return <div className="insp"><div className="empty"><b>Could not load run details.</b> {err}</div></div>;
  if (!d) return <div className="insp"><div className="skeleton" style={{ height: 18, width: '50%', marginBottom: 10 }} /><div className="skeleton" style={{ height: 120 }} /></div>;
  return (
    <div className="insp">
      <div className="insp-head">
        <span className={'badge ' + tone(d.status)}>{d.status}</span>
        <b className="mono">{d.repo}{d.issue > 0 ? ` #${d.issue}` : ''}</b>
        {d.model && <span className="mute mono small">{d.model.replace(/^agy:/, '')}</span>}
        {d.runId && <span className="mute mono small">run {d.runId}</span>}
        <span className="spacer" />
        {d.issueUrl && <a className="insp-link" href={d.issueUrl} target="_blank" rel="noreferrer">Issue <ExternalLink size={12} aria-hidden="true" /></a>}
        {d.prUrl && <a className="insp-link" href={d.prUrl} target="_blank" rel="noreferrer">PR <ExternalLink size={12} aria-hidden="true" /></a>}
      </div>
      {d.title && <div className="insp-title">{d.title}</div>}
      <div className="insp-sec">
        <h3>Tests</h3>
        <div className="insp-test">
          {d.testsPassed === true ? <span className="badge good"><CircleCheck size={12} aria-hidden="true" />passed</span>
            : d.testsPassed === false ? <span className="badge bad"><CircleX size={12} aria-hidden="true" />failed</span>
              : <span className="badge">unknown</span>}
          {d.testsRun ? <code className="mono">{d.testsRun}</code> : <span className="mute">No test command recorded.</span>}
        </div>
      </div>
      {(d.reviewReason || d.reviewSummary || d.summary) && (
        <div className="insp-sec">
          <h3>Claude review</h3>
          {d.reviewReason && <p className="insp-text">{d.reviewReason}</p>}
          {d.reviewSummary && <pre className="out">{d.reviewSummary}</pre>}
          {!d.reviewReason && !d.reviewSummary && d.summary && <p className="insp-text mute">{d.summary}</p>}
        </div>
      )}
      <div className="insp-sec">
        <h3>Diff {d.diffSource && <span className="meta mono">{d.diffSource}</span>}</h3>
        <DiffView diff={d.diff} />
      </div>
    </div>
  );
}
