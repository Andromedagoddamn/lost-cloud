// Run after `npm run build`: node scripts/offline-smoke.mjs
// Requires Playwright and a Chromium executable in the execution environment.
import { createWav } from './wav-fixture.mjs';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { readFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import path from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { chromium } from 'playwright';

const dist = fileURLToPath(new URL('../dist/', import.meta.url));
const image = Buffer.from(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=',
  'base64',
);
const wav = createWav(8000, 4, 440);

const benchmark = process.argv.includes('--benchmark-save');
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
  if (url.pathname === '/api/tracks/snapshot') return json({ items: [track], total: 1 });
  if (url.pathname === '/api/audio/test') {
    res.writeHead(200, { 'Content-Type': 'audio/wav', 'Content-Length': wav.length });
    if (benchmark) {
      res.flushHeaders();
      await delay(150);
    }
    return res.end(wav);
  }
  if (url.pathname === '/api/artwork/test') {
    if (benchmark) await delay(100);
    res.writeHead(200, { 'Content-Type': 'image/png', 'Cache-Control': 'no-store' });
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

async function benchmarkSave(browser) {
  const samples = [];
  let cold = 0;
  for (let i = 0; i < 9; i++) {
    const context = await browser.newContext();
    const page = await context.newPage();
    await page.goto(`http://127.0.0.1:${server.address().port}`, { waitUntil: 'networkidle' });
    await page.waitForFunction(() => navigator.serviceWorker.controller);
    const artworkCached = await page.evaluate(async () =>
      Boolean(await caches.match('/api/artwork/test')),
    );
    if (!artworkCached) cold++;
    const button = page.getByRole('button', {
      name: 'Offline smoke track скачан на Honor. Сохранить на это устройство',
    });
    await button.evaluate((node) =>
      node.addEventListener(
        'click',
        () => {
          window.saveStart = performance.now();
        },
        { once: true },
      ),
    );
    await button.click();
    const ready = await page.waitForFunction(() => {
      if (document.querySelector('[aria-label="Удалить Offline smoke track с устройства"]'))
        return performance.now() - window.saveStart;
    });
    samples.push(await ready.jsonValue());
    await context.setOffline(true);
    const bytes = await page.evaluate(async () => {
      const get = async (path) =>
        Array.from(new Uint8Array(await (await fetch(path)).arrayBuffer()));
      return { audio: await get('/api/audio/test'), artwork: await get('/api/artwork/test') };
    });
    assert.deepEqual(Buffer.from(bytes.audio), wav);
    assert.deepEqual(Buffer.from(bytes.artwork), image);
    await context.close();
  }
  console.log(
    JSON.stringify(
      {
        chromium: browser.version(),
        audio_body_delay_ms: 150,
        artwork_delay_ms: 100,
        cold_artwork: cold,
        ms: samples,
        p50_ms: samples.toSorted((a, b) => a - b)[4],
      },
      null,
      2,
    ),
  );
}

async function checkOffline(browser) {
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
      name: 'Offline smoke track скачан на Honor. Сохранить на это устройство',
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
  await context.setOffline(false);
  await page.reload();
  await page
    .locator('.sidebar')
    .getByRole('button', { name: /Все Likes/ })
    .click();
  const save = page.getByRole('button', {
    name: 'Offline smoke track скачан на Honor. Сохранить на это устройство',
  });
  for (const failPath of ['/api/audio/test', '/api/artwork/test']) {
    await page.evaluate((path) => {
      const put = Cache.prototype.put;
      Cache.prototype.put = async function (request, response) {
        const url = new URL(request instanceof Request ? request.url : request, location.href);
        if (url.pathname !== path) return put.call(this, request, response);
        Cache.prototype.put = put;
        throw new DOMException('Test quota exhausted', 'QuotaExceededError');
      };
    }, failPath);
    await save.click();
    await page.getByText(/недостаточно места/).waitFor();
    assert.deepEqual(
      await page.evaluate(async () =>
        (await (await caches.open('lostcloud-media-v1')).keys()).map((key) => key.url),
      ),
      [],
    );
    await save.click();
    const remove = page.getByRole('button', { name: 'Удалить Offline smoke track с устройства' });
    await remove.click();
    await save.waitFor();
  }
  console.log(
    'PASS: online shell update, saved track, offline reload, cover, 206/416 ranges, playback, seeking, removal',
  );
}

await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
let browser;
try {
  const executablePath = process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE_PATH || undefined;
  browser = await chromium.launch({
    headless: true,
    executablePath,
    args: ['--autoplay-policy=no-user-gesture-required'],
  });
  if (benchmark) await benchmarkSave(browser);
  else await checkOffline(browser);
} finally {
  if (browser) await browser.close();
  await new Promise((resolve) => server.close(resolve));
}
