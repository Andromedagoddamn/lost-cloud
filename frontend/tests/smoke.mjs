import { createWav } from '../scripts/wav-fixture.mjs';
import { createServer } from 'node:http';
import { readFile } from 'node:fs/promises';
import { extname, resolve, sep } from 'node:path';
import { chromium } from 'playwright';

// A real local origin is needed to exercise the service worker and browser cache.
// All media and API records here are synthetic and exist only in this test.
const root = resolve('dist');
let configured = false;
const tracks = Array.from({ length: 1000 }, (_, i) => ({
  id: String(i + 1),
  title: `Track ${i + 1}`,
  artist: 'Test artist',
  duration: 10,
  artwork_url: null,
  downloaded: true,
  downloaded_at: null,
  permalink_url: null,
  availability: ['available', 'unavailable', 'unliked', 'unknown'][i % 4],
}));
const wave = createWav(44100, 10);
const json = (res, data) => {
  res.writeHead(200, { 'content-type': 'application/json' });
  res.end(JSON.stringify(data));
};
const server = createServer(async (req, res) => {
  const url = new URL(req.url, 'http://localhost');
  if (url.pathname === '/api/status')
    return json(res, {
      connected: configured,
      profile_url: configured ? 'https://soundcloud.com/test' : '',
      sync_running: false,
      total_tracks: configured ? tracks.length : 0,
      downloaded_tracks: configured ? tracks.length : 0,
      last_sync: null,
      error: null,
    });
  if (url.pathname === '/api/settings' && req.method === 'PUT') {
    configured = true;
    req.resume();
    return json(res, { connected: true });
  }
  if (url.pathname === '/api/tracks/snapshot') {
    const items = configured ? tracks : [];
    return json(res, { items, total: items.length });
  }
  if (url.pathname === '/api/artists/by-track/1')
    return json(res, {
      artist: { name: 'Test artist', avatar_url: null },
      items: Array.from({ length: 16 }, (_, index) => ({
        id: String(9001 + index),
        title: index === 0 ? 'Artist track' : `Artist track ${index + 1}`,
        artist: 'Test artist',
        duration: 10,
        artwork_url: index === 0 ? '/api/artwork/9001' : null,
        liked: false,
      })),
      total: 16,
      next_offset: null,
    });
  if (url.pathname === '/api/artwork/9001') {
    // Delay the image so the test can verify that text arrives independently.
    await new Promise((resolve) => setTimeout(resolve, 1000));
    res.writeHead(200, { 'content-type': 'image/png' });
    return res.end(
      Buffer.from(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a+1sAAAAASUVORK5CYII=',
        'base64',
      ),
    );
  }
  if (url.pathname === '/api/search/tracks') {
    const offset = Number(url.searchParams.get('offset')) || 0;
    const query = url.searchParams.get('q');
    const items = Array.from({ length: offset ? 1 : 50 }, (_, index) => ({
      id: String(12000 + offset + index),
      title: `${query === 'cloud' ? 'Cloud' : query} result ${offset + index + 1}`,
      artist: 'Cloud artist',
      duration: 10,
      artwork_url: null,
      liked: false,
      downloaded: false,
      availability: 'unknown',
    }));
    return json(res, { items, next_offset: offset ? null : 50 });
  }
  if (url.pathname === '/api/sync/history')
    return json(res, {
      items: [
        {
          id: 1,
          started_at: '2026-11-01T12:00:00Z',
          status: 'completed',
          new_tracks: 1,
          tracks: [{ title: 'Track 1' }],
        },
      ],
    });
  if (url.pathname.startsWith('/api/audio/')) {
    if (url.pathname === '/api/audio/4' && url.searchParams.has('eq')) {
      res.writeHead(503);
      return res.end();
    }
    if (req.method === 'HEAD') {
      res.writeHead(200, { 'content-type': 'audio/wav', 'content-length': wave.length });
      return res.end();
    }
    const range = req.headers.range?.match(/^bytes=(\d+)-(\d*)$/);
    if (range) {
      const start = Number(range[1]);
      const end = Math.min(range[2] ? Number(range[2]) : wave.length - 1, wave.length - 1);
      res.writeHead(206, {
        'content-type': 'audio/wav',
        'accept-ranges': 'bytes',
        'content-range': `bytes ${start}-${end}/${wave.length}`,
        'content-length': end - start + 1,
      });
      return res.end(wave.subarray(start, end + 1));
    }
    res.writeHead(200, {
      'content-type': 'audio/wav',
      'accept-ranges': 'bytes',
      'content-length': wave.length,
    });
    return res.end(wave);
  }
  const path = resolve(root, `.${url.pathname === '/' ? '/index.html' : url.pathname}`);
  if (path !== root && !path.startsWith(root + sep)) {
    res.writeHead(403);
    return res.end();
  }
  try {
    const data = await readFile(path);
    const type =
      {
        '.html': 'text/html',
        '.js': 'text/javascript',
        '.css': 'text/css',
        '.svg': 'image/svg+xml',
      }[extname(path)] || 'application/octet-stream';
    res.writeHead(200, { 'content-type': type });
    res.end(data);
  } catch {
    res.writeHead(404);
    res.end();
  }
});
await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
const address = `http://127.0.0.1:${server.address().port}`;
let browser;
try {
  browser = await chromium.launch({
    headless: true,
    ...(process.env.CHROMIUM_PATH ? { executablePath: process.env.CHROMIUM_PATH } : {}),
  });
  const context = await browser.newContext({
    viewport: { width: 1440, height: 900 },
  });
  const observePlayback = () => {
    const NativeAudioContext = window.AudioContext;
    if (NativeAudioContext)
      window.AudioContext = class extends NativeAudioContext {
        constructor(...args) {
          super(...args);
          window.testAudioContext = this;
        }
      };
    if (!navigator.mediaSession) return;
    window.mediaActions = {};
    window.mediaPositions = [];
    const session = navigator.mediaSession;
    const register = session.setActionHandler.bind(session);
    session.setActionHandler = (action, handler) => {
      window.mediaActions[action] = handler;
      register(action, handler);
    };
    const update = session.setPositionState?.bind(session);
    if (update)
      session.setPositionState = (state) => {
        window.mediaPositions.push(state);
        update(state);
      };
  };
  await context.addInitScript(observePlayback);
  const page = await context.newPage();
  const expect = async (condition, message) => {
    if (!(await condition)) throw new Error(message);
  };
  const account = await browser.newPage({ viewport: { width: 390, height: 740 } });
  let auth = 'public_only';
  await account.route('**/api/status', (route) =>
    route.fulfill({
      json: {
        connected: true,
        profile_url: 'https://soundcloud.com/test',
        total_tracks: 2,
        soundcloud_auth: auth,
        soundcloud_configured: true,
        soundcloud_username: auth === 'connected' ? 'Sample' : null,
      },
    }),
  );
  await account.route('**/api/tracks/snapshot', (route) =>
    route.fulfill({ json: { items: tracks.slice(0, 2), total: 2 } }),
  );
  await account.route('**/api/recommendations', (route) =>
    route.fulfill({ json: { items: [{ title: 'Мой микс', tracks: tracks.slice(0, 2) }] } }),
  );
  await account.route('**/api/soundcloud/library', (route) =>
    route.fulfill({
      json: {
        items: [
          {
            title: 'Плейлисты',
            entries: [{ title: 'Мой плейлист', url: 'https://soundcloud.com/test/sets/sample' }],
          },
        ],
      },
    }),
  );
  for (const action of ['refresh-session', 'disconnect']) {
    await account.route('**/api/soundcloud/' + action, (route) => {
      if (route.request().method() !== 'POST' || route.request().headers()['x-lostcloud'] !== '1')
        throw new Error('Invalid SoundCloud action');
      auth = action === 'disconnect' ? 'public_only' : 'expired';
      return route.fulfill({ json: {} });
    });
  }
  await account.goto(address);
  await account.getByRole('button', { name: 'Мой микс' }).click();
  await account.waitForFunction(() => document.querySelector('audio').currentTime > 0);
  const settings = account.getByRole('button', { name: 'Настройки' }).first();
  await settings.click();
  const connect = account.getByRole('link', { name: 'Войти в SoundCloud' });
  await expect(
    (await connect.getAttribute('href')) === '/api/soundcloud/connect',
    'Missing SoundCloud login',
  );
  auth = 'connected';
  await account.evaluate(() => window.dispatchEvent(new Event('focus')));
  await account.getByText('SoundCloud · Sample').waitFor();
  await account.keyboard.press('Escape');
  await account.getByRole('button', { name: 'Мой SoundCloud' }).click();
  await account.getByRole('link', { name: 'Мой плейлист' }).waitFor();
  await account.keyboard.press('Escape');
  await account.route('**/api/soundcloud/library', (route) => {
    auth = 'expired';
    return route.fulfill({ status: 401, json: { detail: 'Подключите SoundCloud заново.' } });
  });
  await account.getByRole('button', { name: 'Мой SoundCloud' }).click();
  await account.getByRole('button', { name: /Сессия SoundCloud истекла/ }).click();
  await account.getByRole('link', { name: 'Войти снова' }).waitFor();
  auth = 'connected';
  await account.evaluate(() => window.dispatchEvent(new Event('focus')));
  await account.getByText('SoundCloud · Sample').waitFor();
  await account.getByRole('button', { name: 'Обновить сессию' }).click();
  await account.getByRole('link', { name: 'Войти снова' }).waitFor();
  account.once('dialog', (dialog) => dialog.accept());
  await account.getByRole('button', { name: 'Отключить', exact: true }).click();
  await connect.waitFor();
  await account.close();
  await page.goto(address);
  await page.getByText('Здесь будет твоя музыка').waitFor();
  await page.getByRole('button', { name: 'Эквалайзер', exact: true }).first().click();
  await page.getByLabel('Пресет эквалайзера: Ровно').click();
  await page.getByRole('button', { name: 'Больше баса' }).click();
  await page.getByRole('checkbox', { name: 'Выключен' }).check();
  await page.getByRole('button', { name: 'Закрыть' }).click();
  await page.reload();
  await page.getByRole('button', { name: 'Эквалайзер', exact: true }).first().click();
  await expect(
    page
      .getByLabel('60 герц')
      .inputValue()
      .then((v) => v === '5'),
    'Equalizer preset was not restored',
  );
  await expect(
    page.getByRole('checkbox', { name: 'Включён' }).isChecked(),
    'Equalizer enabled state was not restored',
  );
  await page.getByRole('button', { name: 'Закрыть' }).click();
  await page.getByRole('button', { name: 'Подключить профиль' }).click();
  const settingsDialog = page.locator('.backdrop').filter({ has: page.locator('#settings-title') });
  await expect(
    settingsDialog
      .locator('.dialog')
      .evaluate((node) => getComputedStyle(node).animationName === 'surface-enter'),
    'Settings did not animate on open',
  );
  await page.keyboard.press('Escape');
  await settingsDialog.locator('.dialog[inert]').waitFor({ state: 'attached' });
  await settingsDialog.waitFor({ state: 'detached' });
  await page.emulateMedia({ reducedMotion: 'reduce' });
  await page.getByRole('button', { name: 'Подключить профиль' }).click();
  await expect(
    settingsDialog
      .locator('.dialog')
      .evaluate((node) => getComputedStyle(node).animationName === 'none'),
    'Settings animated with reduced motion',
  );
  await page.keyboard.press('Escape');
  await settingsDialog.waitFor({ state: 'detached' });
  await page.emulateMedia({ reducedMotion: 'no-preference' });
  await page.getByRole('button', { name: 'Подключить профиль' }).click();
  await page.getByLabel('Ссылка на профиль').fill('https://soundcloud.com/test');
  await page.getByRole('button', { name: 'Сохранить', exact: true }).click();
  await page.getByText('Track 1', { exact: true }).first().waitFor();
  await page.getByRole('textbox', { name: 'Поиск музыки' }).press('ArrowUp');
  await page.getByText('Поиск по всему SoundCloud').waitFor();
  const searchRequests = [];
  await page.route('**/api/search/**', async (route) => {
    const url = new URL(route.request().url());
    const query = url.searchParams.get('q');
    const offset = Number(url.searchParams.get('offset')) || 0;
    searchRequests.push([query, offset]);
    if (query === 'empty') return route.fulfill({ json: { items: [], next_offset: null } });
    if (query === 'error')
      return route.fulfill({ status: 503, json: { detail: 'Поиск недоступен' } });
    if (query === 'slow') await new Promise((resolve) => setTimeout(resolve, 700));
    const items = Array.from({ length: offset ? 1 : 50 }, (_, index) => ({
      id: String(12000 + offset + index),
      title: `${query[0].toUpperCase()}${query.slice(1)} result ${offset + index + 1}`,
      artist: 'Cloud artist',
      duration: 10,
      artwork_url: null,
      liked: false,
      downloaded: false,
      availability: 'unknown',
    }));
    await route.fulfill({ json: { items, next_offset: offset ? null : 50 } });
  });
  const searchList = page.locator('.soundcloud-results .track-scroll');
  const firstSearchResult = searchList.getByText('Cloud result 1', { exact: true });
  await page.getByLabel('Поиск в SoundCloud').fill('cloud');
  await page.waitForTimeout(100);
  await expect(Promise.resolve(searchRequests.length === 0), 'Search was not debounced');
  await firstSearchResult.waitFor();
  await page.route('**/api/library/tracks/12000', (route) => {
    if (route.request().method() !== 'PUT') throw new Error('Unexpected library save method');
    tracks.push({ ...tracks[0], id: '12000', title: 'Cloud result 1', artist: 'Cloud artist' });
    return route.fulfill({ json: { in_library: true } });
  });
  await searchList
    .getByRole('button', { name: 'Добавить Cloud result 1 в библиотеку LostCloud', exact: true })
    .click();
  await searchList
    .getByRole('button', { name: 'Cloud result 1 уже в библиотеке LostCloud', exact: true })
    .waitFor();
  await page.getByRole('button', { name: 'Слушать: Cloud result 1', exact: true }).click();
  await page.waitForFunction(
    () => document.querySelector('audio').getAttribute('src') === '/api/audio/12000',
  );
  await page.getByRole('button', { name: 'Показать ещё' }).click();
  await searchList.evaluate((list) => (list.scrollTop = list.scrollHeight));
  await searchList.getByText('Cloud result 51', { exact: true }).waitFor();
  await page.evaluate(() => window.mediaActions.nexttrack());
  await page.waitForFunction(
    () => document.querySelector('audio').getAttribute('src') === '/api/audio/12001',
  );
  await searchList.evaluate((list) => (list.scrollTop = 0));
  await firstSearchResult.waitFor();
  await page.getByLabel('Поиск в SoundCloud').fill('other');
  await firstSearchResult.waitFor();
  await page.getByLabel('Поиск в SoundCloud').fill('empty');
  await page.getByRole('heading', { name: 'Ничего не найдено' }).waitFor();
  await page.getByLabel('Поиск в SoundCloud').fill('error');
  await page.getByText('Поиск недоступен').waitFor();
  await Promise.all([
    page.waitForResponse((response) => response.url().includes('q=error')),
    page.getByRole('button', { name: 'Повторить' }).click(),
  ]);
  await Promise.all([
    page.waitForRequest((request) => request.url().includes('q=slow')),
    page.getByLabel('Поиск в SoundCloud').fill('slow'),
  ]);
  await page.getByLabel('Поиск в SoundCloud').fill('cloud');
  await firstSearchResult.waitFor();
  await page.waitForTimeout(750);
  await expect(
    page
      .getByText('Slow result 1', { exact: true })
      .count()
      .then((count) => count === 0),
    'An obsolete search response replaced the current results',
  );
  const expectedRequests = [
    ['cloud', 0],
    ['cloud', 50],
    ['empty', 0],
    ['error', 0],
    ['error', 0],
    ['slow', 0],
    ['cloud', 0],
  ];
  await expect(
    Promise.resolve(JSON.stringify(searchRequests) === JSON.stringify(expectedRequests)),
    `Unexpected SoundCloud requests ${JSON.stringify(searchRequests)}`,
  );
  await page.keyboard.press('ArrowDown');
  await page.getByRole('textbox', { name: 'Поиск музыки' }).waitFor();
  await page
    .locator('.search-pages')
    .evaluate((track) => Promise.all(track.getAnimations().map((animation) => animation.finished)));
  const field = await page.locator('.search').boundingBox();
  const x = field.x + field.width / 2;
  const y = field.y + field.height - 4;
  await page.mouse.move(x, y);
  await page.mouse.down();
  await page.mouse.move(x, y - field.height / 2, { steps: 5 });
  await page.waitForFunction(() => {
    const pages = document.querySelector('.search-pages');
    const shift = new DOMMatrix(getComputedStyle(pages).transform).m42;
    return shift < 0 && shift > -pages.parentElement.clientHeight;
  });
  await page.mouse.move(x, Math.max(1, y - 85), { steps: 8 });
  await page.mouse.up();
  await page.getByRole('textbox', { name: 'Поиск в SoundCloud' }).press('ArrowDown');
  await page.getByLabel('Поиск музыки').fill('tRaCk 999');
  await page.getByText('Track 999', { exact: true }).first().waitFor();
  await page.getByLabel('Поиск музыки').fill('');
  await page.getByText('Track 1', { exact: true }).first().waitFor();
  await page.locator('.sort-menu summary').click();
  await page.getByRole('button', { name: 'Сначала длинные' }).click();
  await expect(
    page
      .locator('.sort-menu summary')
      .innerText()
      .then((text) => text.includes('Сначала длинные')),
    'Sort choice not applied',
  );
  await page.locator('.sort-menu summary').click();
  await page.getByRole('button', { name: 'Недавно скачанные' }).click();
  await page.getByRole('button', { name: 'Слушать: Track 1', exact: true }).waitFor();
  await page.getByRole('button', { name: 'Слушать: Track 4', exact: true }).waitFor();
  await page.locator('.availability-unavailable', { hasText: 'Удалён' }).first().waitFor();
  await page.locator('.availability-unliked', { hasText: 'Нет в Likes' }).first().waitFor();
  await expect(
    page
      .locator('.availability-available')
      .count()
      .then((n) => n === 0),
    'Available tracks still show a status',
  );
  await page.waitForFunction(() => document.querySelectorAll('.track-row').length > 0);
  await expect(
    page
      .locator('.track-row')
      .count()
      .then((n) => n < 100),
    'Track list is not virtualized',
  );
  const scrollElement = page.locator('.track-scroll');
  const initialHeight = await scrollElement.evaluate((element) => element.clientHeight);
  await expect(
    scrollElement.evaluate((element) =>
      element.dispatchEvent(
        new WheelEvent('wheel', { deltaY: 120, bubbles: true, cancelable: true }),
      ),
    ),
    'Wheel scrolling was intercepted',
  );
  await scrollElement.evaluate((element) => {
    element.scrollTop = 3000;
  });
  await page.waitForFunction(() => document.querySelector('.track-scroll').scrollTop === 3000);
  await expect(
    scrollElement.evaluate((element, height) => element.clientHeight === height, initialHeight),
    'List height changed during scrolling',
  );
  await scrollElement.evaluate((element) => {
    element.scrollTop = 0;
  });
  await page.screenshot({ path: 'smoke-desktop.png' });
  const scroll = await page.locator('.track-scroll').evaluate(
    (element) =>
      new Promise((resolve) => {
        const intervals = [];
        let last;
        let start;
        let maxMounted = 0;
        function frame(now) {
          if (start === undefined) start = now;
          if (last !== undefined) intervals.push(now - last);
          last = now;
          const progress = Math.min(1, (now - start) / 2000);
          element.scrollTop = (element.scrollHeight - element.clientHeight) * progress;
          maxMounted = Math.max(maxMounted, element.querySelectorAll('.track-row').length);
          if (progress < 1) requestAnimationFrame(frame);
          else resolve({ intervals, maxMounted });
        }
        requestAnimationFrame(frame);
      }),
  );
  await expect(Promise.resolve(scroll.maxMounted < 100), 'Too many rows mounted during scroll');
  const intervals = [...scroll.intervals].sort((a, b) => a - b);
  console.log(
    `Scroll sample: ${intervals.length} frames; mean ${(intervals.reduce((a, b) => a + b, 0) / intervals.length).toFixed(1)} ms, p95 ${intervals[Math.floor((intervals.length - 1) * 0.95)].toFixed(1)} ms; max ${scroll.maxMounted} mounted rows.`,
  );
  await page.getByText('Track 1000', { exact: true }).first().waitFor();
  await page.locator('.track-scroll').evaluate((element) => {
    element.scrollTop = 0;
  });
  await page.getByLabel('Поиск музыки').fill('Track 999');
  await page.getByText('Track 999', { exact: true }).first().waitFor();
  await page.getByLabel('Поиск музыки').fill('');
  await page.getByText('Track 1', { exact: true }).first().waitFor();
  await page.getByRole('button', { name: 'История синхронизаций' }).click();
  await page.getByText('Скачано новых треков: 1').waitFor();
  await page.getByRole('button', { name: /Все Likes/ }).click();
  await page
    .getByRole('button', { name: 'Track 1 скачан на Honor. Сохранить на это устройство' })
    .click();
  await page.getByRole('button', { name: 'Удалить Track 1 с устройства' }).waitFor();
  await page.getByRole('button', { name: 'Слушать: Track 1', exact: true }).click();
  await page.waitForFunction(() => document.querySelector('audio').currentTime > 0);
  await page.route(/\/api\/artists\/by-track\/1(?:\?|$)/, async (route) => {
    const response = await route.fetch();
    const data = await response.json();
    const offset = Number(new URL(route.request().url()).searchParams.get('offset')) || 0;
    await route.fulfill({
      json: {
        ...data,
        items: offset === 0 ? data.items.slice(0, 1) : data.items.slice(offset),
        next_offset: offset === 0 ? 1 : null,
      },
    });
  });
  let likeAttempts = 0;
  await page.route('**/api/artists/tracks/9001/like', async (route) => {
    likeAttempts++;
    await route.fulfill(
      likeAttempts === 1
        ? { status: 503, json: { detail: 'Попробуй снова' } }
        : { json: { liked: true, id: '9001' } },
    );
  });
  await page.locator('.player-artist').click();
  await page.getByText('Artist track', { exact: true }).waitFor();
  await expect(
    page
      .locator('.artist-track .artwork img.artwork-loaded')
      .count()
      .then((count) => count === 0),
    'Artist artwork appeared before the track name',
  );
  await page.locator('.artist-track .artwork img.artwork-loaded').waitFor();
  await expect(
    page.locator('.artist-track .artwork img').evaluate((image) => image.naturalWidth > 0),
    'Artist artwork did not load',
  );
  await page.getByRole('button', { name: 'Добавить Artist track в архив' }).click();
  await page.getByRole('alert').getByRole('button', { name: 'Повторить' }).click();
  await page.getByRole('button', { name: 'Artist track в архиве' }).waitFor();
  await page.getByRole('button', { name: 'Слушать: Artist track', exact: true }).click();
  await page.waitForFunction(
    () => document.querySelector('audio').getAttribute('src') === '/api/audio/9001',
  );
  await page.getByRole('button', { name: 'Показать ещё' }).click();
  await page.getByText('Artist track 16', { exact: true }).waitFor();
  await page.waitForFunction(() =>
    [...document.querySelectorAll('.player-card-neighbor')].some((card) =>
      card.textContent.includes('Artist track 2'),
    ),
  );
  await expect(
    page.evaluate(() => {
      window.mediaActions.nexttrack();
      return document.querySelector('audio').getAttribute('src') === '/api/audio/9002';
    }),
    'Artist queue did not include the next page',
  );
  await page.getByRole('button', { name: 'Назад' }).click();
  await page.getByRole('button', { name: 'Слушать: Track 1', exact: true }).click();
  await page.waitForFunction(
    () => document.querySelector('audio').getAttribute('src') === '/api/audio/1',
  );
  await expect(
    page.evaluate(() => {
      window.mediaActions.nexttrack();
      return document.querySelector('audio').getAttribute('src') === '/api/audio/2';
    }),
    'Headphone next did not change audio synchronously',
  );
  await page.waitForFunction(
    () =>
      navigator.mediaSession.metadata?.title === 'Track 2' &&
      !document.querySelector('audio').paused,
  );
  await page.evaluate(() => window.mediaActions.previoustrack());
  await page.waitForFunction(
    () =>
      document.querySelector('audio').readyState >= 1 &&
      navigator.mediaSession.metadata?.title === 'Track 1',
  );
  await page.evaluate(() => {
    window.mediaActions.pause();
    window.mediaActions.seekto({ seekTime: 5 });
  });
  await page.waitForFunction(() => window.testAudioContext?.state === 'suspended');
  await page.waitForFunction(() => Math.abs(document.querySelector('audio').currentTime - 5) < 0.1);
  await expect(
    page.evaluate(
      () =>
        navigator.mediaSession.playbackState === 'paused' &&
        Math.abs(window.mediaPositions.at(-1).position - 5) < 0.1,
    ),
    'OS position/pause did not match audio',
  );
  await page.evaluate(() => {
    window.mediaActions.seekbackward({ seekOffset: 3 });
  });
  await page.waitForFunction(() => Math.abs(document.querySelector('audio').currentTime - 2) < 0.1);
  await page.evaluate(() => {
    window.mediaActions.seekforward({ seekOffset: 2 });
    window.mediaActions.play();
  });
  await page.waitForFunction(() => window.testAudioContext?.state === 'running');
  await page.waitForFunction(
    () =>
      !document.querySelector('audio').paused && document.querySelector('audio').currentTime >= 4,
  );
  await page.waitForTimeout(650);
  await page.getByRole('button', { name: /^(?:Слушать|Пауза): Track 1$/ }).click({ clickCount: 3 });
  await page.getByRole('heading', { name: 'Удалить трек?' }).waitFor();
  await page.getByRole('button', { name: 'Отмена', exact: true }).click();
  await page.locator('.now-playing .now-text').evaluate((el) => {
    const touch = (type, x) =>
      el.dispatchEvent(
        new TouchEvent(type, {
          bubbles: true,
          touches:
            type === 'touchend'
              ? []
              : [new Touch({ identifier: 1, target: el, clientX: x, clientY: 100 })],
          changedTouches: [new Touch({ identifier: 1, target: el, clientX: x, clientY: 100 })],
        }),
      );
    touch('touchstart', 250);
    touch('touchmove', 170);
  });
  await expect(
    page
      .locator('.swipe-preview strong')
      .innerText()
      .then((t) => t === 'Track 2'),
    'Swipe preview did not show next track',
  );
  await expect(
    page.evaluate(() => {
      window.incomingCard = document.querySelector('.swipe-preview');
      return (
        getComputedStyle(window.incomingCard.querySelector('.player-title span')).fontSize ===
        getComputedStyle(document.querySelector('.player-card-current .player-title span')).fontSize
      );
    }),
    'Incoming title changed size during swipe',
  );
  await expect(
    page
      .locator('.player-card-current')
      .evaluate((el) => Math.abs(new DOMMatrix(getComputedStyle(el).transform).m41 + 80) < 1),
    'Entire player card did not follow the swipe',
  );
  await expect(
    page
      .locator('.player-card-current .play-toggle')
      .evaluate((el) => el.closest('.player-card-current') !== null),
    'Playback button is outside the moving card',
  );
  await expect(
    page.locator('.now-playing .now-text').evaluate((el) => {
      el.dispatchEvent(
        new TouchEvent('touchend', {
          bubbles: true,
          touches: [],
          changedTouches: [new Touch({ identifier: 1, target: el, clientX: 170, clientY: 100 })],
        }),
      );
      return document.querySelector('audio').getAttribute('src') === '/api/audio/2';
    }),
    'Swipe waited for the visual transition before starting audio',
  );
  await page.waitForFunction(
    () => document.querySelector('.now-playing strong')?.textContent === 'Track 2',
  );
  await expect(
    page.evaluate(() => window.incomingCard === document.querySelector('.player-card-current')),
    'Incoming card was remounted at the end of the swipe',
  );
  await page.waitForTimeout(450);
  await page.getByRole('button', { name: 'Слушать: Track 1', exact: true }).click();
  await page.getByRole('button', { name: 'Показать текущий трек в Likes' }).click();
  await page.locator('.track-row.jump-highlight').waitFor();
  await page.locator('.track-scroll').evaluate((element) => {
    element.scrollTop = element.scrollHeight;
  });
  await page.getByText('Track 1000', { exact: true }).first().waitFor();
  await page.getByRole('button', { name: 'Показать текущий трек в Likes' }).click();
  await page.getByText('Track 1', { exact: true }).first().waitFor();
  await context.setOffline(true);
  await page.reload();
  await page
    .getByRole('button', { name: /На устройстве/ })
    .first()
    .click();
  await page.getByText('Track 1', { exact: true }).first().waitFor();
  await page.getByRole('button', { name: 'Слушать: Track 1', exact: true }).click();
  await page.waitForFunction(() => {
    const audio = document.querySelector('audio');
    return audio && !audio.paused && audio.currentTime > 0;
  });
  await page.locator('#root audio').evaluate((audio) => {
    audio.currentTime = 5;
  });
  await page.waitForFunction(() => document.querySelector('audio').currentTime >= 5);
  await page.getByRole('button', { name: 'Пауза', exact: true }).click();
  await page.waitForFunction(
    () => JSON.parse(localStorage.getItem('lostcloud-player-v1') || '{}').elapsed >= 5,
  );
  await page.reload();
  await page.waitForFunction(() => {
    const a = document.querySelector('audio');
    return a && a.paused && !a.getAttribute('src');
  });
  await expect(
    page
      .locator('.now-playing strong')
      .innerText()
      .then((t) => t === 'Track 1'),
    'Last track was not restored',
  );
  await page.getByRole('button', { name: 'Воспроизвести', exact: true }).click();
  await page.waitForFunction(() => document.querySelector('audio').currentTime >= 5);
  await context.setOffline(false);
  await page.reload();
  await page
    .getByRole('button', { name: /Все Likes/ })
    .first()
    .click();
  await page.getByText('Track 2', { exact: true }).first().waitFor();
  await expect(
    page.evaluate(() => {
      window.mediaActions.nexttrack();
      window.mediaActions.nexttrack();
      return document.querySelector('audio').getAttribute('src') === '/api/audio/3';
    }),
    'Rapid headphone commands after reload did not use the restored library queue',
  );
  await page.waitForFunction(
    () =>
      navigator.mediaSession.metadata?.title === 'Track 3' &&
      !document.querySelector('audio').paused,
  );
  await page.locator('#root audio').evaluate((player) => {
    player.currentTime = player.duration - 0.1;
  });
  await page.waitForFunction(
    () =>
      document.querySelector('.player.swipe-settling .swipe-preview .player-title')?.textContent ===
      'Track 4',
  );
  await expect(
    page.evaluate(
      () => document.querySelector('.player-card-current .player-title').textContent === 'Track 3',
    ),
    'Auto advance replaced outgoing card before sliding',
  );
  await page.waitForFunction(
    () =>
      navigator.mediaSession.metadata?.title === 'Track 4' &&
      !document.querySelector('audio').paused,
  );
  await page.waitForFunction(
    () =>
      document.querySelector('.player-card-current .player-title').textContent === 'Track 4' &&
      !document.querySelector('.player.swipe-settling'),
  );
  await expect(
    page.evaluate(
      () =>
        getComputedStyle(document.querySelector('.player-card-current .timeline')).animationName ===
        'seek-thumb-appear',
    ),
    'Seek thumb reveal was missing after auto advance',
  );
  await page.evaluate(() => window.mediaActions.pause());
  await page.setViewportSize({ width: 390, height: 844 });
  await page.screenshot({ path: 'smoke-mobile.png' });
  await context.close();

  // This exercises the iOS code path and mocked visibility, using Chromium.
  const mobile = await browser.newContext({
    viewport: { width: 390, height: 844 },
    isMobile: true,
    hasTouch: true,
    userAgent:
      'Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 Version/18.0 Mobile/15E148 Safari/604.1',
  });
  await mobile.addInitScript(observePlayback);
  const phone = await mobile.newPage();
  await phone.goto(address);
  const touch = await mobile.newCDPSession(phone);
  const mobileField = await phone.locator('.search').boundingBox();
  const searchInput = await phone.getByRole('textbox', { name: 'Поиск музыки' }).elementHandle();
  const searchVisibility = await phone.evaluateHandle((input) => {
    const field = input.closest('.search');
    const check = { missingFrames: 0, stop: false };
    function sample() {
      const box = field.getBoundingClientRect();
      const inView = [...field.querySelectorAll('.search-page span')].some((hint) => {
        const rect = hint.getBoundingClientRect();
        return rect.bottom > box.top && rect.top < box.bottom;
      });
      if (!input.isConnected || !inView) check.missingFrames++;
      if (!check.stop) requestAnimationFrame(sample);
    }
    sample();
    return check;
  }, searchInput);
  // Short flicks stay on the current mode. Long pulls switch even after a pause.
  for (const [distance, hold, name] of [
    [14, 300, 'Поиск музыки'],
    [38, 0, 'Поиск музыки'],
    [75, 0, 'Поиск музыки'],
    [80, 300, 'Поиск в SoundCloud'],
    [90, 0, 'Поиск музыки'],
    [-14, 0, 'Поиск музыки'],
    [-Math.min(85, mobileField.y + mobileField.height / 2 - 1), 0, 'Поиск в SoundCloud'],
    [-Math.min(85, mobileField.y + mobileField.height / 2 - 1), 0, 'Поиск музыки'],
  ]) {
    const x = mobileField.x + mobileField.width / 2;
    const startY = mobileField.y + mobileField.height / 2;
    await touch.send('Input.dispatchTouchEvent', {
      type: 'touchStart',
      touchPoints: [{ x, y: startY }],
    });
    await touch.send('Input.dispatchTouchEvent', {
      type: 'touchMove',
      touchPoints: [{ x, y: startY + distance }],
    });
    if (hold) await phone.waitForTimeout(hold);
    await touch.send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] });
    await phone.getByRole('textbox', { name, exact: true }).waitFor();
  }
  await phone
    .locator('.search-pages')
    .evaluate((track) => Promise.all(track.getAnimations().map((animation) => animation.finished)));
  const missingFrames = await searchVisibility.evaluate((check) => {
    check.stop = true;
    return check.missingFrames;
  });
  if (missingFrames)
    throw new Error(`Search field or hint disappeared for ${missingFrames} frames`);
  await searchInput.dispose();
  await searchVisibility.dispose();
  await phone.getByRole('button', { name: 'Слушать: Track 1', exact: true }).click();
  await phone.waitForFunction(() => document.querySelector('audio').currentTime > 0.2);
  await phone.locator('.player-artist').click();
  await phone.getByText('Artist track 16', { exact: true }).waitFor({ state: 'attached' });
  await phone.evaluate(() => {
    window.artistTouchMoves = [];
    document.addEventListener('touchmove', (event) => {
      if (event.target.closest('.artist-scroll'))
        window.artistTouchMoves.push(event.defaultPrevented);
    });
  });
  // Dispatch actual touch gestures so document-level preventDefault and native scrolling
  // are both exercised, rather than setting scrollTop programmatically.
  for (let i = 0; i < 7; i++) {
    await touch.send('Input.dispatchTouchEvent', {
      type: 'touchStart',
      touchPoints: [{ x: 200, y: 650 }],
    });
    await touch.send('Input.dispatchTouchEvent', {
      type: 'touchMove',
      touchPoints: [{ x: 200, y: 250 }],
    });
    await touch.send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] });
    await phone.waitForTimeout(100);
  }
  await expect(
    phone.evaluate(() => {
      const list = document.querySelector('.artist-scroll');
      const last = [...list.querySelectorAll('.artist-track')].at(-1).getBoundingClientRect();
      const player = document.querySelector('.player').getBoundingClientRect();
      return (
        window.artistTouchMoves.length > 0 &&
        window.artistTouchMoves.some((prevented) => !prevented) &&
        list.scrollTop > 0 &&
        last.bottom <= Math.min(list.getBoundingClientRect().bottom, player.top) + 1
      );
    }),
    'Artist tracks cannot be scrolled by touch to the last row above the player',
  );
  await touch.detach();
  await phone.getByRole('button', { name: 'Назад' }).click();
  await phone.evaluate(() => {
    window.nativeAudio = document.querySelector('audio');
    window.originalPlay = window.mediaActions.play;
    window.nativeAudio.currentTime = 2;
  });
  await phone.getByRole('button', { name: 'Эквалайзер', exact: true }).first().click();
  await phone.getByLabel('Пресет эквалайзера: Ровно').click();
  await phone.getByRole('button', { name: 'Больше баса' }).click();
  const audioRequests = [];
  phone.on('request', (request) => {
    if (new URL(request.url()).pathname === '/api/audio/2') audioRequests.push(request.method());
  });
  await phone.getByRole('checkbox', { name: 'Выключен' }).check();
  await phone.getByRole('button', { name: 'Закрыть' }).click();
  await phone.waitForFunction(
    () =>
      window.nativeAudio.getAttribute('src') === '/api/audio/1?eq=5,3,0,-1,0' &&
      !window.nativeAudio.paused &&
      window.nativeAudio.currentTime > 2,
  );
  await expect(
    Promise.resolve(audioRequests.length === 0),
    'Next track was requested before playback',
  );
  await expect(
    phone.evaluate(() => {
      window.setVisibility = (value) => {
        Object.defineProperty(document, 'visibilityState', { configurable: true, value });
        document.dispatchEvent(new Event('visibilitychange'));
      };
      window.setVisibility('hidden');
      return (
        document.querySelectorAll('audio').length === 1 &&
        !window.testAudioContext &&
        !window.nativeAudio.paused &&
        window.nativeAudio.getAttribute('src') === '/api/audio/1?eq=5,3,0,-1,0' &&
        window.originalPlay === window.mediaActions.play
      );
    }),
    'Backgrounding switched or stopped the iOS audio element or replaced its OS handlers',
  );
  await phone.evaluate(() => window.mediaActions.seekto({ seekTime: 6 }));
  await phone.waitForFunction(() => window.nativeAudio.currentTime >= 6);
  await phone.evaluate(() => window.mediaActions.nexttrack());
  await phone.waitForFunction(
    () =>
      navigator.mediaSession.metadata?.title === 'Track 2' &&
      window.nativeAudio.getAttribute('src') === '/api/audio/2?eq=5,3,0,-1,0' &&
      window.nativeAudio.currentTime > 0,
  );
  await phone.evaluate(() => {
    window.nativeAudio.currentTime = window.nativeAudio.duration - 0.1;
  });
  await phone.waitForFunction(
    () =>
      navigator.mediaSession.metadata?.title === 'Track 3' &&
      window.nativeAudio.getAttribute('src') === '/api/audio/3?eq=5,3,0,-1,0' &&
      window.nativeAudio.currentTime > 0,
  );
  await expect(
    phone.evaluate(() => {
      window.mediaActions.pause();
      window.mediaActions.seekto({ seekTime: 3 });
      window.setVisibility('visible');
      return (
        window.nativeAudio === document.querySelector('audio') &&
        window.nativeAudio.paused &&
        window.nativeAudio.currentTime === 3
      );
    }),
    'Returning to Safari overrode the headphone pause or lost the seek position',
  );
  await phone.waitForFunction(() => navigator.mediaSession.playbackState === 'paused');
  await phone.evaluate(() => window.mediaActions.play());
  await phone.waitForFunction(
    () => !window.nativeAudio.paused && window.nativeAudio.currentTime > 3,
  );
  await phone.reload();
  await phone.waitForFunction(() => {
    const audio = document.querySelector('audio');
    return audio.paused && !audio.getAttribute('src');
  });
  await phone.evaluate(() => window.mediaActions.play());
  await phone.waitForFunction(() => {
    const audio = document.querySelector('audio');
    return audio.getAttribute('src') === '/api/audio/3?eq=5,3,0,-1,0' && audio.currentTime >= 3;
  });
  await phone.getByText('Track 4', { exact: true }).first().waitFor();
  await phone.evaluate(() => window.mediaActions.nexttrack());
  await phone.waitForFunction(() => {
    const audio = document.querySelector('audio');
    return audio.getAttribute('src') === '/api/audio/4' && !audio.paused && audio.currentTime > 0;
  });
  await phone.getByText(/Версия с эквалайзером недоступна/).waitFor();
  await mobile.close();
  console.log(
    'Smoke passed: library, offline reload, desktop EQ, playback, OS/headphone actions and iOS visibility changes.',
  );
} finally {
  await browser?.close();
  await new Promise((resolve) => server.close(resolve));
}
