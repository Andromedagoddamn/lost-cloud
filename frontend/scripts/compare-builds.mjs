// Compare an existing build with the current build using identical synthetic data.
// BASELINE_DIST=/absolute/path/to/baseline/dist npm run test:visual
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { mkdir, readFile } from 'node:fs/promises';
import { extname, resolve, sep } from 'node:path';
import { chromium } from 'playwright';
import { PNG } from 'pngjs';

if (!process.env.BASELINE_DIST)
  throw new Error('Set BASELINE_DIST to the baseline build directory.');
const tracks = Array.from({ length: 1000 }, (_, index) => ({
  id: String(index + 1),
  title: `Track ${index + 1}`,
  artist: 'Test artist',
  duration: 200,
  downloaded: true,
  artwork_url: null,
  availability: 'available',
  downloaded_at: null,
}));
async function serve(directory) {
  const root = resolve(directory);
  const server = createServer(async (req, res) => {
    const url = new URL(req.url, 'http://localhost');
    const json = (data) => {
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify(data));
    };
    if (url.pathname === '/api/status')
      return json({
        connected: true,
        profile_url: 'https://soundcloud.com/test',
        total_tracks: tracks.length,
        downloaded_tracks: tracks.length,
        sync_running: false,
        last_sync: null,
      });
    if (url.pathname === '/api/tracks/snapshot')
      return json({ items: tracks, total: tracks.length });
    if (url.pathname === '/api/tracks') {
      const offset = Number(url.searchParams.get('offset'));
      const limit = Number(url.searchParams.get('limit'));
      return json({ items: tracks.slice(offset, offset + limit), total: tracks.length });
    }
    if (url.pathname === '/current-download.json') return json({ id: null });
    if (url.pathname === '/likes-order.json') return json({ ids: tracks.map((track) => track.id) });
    if (url.pathname === '/api/sync/history') return json({ items: [] });
    const path = resolve(root, `.${url.pathname === '/' ? '/index.html' : url.pathname}`);
    if (!path.startsWith(root + sep)) {
      res.writeHead(403);
      return res.end();
    }
    try {
      const data = await readFile(path);
      res.writeHead(200, {
        'content-type':
          { '.html': 'text/html', '.js': 'text/javascript', '.css': 'text/css' }[extname(path)] ||
          'application/octet-stream',
      });
      res.end(data);
    } catch {
      res.writeHead(404);
      res.end();
    }
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  return { server, url: `http://127.0.0.1:${server.address().port}` };
}
const origins = await Promise.all([serve(process.env.BASELINE_DIST), serve('dist')]);
let browser;
try {
  browser = await chromium.launch({
    headless: true,
    ...(process.env.CHROMIUM_PATH ? { executablePath: process.env.CHROMIUM_PATH } : {}),
  });
  await mkdir('visual-check', { recursive: true });
  for (const width of [1440, 390]) {
    const images = [[], []];
    for (const [index, origin] of origins.entries()) {
      const context = await browser.newContext({
        viewport: { width, height: 900 },
        reducedMotion: 'reduce',
      });
      const page = await context.newPage();
      const errors = [];
      page.on('pageerror', (error) => errors.push(error.message));
      await page.goto(origin.url);
      await page.getByText('Track 1', { exact: true }).first().waitFor();
      await page.evaluate(() => document.fonts.ready);
      await page.addStyleTag({
        content:
          '*,*::before,*::after{animation:none!important;transition:none!important;caret-color:transparent!important}',
      });
      await page.waitForFunction((expected) => {
        const heading = document.querySelector('.heading p');
        const counter = heading?.querySelector('number-flow-react')?.getAttribute('data');
        if (counter) return JSON.parse(counter).value === expected;
        return heading?.textContent.replace(/\s/g, '').includes(String(expected));
      }, tracks.length);
      images[index].push(
        await page.screenshot({ path: `visual-check/${index ? 'after' : 'before'}-${width}.png` }),
      );
      await page
        .getByRole('button', { name: 'Эквалайзер', exact: true })
        .filter({ visible: true })
        .first()
        .click();
      await page.locator('#eq-title').waitFor();
      images[index].push(
        await page.screenshot({
          path: `visual-check/${index ? 'after' : 'before'}-equalizer-${width}.png`,
        }),
      );
      assert.deepEqual(errors, [], 'Browser errors during visual comparison');
      await context.close();
    }
    for (let scene = 0; scene < 2; scene++) {
      const before = PNG.sync.read(images[0][scene]);
      const after = PNG.sync.read(images[1][scene]);
      assert.equal(before.width, after.width);
      assert.equal(before.height, after.height);
      let changedPixels = 0;
      for (let pixel = 0; pixel < before.data.length; pixel += 4) {
        let delta = 0;
        for (let channel = 0; channel < 4; channel++) {
          delta = Math.max(
            delta,
            Math.abs(before.data[pixel + channel] - after.data[pixel + channel]),
          );
        }
        if (delta > 2) changedPixels++;
      }
      // Allow tiny glyph/border antialiasing differences, up to 0.01% of pixels.
      assert.ok(
        changedPixels <= before.width * before.height * 0.0001,
        `Visual difference: width=${width}, scene=${scene}, changedPixels=${changedPixels}`,
      );
    }
    console.log(`PASS: library and equalizer match at ${width}px (pixel tolerance 0.01%)`);
  }
} finally {
  await browser?.close();
  await Promise.all(origins.map(({ server }) => new Promise((resolve) => server.close(resolve))));
}
