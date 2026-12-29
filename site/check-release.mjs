import assert from 'node:assert/strict';
import worker from './worker.js';

const origin = 'https://shaodai.waytoagi.si';
const base = 'https://owenshen-aitool-assets.oss-cn-shanghai.aliyuncs.com/releases/shaodai/';
const url = origin + '/download';
const original = globalThis.fetch;
const warn = console.warn;
let current = { version: '1.2.3', build: 800, minimumSystem: '14.0', bytes: 128, sha256: 'a'.repeat(64), file: 'Shaodai-1.2.3-800.dmg' };
let length = current.bytes;
let fail = false;
try {
  console.warn = () => {};
  globalThis.fetch = async (target, init) => {
    assert.equal(init.redirect, 'manual');
    assert.equal(init.cache, 'no-store');
    if (fail) return Response.redirect('https://example.org/');
    if (target === base + 'latest.json') return Response.json(current);
    assert.equal(init.method, 'HEAD');
    assert.equal(target, base + current.file);
    return new Response(null, { headers: { 'Content-Length': String(length) } });
  };
  const click = (method = 'GET') => worker.fetch(new Request(url, { method }), {});
  const check = async (method) => {
    const r = await click(method);
    assert.equal(r.status, 307);
    assert.equal(r.headers.get('location'), base + current.file);
    assert.match(r.headers.get('cache-control'), /no-store/);
  };
  await check('GET');
  current = { ...current, version: '1.3.0', build: 801, file: 'Shaodai-1.3.0-801.dmg' };
  await check('HEAD');
  await check('GET');
  assert.equal((await click('POST')).status, 405);
  length++;
  assert.equal((await click()).status, 503);
  length--;
  fail = true;
  assert.equal((await click()).status, 503);
  fail = false;
  const good = current;
  for (const value of [{ file: '../asset.dmg' }, { version: '2.0.0' }, { sha256: 'wrong' }, { bytes: 0 }, { build: 1 }]) {
    current = { ...good, ...value };
    assert.equal((await click()).status, 503);
  }
  current = good;
  await check('GET');
} finally {
  globalThis.fetch = original;
  console.warn = warn;
}

if (process.argv.includes('--live')) {
  const get = async (target, method = 'GET') => fetch(target, {
    method, cache: 'no-store', redirect: 'manual', signal: AbortSignal.timeout(15000),
  });
  const data = await (await get(base + 'latest.json')).json();
  const page = await get(origin + '/');
  assert.equal(page.status, 200);
  const html = await page.text();
  assert.equal(html.split('href="/download"').length, 3);
  for (const text of [data.sha256, 'data-version>' + data.version + '<', (data.bytes / 1e6).toFixed(1) + ' MB'])
    assert(html.includes(text), text);
  for (const method of ['GET', 'HEAD']) {
    const r = await get(url, method);
    assert.equal(r.status, 307);
    assert.equal(r.headers.get('location'), base + data.file);
    assert.match(r.headers.get('cache-control'), /no-store/);
  }
  const head = await get(base + data.file, 'HEAD');
  assert.equal(head.status, 200);
  assert.equal(Number(head.headers.get('content-length')), data.bytes);
  const old = await get('https://shunshou.waytoagi.si/download');
  assert.equal(old.headers.get('location'), url);
  console.log(data.version, data.build, data.bytes);
}
console.log('shaodai 下载检查通过');
