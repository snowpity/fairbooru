// ExUnit writes the portal's exact files into an isolated build directory.
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

const root = 'https://dev.fairbooru.org/archive/api';
const asset = { id: 7, name: 'moon-poster', version: 2, download: '/archive/api/developer/assets/7/download?v=2' };
const credit = { artists: ['Sample artist'], sources: ['https://example.org/source'] };
const image = { id: 29, mime_type: 'image/webp', visibility: 'private', asset, credit };
const published = { ...asset, download: '/archive/api/v1/assets/7/download?v=2' };
const publicImage = { ...image, asset: published, visibility: 'public', format: 'webp' };
const file = () => new Response('sample artwork');
const json = async path => JSON.parse(await readFile(path, 'utf8'));

let run = 0;
async function build(filename, replies, ...args) {
  const requests = [];
  const output = [];
  process.argv.splice(2, Infinity, ...args);
  console.log = (...values) => output.push(...values);
  globalThis.fetch = async (url, options) => {
    const request = new Request(url, options);
    const auth = filename === 'publish.mts' ? null : 'Bearer fixture-key';
    assert.equal(request.headers.get('authorization'), auth);
    assert.equal(request.redirect, 'error');
    assert.equal(request.cache, 'no-store');
    requests.push(request.url);
    assert.ok(replies.length, 'Unexpected request');
    return replies.shift();
  };

  await import(`${pathToFileURL(resolve(filename))}?run=${++run}`);
  assert.equal(replies.length, 0);
  assert.ok(!output.join(' ').includes('fixture-key'));
  return { requests, dir: output[0] };
}

await assert.rejects(build('preview.mjs', []), /Set FAIRBOORU_API_KEY/);
process.env.FAIRBOORU_API_KEY = 'fixture-key';
for (const args of [[], ['2']]) {
  const { requests, dir } = await build('preview.mjs', [Response.json({ image }), file()], ...args);
  assert.deepEqual(requests, [
    `${root}/developer/assets/moon-poster${args.length ? '?v=2' : ''}`,
    `${root}/developer/assets/7/download?v=2`,
  ]);
  assert.equal(await readFile(join(dir, 'art.webp'), 'utf8'), 'sample artwork');
  assert.deepEqual(await json(join(dir, 'art.json')), { asset, credit });
}

for (const args of [[], ['2']]) {
  const site = await build('publish.mts', [Response.json({ image: publicImage }), file()], ...args);
  assert.deepEqual(site.requests, [
    `${root}/v1/assets/moon-poster${args.length ? '?v=2' : ''}`,
    `${root}/v1/assets/7/download?v=2`,
  ]);
}
assert.equal(await readFile('public/moon-poster.webp', 'utf8'), 'sample artwork');
assert.deepEqual(await json('public/moon-poster.json'), { asset: published, credit });

const legacy = { id: 1, mime_type: 'image/jpeg', download: '/archive/api/developer/images/1/download' };
const files = await build(
  'batch.mjs',
  [Response.json({ images: [image, legacy], total: 2 }), file(), file()],
  '--files',
);
assert.deepEqual(files.requests.slice(1), [
  `${root}/developer/assets/7/download?v=2`,
  `${root}/developer/images/1/download`,
]);
assert.equal(await readFile(join(files.dir, '29.webp'), 'utf8'), 'sample artwork');
assert.equal(await readFile(join(files.dir, '1.jpeg'), 'utf8'), 'sample artwork');
await assert.rejects(build('batch.mjs', [Response.json({ images: [image, image], total: 2 })]), /batch IDs/);
await assert.rejects(
  build('batch.mjs', [Response.json({ images: [image], total: 2 }), Response.json({ images: [legacy], total: 3 })]),
  /batch changed/,
);
const batch = await build('batch.mjs', [
  Response.json({ images: [image], total: 2 }),
  Response.json({ images: [legacy], total: 2 }),
]);
assert.deepEqual(
  batch.requests,
  [1, 2].map(page => `${root}/developer/images?q=site-2027&per_page=100&page=${page}`),
);
assert.deepEqual(await json(join(batch.dir, 'manifest.json')), [
  { imageId: 29, assetId: 7, name: 'moon-poster', version: 2, download: asset.download, credit },
  { imageId: 1, assetId: null, name: null, version: null, download: legacy.download, credit: null },
]);

for (const download of ['//example.org/file', 'https://dev.fairbooru.org.example.org/file', '/other/endpoint']) {
  const response = Response.json({ image: { ...image, asset: { ...asset, download } } });
  await assert.rejects(build('preview.mjs', [response]), /Unexpected Fairbooru URL/);
  const publicResponse = Response.json({ image: { ...publicImage, asset: { ...published, download } } });
  await assert.rejects(build('publish.mts', [publicResponse]), /Unexpected Fairbooru URL/);
}
for (const status of [401, 403, 404]) {
  await assert.rejects(build('preview.mjs', [new Response(null, { status })]), new RegExp(`HTTP ${status}`));
}
await assert.rejects(build('preview.mjs', [Response.json({ image }), new Response(null, { status: 503 })]), /HTTP 503/);
await assert.rejects(build('publish.mts', [new Response(null, { status: 404 })]), /HTTP 404/);
await assert.rejects(build('publish.mts', [Response.json({ image })]), /Expected published artwork/);
const svg = Response.json({ image: { ...publicImage, format: 'svg', mime_type: 'image/svg+xml' } });
await assert.rejects(build('publish.mts', [svg]), /Review this format/);
await assert.rejects(build('batch.mjs', [Response.json({ images: [], total: 1 })]), /Incomplete search/);
