const base = 'https://owenshen-aitool-assets.oss-cn-shanghai.aliyuncs.com/releases/shaodai/';
const policy = 'no-store, no-transform';

async function read(url, method) {
  const r = await fetch(url, { method, cache: 'no-store', redirect: 'manual', signal: AbortSignal.timeout(5000) });
  if (r.status !== 200) throw new Error(method + ' HTTP ' + r.status);
  return r;
}

async function latest() {
  const r = await read(base + 'latest.json', 'GET');
  const { version, build, file, minimumSystem, sha256, bytes, notes } = await r.json();
  if (typeof version !== 'string' || !/^\d{1,5}\.\d{1,5}\.\d{1,5}$/.test(version)
      || !Number.isSafeInteger(build) || build < 24
      || file !== 'Shaodai-' + version + '-' + build + '.dmg'
      || typeof minimumSystem !== 'string' || !/^\d{2}(\.\d{1,2}){0,2}$/.test(minimumSystem)
      || typeof sha256 !== 'string' || !/^[a-f0-9]{64}$/.test(sha256)
      || !Number.isSafeInteger(bytes) || bytes <= 0) throw new Error('发布清单格式不符');
  return { version, url: base + file, sha256, bytes, notes, system: minimumSystem.replace(/\.0$/, ''),
    size: (bytes / 1e6).toFixed(1) + ' MB' };
}

export async function serve(request, assets, path) {
  if (path === '/download') {
    if (!['GET', 'HEAD'].includes(request.method)) return new Response(null, { status: 405, headers: { Allow: 'GET, HEAD' } });
    try {
      const release = await latest();
      const head = await read(release.url, 'HEAD');
      if (Number(head.headers.get('content-length')) !== release.bytes) throw new Error('安装包大小不符');
      return new Response(null, { status: 307, headers: { Location: release.url, 'Cache-Control': policy } });
    } catch (error) {
      console.warn('下载暂时不可用', error.message);
      return unavailable(request);
    }
  }
  if (!['/'].includes(path) || !['GET', 'HEAD'].includes(request.method)) return assets.fetch(request);
  const [template, release] = await Promise.all([
    assets.fetch(new Request(request.url)),
    latest().catch(error => { console.warn('清单暂时不可用', error.message); return null; }),
  ]);
  if (!template.ok) return template;
  const headers = new Headers(template.headers);
  for (const name of ['etag', 'last-modified', 'content-length', 'content-encoding']) headers.delete(name);
  headers.set('Cache-Control', policy);
  if (request.method === 'HEAD') return new Response(null, { headers });

  const page = new Response(template.body, { headers });
  if (!release) return page;
  const rewrite = new HTMLRewriter();
  for (const key of ['version', 'system', 'size', 'sha256']) {
    rewrite.on('[data-' + key + ']', { element(el) { el.setInnerContent(release[key]); } });
  }
  if (Array.isArray(release.notes) && release.notes.length && release.notes.every(note => typeof note === 'string')) {
    rewrite.on('[data-notes]', { element(el) {
      el.setInnerContent('');
      for (const note of release.notes) {
        el.append('<li>', { html: true });
        el.append(note);
        el.append('</li>', { html: true });
      }
    } });
  }
  return rewrite.transform(page);
}

function unavailable(request) {
  return new Response(request.method === 'HEAD' ? null : '暂时无法核对最新安装包，请稍后刷新重试。', {
    status: 503, headers: { 'Cache-Control': policy, 'Retry-After': '30', 'Content-Type': 'text/plain; charset=utf-8' },
  });
}
