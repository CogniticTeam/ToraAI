// Isolated browser fixture for Desktop quotas, reset cards and App Store plans.
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { existsSync, mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { chromium } from 'playwright-core';

const chrome = [
  process.env.TORA_CHROME_PATH,
  '/usr/bin/google-chrome',
  '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
].find(path => path && existsSync(path));
if (!chrome) throw Error('Chrome is required for the subscription UI fixture');
const build = process.env.TORA_UI_TEST_BUILD;
const home = mkdtempSync(join(tmpdir(), 'tora-subscription-ui-'));
process.env.TORA_HOME = home;

let planId = null;
let desktopSubscription = null;
let remaining = 77;
let cardUsed = false;
let activeWork = true;
let overviewUnavailable = false;
const billingWrites = [];
const resetAttempts = [];
const cardID = 'f'.repeat(32);
const windowLimits = { pro: { fiveHour: 200, week: 900 }, max5: { week: 5500 } };

const quota = () => {
  const limits = windowLimits[planId];
  return {
    enabled: true, catalogRevision: 1, chatUnlimited: true,
    models: [{
      id: 'deepseek-flash', name: 'DeepSeek Flash', provider: 'deepseek', context: 1048576, maxOutput: 16384,
      modes: ['chat', 'work', 'tocode'], input_modalities: ['text', 'image'], efforts: ['low', 'high', 'max'],
      enabled: true, allowed: true, workAllowed: !!limits, minimumWorkPlan: 'pro',
    }],
    remainingPercent: limits ? remaining : 0,
    canUseAgent: !!limits && remaining > 0,
    workAllowed: !!limits,
    subscription: planId ? { planId, name: planId, expiresAt: '2099-01-01T00:00:00Z' } : null,
    windows: limits ? Object.entries(limits).map(([key, limitCredits]) => ({
      key, limitCredits, remainingPercent: remaining, availableCredits: Math.round(limitCredits * remaining / 100),
      resetAt: '2099-01-01T00:00:00Z',
    })) : [],
    availableCards: cardUsed ? 0 : 1,
    cards: [{ id: cardID, expires_at: 4070908800000, status: cardUsed ? 'used' : 'available' }],
    history: cardUsed ? [{ id: 'fixture-reset', card_id: cardID, created_at: Date.now() }] : [],
    serverTime: Date.now(),
  };
};

const cloud = createServer(async (req, res) => {
  const path = new URL(req.url, 'http://fixture').pathname;
  const json = (value, status = 200) => {
    res.writeHead(status, {
      'content-type': 'application/json',
      'access-control-allow-origin': '*',
      'access-control-allow-headers': 'authorization,content-type',
      'access-control-allow-methods': 'GET,POST,OPTIONS',
    });
    res.end(JSON.stringify(value));
  };
  if (req.method === 'OPTIONS') return json({});
  if (path === '/auth/me') return json({
    id: 11, username: 'subscription-fixture', email: 'subscription@fixture.invalid',
    subscription: desktopSubscription,
  });
  if (path === '/models') return json({ models: [] });
  if (path === '/tochat/quota' || path === '/quota/overview') {
    assert.equal(req.headers.authorization, 'Bearer subscription-fixture-token');
    return overviewUnavailable && path === '/quota/overview'
      ? json({ detail: 'Fixture quota error' }, 503)
      : json(quota());
  }
  if (path === '/quota/cards/use' && req.method === 'POST') {
    assert.equal(req.headers.authorization, 'Bearer subscription-fixture-token');
    let body = '';
    for await (const part of req) body += part;
    resetAttempts.push(JSON.parse(body).cardId);
    if (activeWork) return json({ code: 'busy' }, 400);
    assert.equal(cardUsed, false);
    cardUsed = true;
    remaining = 100;
    return json({ ok: true });
  }
  if (path === '/account/messages') return json({ messages: [], unread: 0 });
  if (path === '/account/events-ticket') {
    res.writeHead(503, { 'content-type': 'application/json' });
    return res.end('{}');
  }
  if (path.startsWith('/billing/') && req.method !== 'GET') billingWrites.push(path);
  json({});
});

let core, browser;
try {
  await new Promise(resolve => cloud.listen(0, '127.0.0.1', resolve));
  const cloudBase = 'http://127.0.0.1:' + cloud.address().port;
  const { startASAPIServer } = await import('../packages/core/src/asapi/server.js');
  core = await startASAPIServer({
    port: 0, ...(build ? { uiResources: () => ({ activeDirectory: build }) } : {}),
  });
  const base = 'http://127.0.0.1:' + core.address().port;
  browser = await chromium.launch({ headless: true, executablePath: chrome, args: ['--no-sandbox'] });
  const context = await browser.newContext({ locale: 'zh-CN', colorScheme: 'dark', viewport: { width: 1440, height: 1000 } });
  await context.addInitScript(({ base, cloudBase }) => {
    for (const [key, value] of Object.entries({
      server_url: base, username: 'subscription-fixture', tora_auth_token: 'subscription-fixture-token',
      tora_auth_username: 'subscription-fixture', tora_auth_email: 'subscription@fixture.invalid',
      tora_auth_api: cloudBase, tora_language_preference: 'zh',
      'tora:first-run:intro:v1': '1', 'tora:first-run:tour:v1': '1',
      'tora:first-use-consent:v1': JSON.stringify({ terms: true, privacy: true, crossBorder: true }),
    })) localStorage.setItem(key, value);
    window.toraWindow = {
      isMaximized: () => false, onMaximizeChange: () => () => {}, reportLanguage: () => {},
      reportTheme: () => {}, getSystemLocale: () => 'zh-CN', getRequiredUpdate: () => null, onRequiredUpdate: () => () => {},
    };
  }, { base, cloudBase });

  const page = await context.newPage();
  page.setDefaultTimeout(12000);
  if (build) {
    await page.route(base + '/assets/**', route => {
      const file = new URL(route.request().url()).pathname.slice('/assets/'.length);
      return route.fulfill({ path: resolve(build, 'assets', file) });
    });
  }
  const errors = [];
  page.on('pageerror', error => errors.push(error.message));
  await page.goto(base);
  await page.locator('[data-sidebar=footer]').waitFor();
  await page.getByTestId('account-menu-trigger').click();
  await page.getByTestId('open-quota').click();

  const panel = page.getByTestId('quota-page');
  await panel.getByText('Free', { exact: true }).waitFor();
  assert.equal(await panel.getByRole('progressbar').count(), 0);
  assert.equal(await panel.getByText('Pro 或更高档位可使用官方工作模型。').count(), 1);
  assert.equal(await panel.getByRole('button', { name: '使用重置卡' }).isEnabled(), false);

  await panel.getByRole('button', { name: '查看套餐' }).click();
  const plans = page.getByTestId('subscription-page');
  await plans.getByRole('heading', { name: '请从 App Store 订阅' }).waitFor();
  const chatPlus = plans.getByRole('row', { name: /Chat\+/ });
  assert.match(await chatPlus.innerText(), /\$8.00/);
  assert.match(await chatPlus.innerText(), /\$79.99/);
  const proPlan = plans.getByRole('row', { name: /^Pro/ });
  assert.match(await proPlan.innerText(), /5 小时/);
  const maxPlan = plans.getByRole('row', { name: /^Max\s/ });
  assert.match(await maxPlan.innerText(), /5,500 Credits/);
  assert.doesNotMatch(await maxPlan.innerText(), /5 小时/);
  assert.equal(await plans.getByText('30 天滚动额度').count(), 0);
  assert.equal(await plans.getByRole('button', { name: '通过爱发电订阅' }).count(), 0);
  await plans.getByRole('button', { name: '查看额度' }).click();
  await panel.getByText('Free', { exact: true }).waitFor();

  const refresh = () => panel.getByRole('button', { name: '刷新额度' }).click();
  planId = 'plus';
  await refresh();
  await panel.getByText('Chat+', { exact: true }).waitFor();
  assert.equal(await panel.getByRole('progressbar').count(), 0);

  planId = 'pro';
  await refresh();
  await panel.getByText('Pro', { exact: true }).waitFor();
  await panel.getByText('可用 693 / 900 Credits').waitFor();
  assert.equal(await panel.getByRole('progressbar', { name: '5 小时滚动额度' }).count(), 1);
  assert.equal(await panel.getByRole('progressbar', { name: '7 天滚动额度' }).count(), 1);
  assert.equal(await panel.getByText('30 天滚动额度').count(), 0);
  assert.equal(await panel.getByText(/下次额度释放/).count(), 2);

  const selectCard = () => panel.getByRole('button', { name: '使用重置卡' }).click();
  const confirmation = page.getByRole('dialog', { name: '使用重置卡' });
  await selectCard();
  await confirmation.getByRole('button', { name: '取消' }).click();
  assert.deepEqual(resetAttempts, []);

  await selectCard();
  await confirmation.getByRole('button', { name: '确认使用' }).click();
  await panel.getByRole('alert').getByText('请先结束正在运行的官方模型任务，再使用重置卡').waitFor();
  assert.equal(cardUsed, false);
  activeWork = false;
  await selectCard();
  await confirmation.getByRole('button', { name: '确认使用' }).click();
  await panel.getByText('额度已重置', { exact: true }).waitFor();
  await panel.getByText('可用 900 / 900 Credits').waitFor();
  assert.deepEqual(resetAttempts, [cardID, cardID]);
  await panel.getByText('历史记录').click();
  await panel.getByText('使用了重置卡').waitFor();

  planId = 'max5';
  remaining = 34;
  await refresh();
  await panel.getByText('可用 1,870 / 5,500 Credits').waitFor();
  assert.equal(await panel.getByRole('progressbar').count(), 1);
  assert.equal(await panel.getByRole('progressbar', { name: '7 天滚动额度' }).count(), 1);

  overviewUnavailable = true;
  await refresh();
  await panel.getByText('暂时无法读取最新额度，请刷新重试。').waitFor();
  overviewUnavailable = false;
  remaining = 42;
  await refresh();
  await panel.getByText('可用 2,310 / 5,500 Credits').waitFor();

  await page.getByRole('button', { name: '账号', exact: true }).click();
  await page.getByTestId('subscription-quota').getByRole('button', { name: '查看额度' }).click();
  await panel.getByText('可用 2,310 / 5,500 Credits').waitFor();
  await page.getByRole('button', { name: '返回 Covey', exact: true }).click();

  const receiveSubscription = async (tier, expiry) => {
    planId = tier;
    desktopSubscription = { planId: tier, source: 'app-store', expiresAt: expiry };
    await Promise.all([
      page.waitForResponse(response => response.url().includes('/auth/me?platform=desktop')),
      page.evaluate(() => window.dispatchEvent(new Event('focus'))),
    ]);
  };
  const celebrationMedia = [];
  page.on('request', request => {
    if (request.resourceType() === 'media') celebrationMedia.push(request.url());
  });
  const notice = page.getByTestId('desktop-subscription-celebration');
  await receiveSubscription('pro', '2099-01-01T00:00:00Z');
  await notice.getByText('订阅已生效').waitFor();
  await notice.getByText('Pro', {exact:true}).waitFor();
  const artwork = notice.locator('canvas');
  await page.waitForFunction(() => document.querySelector('.tora-subscription-celebration__art')?.dataset.motionPhase === 'playing');
  assert.equal(await artwork.getAttribute('data-confirmed'), null);
  const openingFrame = await artwork.evaluate(canvas => canvas.toDataURL());
  await page.waitForTimeout(1800);
  assert.equal(await artwork.getAttribute('data-motion-phase'), 'playing');
  assert.notEqual(await artwork.evaluate(canvas => canvas.toDataURL()), openingFrame);
  await page.waitForFunction(() => document.querySelector('.tora-subscription-celebration__art')?.dataset.motionPhase === 'settled',
    undefined, { timeout: 18000 });
  assert.equal(await artwork.getAttribute('data-confirmed'), 'true');
  const restingFrame = await artwork.evaluate(canvas => canvas.toDataURL());
  await page.waitForTimeout(200);
  assert.equal(await artwork.evaluate(canvas => canvas.toDataURL()), restingFrame);
  await notice.getByRole('button', {name:'关闭'}).click();
  await notice.waitFor({state:'hidden'});

  await receiveSubscription('pro', '2099-02-01T00:00:00Z');
  assert.equal(await notice.count(), 0);
  await page.emulateMedia({ reducedMotion: 'reduce' });
  await receiveSubscription('max5', '2099-02-01T00:00:00Z');
  await notice.getByText('Max', {exact:true}).waitFor();
  assert.equal(await notice.getAttribute('data-motion'), 'off');
  await page.waitForFunction(() => document.querySelector('.tora-subscription-celebration__art')?.dataset.motionPhase === 'settled');
  const staticFrame = await artwork.evaluate(canvas => canvas.toDataURL());
  await page.waitForTimeout(150);
  assert.equal(await artwork.evaluate(canvas => canvas.toDataURL()), staticFrame);
  await notice.getByRole('button', {name:'查看额度'}).click();
  await panel.getByText('Max', {exact:true}).waitFor();
  await notice.waitFor({state:'hidden'});
  assert.deepEqual(celebrationMedia, []);
  assert.deepEqual(billingWrites, []);
  assert.deepEqual(errors, []);
  console.log('Avatar and settings navigation, App Store plans, live quota windows, refresh, reset cards and subscription success motion passed.');
} finally {
  await browser?.close();
  const close = server => server && new Promise(resolve => {
    server.closeAllConnections?.();
    server.close(resolve);
  });
  await Promise.all([close(core), close(cloud)]);
  rmSync(home, { recursive: true, force: true });
}
