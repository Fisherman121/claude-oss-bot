// PreToolUse guard for the bot's headless Claude sessions (review, follow-up, merge).
// The --allowedTools / --disallowedTools lists match command prefixes only, so
// `gh api repos/x/y/issues/1/comments -f body=...` or `git remote add x <url>; git push x`
// slip past them. This hook reads the whole command and refuses those shapes.
// Exit code 2 blocks the tool call and shows stderr to the model.
'use strict';
const prefix = process.env.BOT_BRANCH_PREFIX || 'claude-bot/';
let raw = '';
process.stdin.on('data', (c) => { raw += c; });
process.stdin.on('end', () => {
  let input;
  try { input = JSON.parse(raw); } catch { process.exit(0); }
  const why = check(input.tool_name || '', input.tool_input || {});
  if (why) { process.stderr.write(`Blocked by the bot's guard: ${why}`); process.exit(2); }
  process.exit(0);
});

function check(tool, ti) {
  // the bot's own secrets are never read or written by a session
  if (/gemini\.key|ntfy\.topic/i.test(JSON.stringify(ti))) return 'the bot\'s key files are off limits.';
  if (tool !== 'Bash') return '';
  const cmd = String(ti.command || '');
  for (const seg of cmd.split(/&&|\|\||[;|\n]/)) {
    const w = seg.trim().split(/\s+/).filter(Boolean).map((x) => x.replace(/^["']|["']$/g, ''));
    const why = checkSegment(w);
    if (why) return why;
  }
  return '';
}

function checkSegment(w) {
  if (!w.length) return '';
  const exe = w[0].replace(/\.exe$/i, '').split(/[\\/]/).pop().toLowerCase();
  if (exe === 'gh') {
    const sub = w[1] || '';
    if (sub === 'api') {
      const bad = w.find((a) => /^(-f|-F|--field|--raw-field|--input)$/.test(a) || /^(-f|-F)\S/.test(a) || /^--(field|raw-field|input)=/.test(a));
      if (bad) return 'gh api may only read (no -f/-F/--field/--input).';
      const i = w.findIndex((a) => a === '-X' || a === '--method' || /^(-X|--method=)\S/.test(a));
      if (i >= 0) {
        const m = (w[i].replace(/^(-X|--method=)/, '') || w[i + 1] || '').toUpperCase();
        if (m !== 'GET') return 'gh api may only read (GET).';
      }
      return '';
    }
    const blocked = { repo: ['create', 'delete', 'edit', 'archive', 'rename', 'sync', 'deploy-key'], gist: '*', workflow: '*', secret: '*',
      variable: '*', 'ssh-key': '*', 'gpg-key': '*', auth: '*', release: '*', label: '*', ruleset: '*', cache: '*', run: ['rerun', 'cancel', 'delete'],
      pr: ['create', 'merge', 'close', 'comment', 'review', 'edit', 'ready', 'reopen', 'lock'], issue: ['create', 'comment', 'close', 'edit', 'delete', 'lock', 'transfer', 'pin'] };
    const b = blocked[sub];
    if (b === '*' || (Array.isArray(b) && b.includes(w[2] || ''))) return `gh ${sub} ${w[2] || ''} is not allowed here.`;
    return '';
  }
  if (exe === 'git') {
    let i = 1;
    while (i < w.length && w[i].startsWith('-')) i += (w[i] === '-C' || w[i] === '-c') ? 2 : 1;
    const sub = w[i] || '';
    const rest = w.slice(i + 1);
    if (sub === 'config' && rest.some((a) => /credential|url\.|remote\.|pushurl/i.test(a))) return 'git config of remotes/credentials is not allowed.';
    if (sub === 'remote') {
      if (/^(set-url|rename)$/.test(rest[0] || '')) return 'git remote set-url/rename is not allowed.';
      if (rest[0] === 'add' && rest.some((a) => /claude-oss-bot/i.test(a))) return 'that remote is the bot\'s own repository.';
      return '';
    }
    if (sub === 'push') {
      const args = rest.filter((a) => !/^(-u|--set-upstream|-q|--quiet|-v|--verbose|--no-verify)$/.test(a));
      if (args.some((a) => a.startsWith('-'))) return 'git push takes no options here (no force, delete, mirror, tags).';
      if (args[0] !== 'fork') return 'push only to the remote named fork.';
      if (args.length !== 2 || args[1].includes(':') || args[1].startsWith('+') || !args[1].startsWith(prefix)) return `push exactly one branch named ${prefix}...`;
    }
  }
  return '';
}
