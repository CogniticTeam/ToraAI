// Offline tests for the SSH secret rotation script: a temporary directory stands in for the server,
// shell commands stand in for the service restart and health check, and fake ssh/scp run locally.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { chmodSync, existsSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { FORBIDDEN, ROTATABLE } from './rotate-binding.mjs';

const script = fileURLToPath(new URL('./rotate-binding.mjs', import.meta.url));
const wrapper = fileURLToPath(new URL('./rotate-binding.sh', import.meta.url));
const ORIGINAL = { ADMIN_TOKEN_SHA256: 'a'.repeat(64), RESEND_API_KEY: 'old-resend-synthetic', OTHER: 'kept' };

function server(t) {
  const dir = mkdtempSync(join(tmpdir(), 'rotate-binding-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const bindings = join(dir, 'bindings.json');
  writeFileSync(bindings, JSON.stringify(ORIGINAL, null, 2) + '\n', { mode: 0o600 });
  const restarts = join(dir, 'restarts.log');
  // The "service" is healthy only while every value it reads starts with "good" or is unchanged.
  const healthCmd = `${JSON.stringify(process.execPath)} -e "const b=JSON.parse(require('fs').readFileSync(process.argv[1],'utf8'));process.exit(Object.entries(b).every(([k,v])=>v==='kept'||k==='ADMIN_TOKEN_SHA256'||v.startsWith('old-')||v.startsWith('good')||v.startsWith('-----'))?0:1)" ${JSON.stringify(bindings)}`;
  const env = { ...process.env, ROTATE_BINDINGS_FILE: bindings, ROTATE_RESTART_CMD: `echo restart >> ${JSON.stringify(restarts)}`,
    ROTATE_HEALTH_CMD: healthCmd, ROTATE_HEALTH_ATTEMPTS: '2', ROTATE_HEALTH_INTERVAL_MS: '0' };
  delete env.ROTATE_HEALTH_URL;
  const run = (args, input, extraEnv = {}) => spawnSync(process.execPath, [script, ...args], { input, encoding: 'utf8', env: { ...env, ...extraEnv } });
  const restartCount = () => existsSync(restarts) ? readFileSync(restarts, 'utf8').trim().split('\n').length : 0;
  const backups = () => readdirSync(dir).filter(name => name.startsWith('bindings.json.bak-'));
  const read = () => JSON.parse(readFileSync(bindings, 'utf8'));
  return { dir, bindings, env, run, restartCount, backups, read };
}
const mode = file => statSync(file).mode & 0o777;

test('a good value is backed up, written atomically with mode 600, restarted and checked; the value is never printed', t => {
  const s = server(t);
  const result = s.run(['RESEND_API_KEY'], 'good-new-resend-synthetic\n');
  assert.equal(result.status, 0, result.stderr);
  assert.deepEqual(s.read(), { ...ORIGINAL, RESEND_API_KEY: 'good-new-resend-synthetic' });
  assert.equal(mode(s.bindings), 0o600);
  const [backup] = s.backups();
  assert.ok(backup);assert.equal(mode(join(s.dir, backup)), 0o600);
  assert.deepEqual(JSON.parse(readFileSync(join(s.dir, backup), 'utf8')), ORIGINAL);
  assert.equal(s.restartCount(), 1);
  for (const secret of ['good-new-resend-synthetic', 'old-resend-synthetic']) assert.ok(!(result.stdout + result.stderr).includes(secret));
  assert.ok(!readdirSync(s.dir).some(name => name.endsWith('.tmp')), 'no temporary files left');
});

test('a value that fails the health check is rolled back automatically and the service restarted again', t => {
  const s = server(t);
  const result = s.run(['RESEND_API_KEY'], 'bad-resend-synthetic');
  assert.equal(result.status, 6, result.stderr);
  assert.match(result.stderr, /已回滚到原值/);
  assert.deepEqual(s.read(), ORIGINAL);
  assert.equal(mode(s.bindings), 0o600);
  assert.equal(s.restartCount(), 2);
  assert.ok(!result.stderr.includes('bad-resend-synthetic'));
});

test('a failing restart also rolls back, and a service that stays down is reported loudly', t => {
  const s = server(t);
  const failing = s.run(['RESEND_API_KEY'], 'good-x', { ROTATE_RESTART_CMD: 'exit 9' });
  assert.equal(failing.status, 7);assert.match(failing.stderr, /仍不健康/);
  assert.deepEqual(s.read(), ORIGINAL);
});

test('only whitelisted names can be rotated; the admin key and the encryption master key never', t => {
  const s = server(t);
  for (const name of [...FORBIDDEN, 'TURNSTILE_DEV_BYPASS', 'DB', 'NOT_A_SECRET']) {
    const result = s.run([name], 'good-value');
    assert.equal(result.status, 3, name);
  }
  for (const name of FORBIDDEN) assert.ok(!ROTATABLE.includes(name));
  assert.deepEqual(s.read(), ORIGINAL);assert.equal(s.backups().length, 0);assert.equal(s.restartCount(), 0);
});

test('dry run reads and validates the value but writes nothing and restarts nothing', t => {
  const s = server(t);
  const result = s.run(['RESEND_API_KEY', '--dry-run'], 'good-dry-run');
  assert.equal(result.status, 0, result.stderr);
  assert.match(result.stderr, /\[演练\]/);
  assert.deepEqual(s.read(), ORIGINAL);assert.equal(s.backups().length, 0);assert.equal(s.restartCount(), 0);
  assert.ok(!result.stderr.includes('good-dry-run'));
});

test('values are refused on the command line, when empty, multi-line, unchanged or malformed', t => {
  const s = server(t);
  assert.equal(s.run(['RESEND_API_KEY', 'good-on-argv'], '').status, 2);
  assert.equal(s.run(['RESEND_API_KEY'], '\n').status, 4);
  assert.equal(s.run(['RESEND_API_KEY'], 'good-a\ngood-b').status, 4);
  assert.equal(s.run(['RESEND_API_KEY'], 'old-resend-synthetic').status, 4);
  assert.equal(s.run(['RESEND_API_KEY'], ' good-padded').status, 4);
  assert.equal(s.run(['MOBILE_CHINA_RELAY_KEY', '--allow-new'], 'good-not-hex').status, 4);
  assert.deepEqual(s.read(), ORIGINAL);assert.equal(s.restartCount(), 0);
});

test('a missing variable needs --allow-new; multi-line keys are accepted from a pipe', t => {
  const s = server(t);
  const pem = '-----BEGIN PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY-----\n';
  assert.equal(s.run(['APPLE_PRIVATE_KEY'], pem).status, 3);
  const added = s.run(['APPLE_PRIVATE_KEY', '--allow-new'], pem);
  assert.equal(added.status, 0, added.stderr);
  assert.equal(s.read().APPLE_PRIVATE_KEY, pem.trimEnd());
});

test('the SSH wrapper uploads the script, passes only names and paths as arguments and streams the value over stdin', t => {
  const s = server(t), bin = join(s.dir, 'bin'), argvLog = join(s.dir, 'ssh-argv.log');
  spawnSync('mkdir', [bin]);
  // Fake ssh: log argv, drop options and the target, run the command locally with the same stdin.
  writeFileSync(join(bin, 'ssh'), `#!/bin/sh\nprintf '%s ' "$@" >> ${JSON.stringify(argvLog)}; echo >> ${JSON.stringify(argvLog)}\nwhile [ "$1" != "--" ]; do shift; done; shift; shift\nexec sh -c "$1"\n`);
  writeFileSync(join(bin, 'scp'), `#!/bin/sh\nwhile [ "$1" != "--" ]; do shift; done; shift\ncp "$1" "\${2#*:}"\n`);
  writeFileSync(join(bin, 'node'), `#!/bin/sh\nexec ${JSON.stringify(process.execPath)} "$@"\n`);
  for (const file of ['ssh', 'scp', 'node']) chmodSync(join(bin, file), 0o755);
  const env = { ...s.env, PATH: bin + ':' + process.env.PATH, ROTATE_SSH_TARGET: 'fixture-host', TMPDIR: s.dir };
  const result = spawnSync('sh', [wrapper, 'RESEND_API_KEY'], { input: 'good-wrapper-synthetic', encoding: 'utf8', env });
  assert.equal(result.status, 0, result.stderr);
  assert.equal(s.read().RESEND_API_KEY, 'good-wrapper-synthetic', result.stdout + result.stderr + readFileSync(argvLog, 'utf8'));
  assert.ok(!readFileSync(argvLog, 'utf8').includes('good-wrapper-synthetic'), 'value must not be an ssh argument');
  const calls = readFileSync(argvLog, 'utf8').trim().split('\n');
  assert.ok(calls.at(-1).includes('rm -rf'), 'remote temporary directory is cleaned up');
  assert.ok(calls[0].startsWith('-n') && calls.at(-1).startsWith('-n'), 'helper ssh calls do not read stdin');
  const refused = spawnSync('sh', [wrapper, 'ADMIN_TOKEN'], { input: 'good-x', encoding: 'utf8', env });
  assert.equal(refused.status, 3);
  const missing = spawnSync('sh', [wrapper, 'RESEND_API_KEY'], { input: 'good-x', encoding: 'utf8', env: { ...env, ROTATE_SSH_TARGET: '' } });
  assert.notEqual(missing.status, 0);
});
