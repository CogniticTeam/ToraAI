// 在真实登录页核对界面语言、语言选择器和旧偏好的回退。
import assert from 'node:assert/strict';
import { existsSync, mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { chromium } from 'playwright-core';

const chrome = [process.env.TORA_CHROME_PATH, '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', '/usr/bin/google-chrome', '/usr/bin/chromium'].find((path) => path && existsSync(path));
if (!chrome) throw new Error('找不到 Chrome/Chromium，请设置 TORA_CHROME_PATH');
const testHome = mkdtempSync(join(tmpdir(), 'tora-multilingual-ui-'));
process.env.TORA_HOME = testHome;
const { startASAPIServer } = await import('../packages/core/src/asapi/server.js');
const server = await startASAPIServer({ port: 0 });
const browser = await chromium.launch({ headless: true, executablePath: chrome, args: ['--no-sandbox'] });
const base = `http://127.0.0.1:${server.address().port}`;
const languages = process.env.TORA_TEST_LANGUAGE === 'dynamic' ? [] : process.env.TORA_TEST_LANGUAGE ? [process.env.TORA_TEST_LANGUAGE]
  : ['zh', 'en-GB', 'en-US', 'zh-HK', 'zh-TW'];
const locale = (name) => JSON.parse(readFileSync(new URL(`../packages/desktop/frontend/src/i18n/locales/${name}.json`, import.meta.url), 'utf8'));

try {
  for (const language of languages) {
    const expected = locale(language);
    const context = await browser.newContext({ viewport: { width: 1100, height: 760 }, locale: 'en-US' });
    try {
      await context.addInitScript(({ language }) => {
        localStorage.setItem('tora:first-run:intro:v1', '1');
        localStorage.setItem('tora:first-run:tour:v1', '1');
        localStorage.setItem('tora:first-use-consent:v1', JSON.stringify({ terms: true, privacy: true, crossBorder: true }));
        localStorage.setItem('tora_language_preference', language);
        localStorage.removeItem('tora_auth_token');
        window.toraWindow = {
          isMaximized: () => false, onMaximizeChange: () => {},
          getSystemLocale: () => language, getRequiredUpdate: () => null, onRequiredUpdate: () => () => {}
        };
      }, { language });
      const page = await context.newPage();
      const errors = [];
      page.on('pageerror', (error) => errors.push(error.message));
      await page.goto(base, { waitUntil: 'domcontentloaded' });
      await page.locator('.tora-auth-form [data-auth-step="entry"]').waitFor({ state: 'visible', timeout: 15000 });
      assert.equal(await page.evaluate(() => document.documentElement.lang), language);
      assert.equal(await page.evaluate(() => document.documentElement.dir), 'ltr');
      await page.locator('.tora-auth-form h1').waitFor({ state: 'visible' });
      await page.getByRole('button', { name: expected.settings.general.language.title }).click();
      const dialog = page.getByRole('dialog', { name: expected.languageDialog.title });
      await dialog.waitFor({ state: 'visible' });
      const search = dialog.getByRole('searchbox', { name: expected.languageDialog.search });
      assert.equal(await search.isVisible(), true);
      assert.equal(await dialog.locator('button[aria-pressed]').count(), 5);
      await search.fill('日本語');
      assert.equal(await dialog.locator('button[aria-pressed]').count(), 0, `${language} 的跨语言搜索失效`);
      assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= document.documentElement.clientWidth), true,
        `${language} 出现横向溢出`);
      assert.deepEqual(errors, [], `${language} 页面脚本错误：${errors.join(' | ')}`);
      console.log(`${language}: 语言切换、登录页、搜索与布局通过`);
    } finally {
      await context.close();
    }
  }

  if (!process.env.TORA_TEST_LANGUAGE || process.env.TORA_TEST_LANGUAGE === 'dynamic') {
    const context = await browser.newContext({ viewport: { width: 1100, height: 760 }, locale: 'en-US' });
    try {
      await context.addInitScript(() => {
        localStorage.setItem('tora:first-run:intro:v1', '1');
        localStorage.setItem('tora:first-run:tour:v1', '1');
        localStorage.setItem('tora:first-use-consent:v1', JSON.stringify({ terms: true, privacy: true, crossBorder: true }));
        if (!localStorage.getItem('tora_language_preference')) localStorage.setItem('tora_language_preference', 'fr');
        localStorage.removeItem('tora_auth_token');
        window.toraWindow = {
          isMaximized: () => false, onMaximizeChange: () => {},
          getSystemLocale: () => 'en-US', getRequiredUpdate: () => null, onRequiredUpdate: () => () => {}
        };
      });
      const page = await context.newPage();
      await page.goto(base, { waitUntil: 'domcontentloaded' });
      await page.getByRole('button', { name: 'Language' }).click();
      const dialog = page.getByRole('dialog', { name: locale('en').languageDialog.title });
      await dialog.getByRole('searchbox', { name: 'Search languages' }).fill('Hong Kong');
      await dialog.getByRole('button', { name: /中國香港/ }).click();
      await dialog.waitFor({ state: 'hidden' });
      await page.waitForFunction(() => document.documentElement.lang === 'zh-HK');
      await page.locator('.tora-auth-form h1').waitFor();
      assert.equal(await page.evaluate(() => localStorage.getItem('tora_language_preference')), 'zh-HK');
      await page.reload({ waitUntil: 'domcontentloaded' });
      await page.waitForFunction(() => document.documentElement.lang === 'zh-HK');
      console.log('旧法语偏好回退到英语，从英语切换到繁体中文并在重启后保持：通过');
    } finally {
      await context.close();
    }
  }
} finally {
  await browser.close();
  server.closeAllConnections?.();
  await Promise.race([new Promise((resolve) => server.close(resolve)), new Promise((resolve) => setTimeout(resolve, 1000))]);
  rmSync(testHome, { recursive: true, force: true });
}
