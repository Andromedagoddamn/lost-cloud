// Run from frontend after npm run build.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { mkdtemp, readFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as delay } from 'node:timers/promises';
import { chromium } from 'playwright';

const fullHistory = process.argv.includes('--history-full');
const history = fullHistory || process.argv.includes('--history');
const firstOpen = process.argv.includes('--first-open');
const root = await mkdtemp(join(tmpdir(), 'lostcloud-switch-'));
const server = spawn('.venv/bin/python', ['benchmarks/switch_server.py'], {
  cwd: '..',
  env: {
    ...process.env,
    LOSTCLOUD_DATA: root,
    PYTHONPATH: '.',
    LOSTCLOUD_BENCH_HISTORY: fullHistory ? 'full' : history ? 'empty' : '',
    LOSTCLOUD_BENCH_FIRST_OPEN: firstOpen ? '1' : '',
  },
  stdio: ['ignore', 'pipe', 'inherit'],
});
const stopped = once(server, 'exit');
let browser;
try {
  const [port] = await Promise.race([
    once(createInterface({ input: server.stdout }), 'line'),
    stopped.then(() => {
      throw Error('Server exited');
    }),
  ]);
  const origin = 'http://127.0.0.1:' + port;
  browser = await chromium.launch({ executablePath: process.env.CHROMIUM_PATH });
  const submit = process.argv.includes('--submit');
  const covers = process.argv.includes('--covers');
  const cold = process.argv.includes('--cold');
  const sync = process.argv.includes('--sync');
  const samples = [];
  const confirmation = [];
  const assetBytes = [];
  for (let i = 1; i <= 9; i++) {
    const page = await browser.newPage({ viewport: { width: 1440, height: 1100 } });
    if (firstOpen) {
      const session = await page.context().newCDPSession(page);
      await session.send('Network.enable');
      await session.send('Network.emulateNetworkConditions', {
        offline: false,
        latency: 40,
        downloadThroughput: 500000,
        uploadThroughput: 500000,
      });
      await page.goto(origin, { waitUntil: 'commit' });
      const ready = await page.waitForFunction(() => {
        if (document.querySelector('.track-main .track-text strong')?.textContent === 'First track')
          return new Promise((resolve) => requestAnimationFrame(() => resolve(performance.now())));
      });
      samples.push(await ready.jsonValue());
      const transferred = await page.evaluate(() =>
        performance
          .getEntriesByType('resource')
          .filter((entry) => entry.initiatorType === 'link' || entry.initiatorType === 'script')
          .filter((entry) => new URL(entry.name).pathname.startsWith('/assets/'))
          .reduce((sum, entry) => sum + entry.encodedBodySize, 0),
      );
      assert.ok(transferred > 0);
      assetBytes.push(transferred);
      await page.close();
      continue;
    }
    await page.goto(origin);
    if (history) {
      if (fullHistory) {
        const saved = await page.request.post(origin + '/api/listening/events', {
          data: {
            event_id: 'history-' + i,
            track_id: '1',
            started_at: '2026-01-01T10:00:00Z',
            seconds: 30,
          },
        });
        assert.equal(saved.status(), 201);
      }
      const button = page.getByRole('button', { name: 'История синхронизаций' });
      await button.evaluate((node) =>
        node.addEventListener(
          'click',
          () => {
            window.historyStart = performance.now();
          },
          { once: true },
        ),
      );
      await button.click();
      const elapsed = await page.waitForFunction(() => {
        if (document.querySelectorAll('.history-item').length === 100)
          return new Promise((resolve) =>
            requestAnimationFrame(() => resolve(performance.now() - window.historyStart)),
          );
      });
      samples.push(await elapsed.jsonValue());
      const valid = await page.evaluate(() =>
        Array.from(document.querySelectorAll('.history-item')).every((node, index) => {
          const format = (minute) =>
            new Date(2026, 0, 1, 99 - index, minute).toLocaleString('ru-RU', {
              day: 'numeric',
              month: 'short',
              hour: '2-digit',
              minute: '2-digit',
            });
          return (
            node.querySelector('strong').textContent === format(0) &&
            node.querySelector('small').textContent === 'Завершено · завершено ' + format(1)
          );
        }),
      );
      assert.ok(valid, 'Every displayed date and its order match the fixture');
      if (fullHistory) {
        assert.equal(
          await page.getByText('Треки в синхронизации (1479)', { exact: true }).count(),
          100,
        );
        assert.equal(await page.getByText('Скачано новых треков: 1', { exact: true }).count(), 100);
      }
      await page.close();
      continue;
    }
    if (sync) {
      const button = page.getByRole('button', { name: 'Синхронизировать', exact: true });
      await button.evaluate((node) =>
        node.addEventListener(
          'click',
          () => {
            window.syncStart = performance.now();
          },
          { once: true },
        ),
      );
      await button.click();
      const elapsed = await page.waitForFunction(
        (title) => {
          if (
            document.querySelector('.sync[aria-label="Синхронизировать"]:not(:disabled)') &&
            document.querySelector('button[aria-label*="' + title + ' скачан на Honor"]') &&
            Array.from(document.querySelectorAll('.track-text strong')).some(
              (node) => node.textContent === title,
            )
          )
            return { ms: performance.now() - window.syncStart, visibleAt: Date.now() };
        },
        'Benchmark Track ' + String(500 + i).padStart(4, '0'),
      );
      const { ms, visibleAt } = await elapsed.jsonValue();
      const status = await (await page.request.get(origin + '/api/status')).json();
      assert.equal(status.sync_running, false);
      confirmation.push(visibleAt - Date.parse(status.last_sync));
      samples.push(ms);
      await page.close();
      continue;
    }
    await page.getByLabel('Поиск музыки').press('ArrowUp');
    if (submit) {
      const field = page.getByLabel('Поиск в SoundCloud');
      let requests = 0;
      page.on('request', (req) => {
        if (new URL(req.url()).pathname === '/api/search/tracks') requests++;
      });
      await field.evaluate((input) =>
        input.addEventListener(
          'keydown',
          (event) => {
            if (event.key === 'Enter') window.submitTime = performance.now();
          },
          { once: true },
        ),
      );
      await field.fill('benchmark');
      await field.press('Enter');
      const elapsed = await page.waitForFunction(() => {
        if (
          document.querySelector('.soundcloud-results .track-main strong')?.textContent ===
          'Benchmark Track 0001'
        )
          return performance.now() - window.submitTime;
      });
      samples.push(await elapsed.jsonValue());
      await field.press('Enter');
      await delay(400);
      assert.equal(requests, 1);
      await page.close();
      continue;
    }
    if (covers) {
      const field = page.getByLabel('Поиск в SoundCloud');
      await field.evaluate((input) =>
        input.addEventListener(
          'input',
          () => {
            window.searchStart = performance.now();
          },
          { once: true },
        ),
      );
      await field.fill('covers-' + i);
      const ready = await page.waitForFunction(() => {
        const images = document.querySelectorAll('.soundcloud-results .artwork-loaded');
        if (images.length === 10 && Array.from(images).every((img) => img.naturalWidth > 0))
          return performance.now() - window.searchStart;
      });
      samples.push(await ready.jsonValue());
      await page.close();
      continue;
    }
    const target = cold ? 100 + i : 10;
    await page.getByLabel('Поиск в SoundCloud').fill(cold ? 'switch-' + i : 'benchmark');
    const play = (id) =>
      page.getByRole('button', {
        name: 'Слушать: Benchmark Track ' + String(id).padStart(4, '0'),
        exact: true,
      });
    await play(target).waitFor();
    await play(i).click();
    for (let p = 0; p < 150; p++) {
      if ((await readFile(join(root, 'started'), 'utf8').catch(() => '')) === String(i)) break;
      await delay(20);
    }
    assert.equal(await readFile(join(root, 'started'), 'utf8'), String(i));
    await page.evaluate(() => {
      const audio = document.querySelector('audio');
      window.switchDelay = new Promise((resolve) => {
        document.addEventListener(
          'click',
          () => {
            const start = performance.now();
            audio.addEventListener(
              'playing',
              () => resolve({ src: audio.currentSrc, ms: performance.now() - start }),
              { once: true },
            );
          },
          { capture: true, once: true },
        );
      });
    });
    await play(target).click();
    const result = await page.evaluate(() => window.switchDelay);
    assert.equal(new URL(result.src).pathname, '/api/audio/' + target);
    samples.push(result.ms);
    await page.close();
  }
  console.log(
    JSON.stringify(
      {
        chromium: browser.version(),
        ...(firstOpen
          ? { latency_ms: 40, download_bytes_per_second: 500000, asset_bytes: assetBytes }
          : { provider_delay_ms: history || submit ? 0 : sync ? 120 : covers ? 80 : 1000 }),
        ...(cold ? { next_provider_delay_ms: 120 } : {}),
        ...(sync
          ? {
              confirmation_ms: confirmation,
              confirmation_p50_ms: confirmation.toSorted((a, b) => a - b)[4],
            }
          : {}),
        ms: samples,
        p50_ms: samples.toSorted((a, b) => a - b)[4],
      },
      null,
      2,
    ),
  );
} finally {
  await browser?.close();
  server.kill();
  await stopped;
  await rm(root, { recursive: true, force: true });
}
