// Run after `npm run build`: node scripts/offline-smoke.mjs
// Requires Playwright and a Chromium executable in the execution environment.
import { createWav } from './wav-fixture.mjs';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { readFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import path from 'node:path';
import { chromium } from 'playwright';

const dist = fileURLToPath(new URL('../dist/', import.meta.url));
const image = Buffer.from(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=',
  'base64',
);
const wav = createWav(8000, 4, 440);

const track = {
  id: 'test',
  title: 'Offline smoke track',
  artist: 'Test artist',
  duration: 4,
  artwork_url: '/api/artwork/test',
  downloaded: true,
  downloaded_at: null,
  permalink_url: null,
};
const types = {
  '.html': 'text/html',
  '.js': 'text/javascript',
  '.css': 'text/css',
  '.svg': 'image/svg+xml',
  '.png': 'image/png',
};
let release = 'old';
const server = createServer(async (req, res) => {
  const url = new URL(req.url, 'http://localhost');
  const json = (value) => {
    res.writeHead(200, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify(value));
  };
  if (url.pathname === '/api/status')
    return json({ profile_url: 'https://soundcloud.com/test', total_tracks: 1, connected: true });
  if (url.pathname === '/api/tracks') return json({ items: [track], total: 1 });
  if (url.pathname === '/api/audio/test') {
    res.writeHead(200, { 'Content-Type': 'audio/wav', 'Content-Length': wav.length });
    return res.end(wav);
  }
  if (url.pathname === '/api/artwork/test') {
    res.writeHead(200, { 'Content-Type': 'image/png' });
    return res.end(image);
  }
  if (url.pathname.startsWith('/api/')) {
    res.writeHead(404);
    return res.end();
  }
  const relative = url.pathname === '/' ? 'index.html' : url.pathname.slice(1);
  const target = path.resolve(dist, relative);
  if (!target.startsWith(path.resolve(dist) + path.sep)) {
    res.writeHead(403);
    return res.end();
  }
  try {
    let data = await readFile(target);
    const headers = { 'Content-Type': types[path.extname(target)] || 'application/octet-stream' };
    if (relative === 'index.html') {
      // Simulate an HTML response still fresh in the browser's HTTP cache.
      headers['Cache-Control'] = 'max-age=3600';
      data = data
        .toString()
        .replace('<html lang="ru">', `<html lang="ru" data-release="${release}">`);
    }
    res.writeHead(200, headers);
    res.end(data);
  } catch {
    res.writeHead(404);
    res.end();
  }
});

await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
let browser;
try {
  const executablePath = process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE_PATH || undefined;
  browser = await chromium.launch({
    headless: true,
    executablePath,
    args: ['--autoplay-policy=no-user-gesture-required'],
  });
  const context = await browser.newContext();
  const page = await context.newPage();
  page.on('pageerror', (error) => console.error('Page error:', error));
  const origin = `http://127.0.0.1:${server.address().port}`;
  await page.goto(origin, { waitUntil: 'networkidle' });
  await page.waitForFunction(() => navigator.serviceWorker.controller !== null);
  assert.equal(await page.locator('html').getAttribute('data-release'), 'old');
  release = 'new';
  await page.goto('about:blank');
  await page.goto(origin, { waitUntil: 'domcontentloaded' });
  assert.equal(await page.locator('html').getAttribute('data-release'), 'new');
  await page
    .getByRole('button', {
      name: 'Offline smoke track скачан на сервер. Сохранить на это устройство',
    })
    .click();
  await page.getByRole('button', { name: 'Удалить Offline smoke track с устройства' }).waitFor();

  await context.setOffline(true);
  await page.reload({ waitUntil: 'domcontentloaded' });
  assert.equal(await page.locator('html').getAttribute('data-release'), 'new');
  await page
    .locator('.sidebar')
    .getByRole('button', { name: /На устройстве/ })
    .click();
  await page.getByRole('button', { name: /Слушать: Offline smoke track/ }).waitFor();
  const results = await page.evaluate(async () => {
    async function get(range) {
      const response = await fetch('/api/audio/test', { headers: { Range: range } });
      return {
        status: response.status,
        range: response.headers.get('Content-Range'),
        bytes: Array.from(new Uint8Array(await response.arrayBuffer())),
      };
    }
    const cover = await fetch('/api/artwork/test');
    return {
      part: await get('bytes=10-19'),
      suffix: await get('bytes=-5'),
      invalid: await get('bytes=999999-'),
      cover: cover.status,
    };
  });
  assert.equal(results.part.status, 206);
  assert.equal(results.part.range, `bytes 10-19/${wav.length}`);
  assert.deepEqual(results.part.bytes, [...wav.subarray(10, 20)]);
  assert.equal(results.suffix.status, 206);
  assert.equal(results.suffix.range, `bytes ${wav.length - 5}-${wav.length - 1}/${wav.length}`);
  assert.deepEqual(results.suffix.bytes, [...wav.subarray(-5)]);
  assert.equal(results.invalid.status, 416);
  assert.equal(results.invalid.range, `bytes */${wav.length}`);
  assert.equal(results.cover, 200);

  await page.getByRole('button', { name: /Слушать: Offline smoke track/ }).click();
  await page.waitForFunction(() => {
    const audio = document.querySelector('audio');
    return audio && !audio.paused && audio.currentTime > 0.1;
  });
  await page.evaluate(() => {
    document.querySelector('audio').currentTime = 2;
  });
  await page.waitForFunction(() => document.querySelector('audio').currentTime >= 2);
  await page.getByRole('button', { name: 'Удалить Offline smoke track с устройства' }).click();
  await page.getByText('Здесь пока пусто').waitFor();
  console.log(
    'PASS: online shell update, saved track, offline reload, cover, 206/416 ranges, playback, seeking, removal',
  );
} finally {
  if (browser) await browser.close();
  await new Promise((resolve) => server.close(resolve));
}
