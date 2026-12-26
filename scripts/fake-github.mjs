// GitHub's contents and trees API over local bare repos, for tests of the iPhone's sync: node fake-github.mjs <port> <folder>
// Serves <folder>/<owner>/<repo>.git. Every write is a real commit, so a Mac with that folder as its remote sees it.
import http from 'node:http';
import { execFileSync } from 'node:child_process';
const [port, root] = [Number(process.argv[2]), process.argv[3]];
const git = (repo, args, input) => execFileSync('git', ['-C', `${root}/${repo}.git`, ...args], { input, maxBuffer: 1 << 28, stdio: ['pipe', 'pipe', 'ignore'],
  env: { ...process.env, GIT_AUTHOR_NAME: 't', GIT_AUTHOR_EMAIL: 't@t', GIT_COMMITTER_NAME: 't', GIT_COMMITTER_EMAIL: 't@t', GIT_INDEX_FILE: `${process.env.TMPDIR || '/tmp'}/fake-github-${process.pid}.idx` } });
const sha = (repo, ref, p) => { try { return git(repo, ['rev-parse', '--verify', '-q', `${ref}:${p}`]).toString().trim(); } catch { return null; } };
http.createServer((q, r) => {
  let body = []; q.on('data', (d) => body.push(d)).on('end', () => {
    const send = (c, o, raw) => { r.writeHead(c, { 'content-type': raw ? 'application/octet-stream' : 'application/json' }); r.end(raw ? o : JSON.stringify(o)); };
    try {
      const u = new URL(q.url, 'http://x'), m = decodeURIComponent(u.pathname).match(/^\/repos\/([\w-]+\/[\w-]+)\/(contents\/(.*)|git\/trees\/(.*))$/);
      if (!m) return send(404, {});
      const [, repo, , p, spec] = m, ref = u.searchParams.get('ref') || 'main';
      if (spec) {
        let out; try { out = git(repo, ['ls-tree', '-r', spec]).toString(); } catch { return send(404, {}); }
        return send(200, { truncated: false, tree: out.split('\n').filter(Boolean).map((l) => { const [a, path] = l.split('\t'), [, type, s] = a.split(' '); return { path, type, sha: s }; }) });
      }
      const s = sha(repo, ref, p);
      if (q.method === 'GET') {
        if (!s) return send(404, {});
        if (git(repo, ['cat-file', '-t', s]).toString().trim() === 'tree') return send(200, []);
        return (q.headers.accept || '').includes('raw') ? send(200, git(repo, ['cat-file', 'blob', s]), true) : send(200, { sha: s });
      }
      const b = JSON.parse(Buffer.concat(body));
      if ((b.sha || null) !== s) return send(409, {});
      git(repo, ['read-tree', 'refs/heads/main']);
      if (q.method === 'PUT') git(repo, ['update-index', '--add', '--cacheinfo', `100644,${git(repo, ['hash-object', '-w', '--stdin'], Buffer.from(b.content, 'base64')).toString().trim()},${p}`]);
      else git(repo, ['update-index', '--force-remove', p]);
      const c = git(repo, ['commit-tree', git(repo, ['write-tree']).toString().trim(), '-p', 'refs/heads/main', '-m', b.message]).toString().trim();
      git(repo, ['update-ref', 'refs/heads/main', c]);
      send(200, {});
    } catch (e) { send(500, { message: String(e) }); }
  });
}).listen(port, '127.0.0.1');
