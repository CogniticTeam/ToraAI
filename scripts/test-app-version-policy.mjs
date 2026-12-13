// node --test scripts/test-app-version-policy.mjs — Covey Desktop forced-update rule.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { checkDesktopVersionPolicy, compareVersions, requiredDesktopVersion } from '../packages/desktop/app-version-policy.js';

const policy = (fields = {}) => ({ platform: 'desktop', minimumVersion: null, requireLatest: true, latestVersion: null, message: null, ...fields });
const reply = (body, status = 200) => async () => new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json' } });

test('compares versions numerically', () => {
  assert.equal(compareVersions('1.1.10', '1.1.9'), 1);
  assert.equal(compareVersions('1.1', '1.1.0'), 0);
  assert.equal(compareVersions('v1.2.0-beta.1', '1.2'), 0);
  assert.equal(compareVersions('x', '1.0'), null);
});

test('requires the website version and the minimum', () => {
  assert.equal(requiredDesktopVersion('1.1.3', policy()), null, 'no latest set: nothing blocked');
  assert.equal(requiredDesktopVersion('1.1.3', policy({ latestVersion: '1.1.4' })), '1.1.4');
  assert.equal(requiredDesktopVersion('1.1.4', policy({ latestVersion: '1.1.4' })), null);
  assert.equal(requiredDesktopVersion('1.2.0', policy({ latestVersion: '1.1.4' })), null, 'newer local build');
  assert.equal(requiredDesktopVersion('1.1.3', policy({ latestVersion: '1.1.4', requireLatest: false })), null);
  assert.equal(requiredDesktopVersion('1.1.3', policy({ requireLatest: false, minimumVersion: '1.1.5', latestVersion: '1.1.4' })), '1.1.5');
  assert.equal(requiredDesktopVersion('1.1.3', policy({ minimumVersion: '1.1.4', latestVersion: '1.2.0' })), '1.2.0', 'newest wins');
  assert.equal(requiredDesktopVersion('1.1.3', policy({ latestVersion: 'garbage' })), null);
  assert.equal(requiredDesktopVersion('dev', policy({ latestVersion: '9.9' })), null);
});

test('checks the server and fails open', async () => {
  const services = ['https://a.invalid', 'https://b.invalid'];
  assert.deepEqual(await checkDesktopVersionPolicy({ installed: '1.1.3', services, fetcher: reply(policy({ latestVersion: '1.1.4', message: ' 请更新 ' })) }),
    { status: 'required', version: '1.1.4', message: '请更新' });
  assert.deepEqual(await checkDesktopVersionPolicy({ installed: '1.1.4', services, fetcher: reply(policy({ latestVersion: '1.1.4' })) }), { status: 'current' });
  assert.deepEqual(await checkDesktopVersionPolicy({ installed: '1.1.3', services, fetcher: async () => { throw new TypeError('offline'); } }), { status: 'unknown' });
  assert.deepEqual(await checkDesktopVersionPolicy({ installed: '1.1.3', services, fetcher: reply({ detail: 'Not Found' }, 404) }), { status: 'unknown' });
  // One service down, the other answers.
  const mixed = async url => url.startsWith('https://a.') ? Promise.reject(new TypeError('down')) : reply(policy({ latestVersion: '2.0' }))();
  assert.equal((await checkDesktopVersionPolicy({ installed: '1.1.3', services, fetcher: mixed })).version, '2.0');
});
