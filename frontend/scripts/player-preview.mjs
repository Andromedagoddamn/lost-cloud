import { chromium } from 'playwright';
const browser = await chromium.launch({ headless: true });
const page = await browser.newPage({ viewport: { width: 1100, height: 850 } });
await page.goto('http://127.0.0.1:8765');
await page.locator('.track-main').first().waitFor();
const button = page
  .locator('.track-row')
  .filter({ has: page.locator('.artwork img') })
  .first()
  .locator('.track-main');
await button.click();
await page.locator('.player .player-card-current .artwork img.artwork-loaded').waitFor();
await page.getByRole('button', { name: 'Пауза', exact: true }).click();
await page.locator('.player').screenshot({ path: 'player-concept-desktop.png' });
await page.setViewportSize({ width: 390, height: 844 });
await page.locator('.player').screenshot({ path: 'player-concept-mobile.png' });
await browser.close();
