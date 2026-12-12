// Run from frontend after npm run build. Each invocation gets a clean browser profile.
import { createServer } from 'node:http';
import { readFile } from 'node:fs/promises';
import { chromium } from 'playwright';
import { createWav } from './wav-fixture.mjs';

const total = 1000;
const track = { id: '1', artist: 'Artist', title: 'Online track', downloaded: true, duration: 1 };
let assetBytes = 0;
const server = createServer(async (req, res) => {
  const path = new URL(req.url, 'http://localhost').pathname;
  if (path.startsWith('/api/') || path.endsWith('.json')) {
    res.setHeader('content-type', 'application/json');
    const data =
      path === '/api/tracks/snapshot'
        ? { items: [track], total: 1 }
        : path === '/api/status'
          ? { connected: true, total_tracks: 1, profile_url: 'https://soundcloud.com/test' }
          : {};
    return res.end(JSON.stringify(data));
  }
  try {
    const bytes = await readFile(
      new URL('../dist' + (path === '/' ? '/index.html' : path), import.meta.url),
    );
    if (path.startsWith('/assets/')) {
      assetBytes += bytes.length;
      // Model a link delivering each asset at 4 Mbit/s. HTML and API use loopback.
      await new Promise((resolve) => setTimeout(resolve, bytes.length / 500));
    }
    res.setHeader(
      'content-type',
      path.endsWith('.js') ? 'text/javascript' : path.endsWith('.css') ? 'text/css' : 'text/html',
    );
    res.end(bytes);
  } catch {
    res.writeHead(404).end();
  }
});
await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
let browser;
try {
  browser = await chromium.launch({ executablePath: process.env.CHROMIUM_PATH });
  const context = await browser.newContext();
  await context.addInitScript(() => {
    window.firstTrackPaint = new Promise((resolve) => {
      const observer = new MutationObserver(() => {
        const button = document.querySelector('.track-main');
        if (!button?.getBoundingClientRect().height) return;
        const label = button.getAttribute('aria-label');
        observer.disconnect();
        requestAnimationFrame(() =>
          requestAnimationFrame(() => resolve({ label, ms: performance.now() })),
        );
      });
      observer.observe(document, { childList: true, subtree: true });
    });
  });
  const page = await context.newPage();
  const origin = 'http://127.0.0.1:' + server.address().port;
  await page.goto(origin);
  await page.waitForFunction(() => navigator.serviceWorker.controller);
  async function measure(title) {
    const ms = [];
    const startBytes = assetBytes;
    for (let i = 0; i < 9; i++) {
      await page.goto('about:blank');
      await page.goto(origin, { waitUntil: 'commit' });
      await page
        .getByRole('button', { name: 'Слушать: ' + title, exact: true })
        .first()
        .waitFor();
      const paint = await page.evaluate(() => window.firstTrackPaint);
      if (paint.label !== 'Слушать: ' + title)
        throw Error('Unexpected first track: ' + paint.label);
      ms.push(Number(paint.ms.toFixed(2)));
    }
    return {
      ms,
      p50_ms: ms.toSorted((a, b) => a - b)[4],
      network_asset_bytes: assetBytes - startBytes,
    };
  }
  const online = await measure(track.title);
  await page.evaluate(
    async ({ total, wav }) => {
      const cache = await caches.open('lostcloud-media-v1');
      const db = await new Promise((resolve, reject) => {
        const req = indexedDB.open('lostcloud-offline', 1);
        req.onsuccess = () => resolve(req.result);
        req.onerror = () => reject(req.error);
      });
      const blob = new Blob([new Uint8Array(wav)], { type: 'audio/wav' });
      for (let i = 1; i <= total; i++) await cache.put('/api/audio/' + i, new Response(blob));
      await new Promise((resolve, reject) => {
        const tx = db.transaction('tracks', 'readwrite');
        for (let i = 1; i <= total; i++)
          tx.objectStore('tracks').put({
            id: String(i),
            title: 'Offline track',
            artist: 'Artist',
            duration: 1,
            downloaded: true,
          });
        tx.oncomplete = resolve;
        tx.onerror = () => reject(tx.error);
      });
      db.close();
    },
    { total, wav: Array.from(createWav(8000, 1, 440)) },
  );
  await page
    .locator('.sidebar')
    .getByRole('button', { name: /На устройстве/ })
    .click();
  await page.waitForTimeout(1000);
  await context.setOffline(true);
  const offline = await measure('Offline track');
  console.log(JSON.stringify({ chromium: browser.version(), total, online, offline }, null, 2));
} finally {
  await browser?.close();
  server.close();
}
