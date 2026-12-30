// Only published page text and links cross the desktop/server boundary.
import { chromium } from 'playwright';
import { mkdir, readFile, rename, writeFile } from 'node:fs/promises';
import { join } from 'node:path';

process.umask(0o077);
const root = process.env.LOSTCLOUD_SC_DESKTOP;
if (!root) throw new Error('Set LOSTCLOUD_SC_DESKTOP');
await mkdir(root, { recursive: true, mode: 0o700 });
const file = join(root, 'library.json');
const command = async () => await readFile(join(root, 'command'), 'utf8').catch(() => '');
if ((await command()).startsWith('stop')) {
  await writeFile(join(root, 'command'), 'start-' + Date.now());
}
const browser = await chromium.launchPersistentContext(join(root, 'profile'), {
  headless: false,
  viewport: null,
  args: ['--start-maximized'],
});
const page = browser.pages()[0] || (await browser.newPage());
const origin = 'https://soundcloud.com';
const account =
  '.header__userNavUsername, .userNav__username, .userNav__avatar, .header__userNav a[href="/you"], .userNav__usernameButton';
let stopped = false;
browser.on('close', () => {
  stopped = true;
});
async function publish(data, generation) {
  if ((await command()) !== generation) return;
  await writeFile(file + '.tmp', JSON.stringify({ ...data, generation, updated: Date.now() }));
  await rename(file + '.tmp', file);
}
async function collect(tab, path, title) {
  await tab.goto(origin + path, { waitUntil: 'domcontentloaded', timeout: 20000 });
  await tab.locator(account).first().waitFor({ state: 'visible', timeout: 10000 });
  if (new URL(tab.url()).origin !== origin) return [];
  await tab.waitForTimeout(2500);
  return tab.evaluate((fallback) => {
    const groups = new Map();
    const seen = new Set();
    for (const link of document.querySelectorAll(
      'a.playableTile__mainHeading,a.soundTitle__title,a.trackItem__trackTitle,a.audibleTile__audibleHeading,a[href*="/sets/"]',
    )) {
      const url = new URL(link.href);
      const text = link.innerText.trim();
      if (!text || url.origin !== 'https://soundcloud.com' || seen.has(url.pathname)) continue;
      const title =
        link.closest('.mixedSelectionModule')?.querySelector('h2')?.innerText.trim() || fallback;
      if (!groups.has(title)) groups.set(title, []);
      const entries = groups.get(title);
      if (entries.length >= 20) continue;
      seen.add(url.pathname);
      entries.push({ title: text.slice(0, 250), url: url.origin + url.pathname });
    }
    return [...groups].map(([title, entries]) => ({ title, entries }));
  }, title);
}
try {
  await page.goto(origin + '/discover', { waitUntil: 'domcontentloaded' });
  let generation = await command();
  let next = 0;
  let connected = false;
  while (!stopped) {
    const current = await command();
    if (current.startsWith('stop')) break;
    if (current !== generation) {
      generation = current;
      next = 0;
    }
    if (
      new URL(page.url()).origin === origin &&
      (await page.locator(account).first().isVisible())
    ) {
      if (Date.now() >= next) {
        const tab = await browser.newPage();
        await page.bringToFront();
        const items = [];
        let success = false;
        try {
          for (const [path, title] of [
            ['/discover', 'Для вас'],
            ['/you/sets', 'Плейлисты'],
            ['/you/likes', 'Понравившиеся треки'],
            ['/you/tracks', 'Мои треки'],
          ]) {
            if ((await command()) !== generation) break;
            try {
              items.push(...(await collect(tab, path, title)));
              success = true;
            } catch {
              /* A missing page should not hide the rest of the library. */
            }
          }
        } finally {
          await tab.close();
        }
        if (success) {
          await publish({ items, state: 'connected' }, generation);
          connected = true;
        }
        next = Date.now() + (success ? 300000 : 30000);
      }
    } else if (
      connected &&
      new URL(page.url()).origin === origin &&
      (await page
        .getByRole('button', { name: /^(Sign in|Войти)$/i })
        .first()
        .isVisible())
    ) {
      await publish({ state: 'expired', items: [] }, generation);
      connected = false;
      next = 0;
    }
    await new Promise((resolve) => setTimeout(resolve, 2000));
  }
} finally {
  await browser.close();
}
