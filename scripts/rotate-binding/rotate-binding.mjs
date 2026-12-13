#!/usr/bin/env node
// Rotate one secret in the self-hosted API's bindings file, on the server itself.
// Backup -> atomic write (mode 600, owner kept) -> restart -> health check -> automatic rollback on failure.
// The new value is read from the terminal (hidden) or from standard input; it is never an argument,
// never printed and never written anywhere except the bindings file. No host, path or service
// name is built in: everything comes from arguments or ROTATE_* environment variables.
import { spawnSync } from 'node:child_process';
import { closeSync, constants, realpathSync, copyFileSync, fchmodSync, fchownSync, fstatSync, fsyncSync, openSync, readFileSync, renameSync, statSync, unlinkSync, writeSync } from 'node:fs';
import { basename, dirname, join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

/** Secrets that may be rotated this way. Everything else is refused. */
export const ROTATABLE = Object.freeze([
  'RESEND_API_KEY', 'TURNSTILE_SECRET', 'GITHUB_CLIENT_SECRET', 'APPLE_CLIENT_SECRET', 'APPLE_PRIVATE_KEY',
  'AFD_TOKEN', 'AFD_WEBHOOK_KEY', 'DOUBAO_REALTIME_API_KEY', 'DOUBAO_REALTIME_ACCESS_TOKEN',
  'OPENAI_REALTIME_API_KEY', 'OPENAI_API_KEY', 'MESSAGE_TRANSLATION_API_KEY', 'ZHIPU_API_KEY',
  'MOBILE_CHINA_RELAY_KEY', 'POLL_FRAUD_SECRET', 'TORA_WEB_GUEST_SECRET', 'TORA_IOS_OPENAI_API_KEY',
  // Environment fallbacks of the model channels (the /admin channel key wins once it is set there).
  'DEEPSEEK_API_KEY', 'SHULIUYUN_API_KEY', 'SHULIUYUN_GPT_API_KEY', 'SHULIUYUN_CLAUDE_API_KEY',
  'SHULIUYUN_GROK_API_KEY', 'SHULIUYUN_GLM_API_KEY',
]);
/** Never rotatable remotely, even if someone adds them to the list above. */
export const FORBIDDEN = Object.freeze(['ADMIN_TOKEN', 'ADMIN_TOKEN_SHA256', 'MODEL_CATALOG_ENCRYPTION_KEY']);
const MULTILINE = new Set(['APPLE_PRIVATE_KEY']);
const FORMATS = { MOBILE_CHINA_RELAY_KEY: [/^[a-f0-9]{64}$/, '64 个小写十六进制字符'] };

class Failure extends Error { constructor(message, code = 1) { super(message); this.code = code; } }

const USAGE = `用法: rotate-binding.mjs <变量名> [选项]
  --bindings <文件>      bindings.json 路径（或 ROTATE_BINDINGS_FILE）
  --restart-cmd <命令>   重启服务的命令（或 ROTATE_RESTART_CMD）
  --health-url <URL>     健康检查地址，需返回 2xx（或 ROTATE_HEALTH_URL）
  --health-cmd <命令>    用命令做健康检查，退出码 0 为健康（或 ROTATE_HEALTH_CMD）
  --expect-edition <值>  健康检查 JSON 的 edition 必须等于此值（或 ROTATE_EXPECT_EDITION）
  --health-attempts <n>  最多检查次数，默认 20（或 ROTATE_HEALTH_ATTEMPTS）
  --health-interval <ms> 两次检查间隔毫秒，默认 1500（或 ROTATE_HEALTH_INTERVAL_MS）
  --allow-new            变量原本不存在时允许新增
  --dry-run              只校验和读取新值，打印计划，不写文件、不重启
新值从终端隐藏输入（输入两次），或从标准输入读取（管道）。`;

export function parseArgs(argv, env = process.env) {
  const options = {
    bindings: env.ROTATE_BINDINGS_FILE, restartCmd: env.ROTATE_RESTART_CMD, healthUrl: env.ROTATE_HEALTH_URL,
    healthCmd: env.ROTATE_HEALTH_CMD, expectEdition: env.ROTATE_EXPECT_EDITION,
    attempts: Number(env.ROTATE_HEALTH_ATTEMPTS || 20), interval: Number(env.ROTATE_HEALTH_INTERVAL_MS || 1500),
    allowNew: false, dryRun: false, name: undefined,
  };
  const valued = { '--bindings': 'bindings', '--restart-cmd': 'restartCmd', '--health-url': 'healthUrl', '--health-cmd': 'healthCmd',
    '--expect-edition': 'expectEdition', '--health-attempts': 'attempts', '--health-interval': 'interval' };
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === '--dry-run') options.dryRun = true;
    else if (arg === '--allow-new') options.allowNew = true;
    else if (arg === '-h' || arg === '--help') throw new Failure(USAGE, 0);
    else if (valued[arg]) { if (i + 1 >= argv.length) throw new Failure(arg + ' 需要一个值', 2); options[valued[arg]] = argv[++i]; }
    else if (arg.startsWith('-')) throw new Failure('未知选项 ' + arg + '\n' + USAGE, 2);
    else if (options.name) throw new Failure('只能指定一个变量名。新值不能写在命令行里，请在提示时输入或用管道传入。', 2);
    else options.name = arg;
  }
  for (const key of ['attempts', 'interval']) options[key] = Number(options[key]);
  if (!options.name) throw new Failure(USAGE, 2);
  if (FORBIDDEN.includes(options.name)) throw new Failure(options.name + ' 不允许远程更改。', 3);
  if (!ROTATABLE.includes(options.name)) throw new Failure(options.name + ' 不在可轮换白名单里。可轮换: ' + ROTATABLE.join(', '), 3);
  if (!options.bindings) throw new Failure('缺少 --bindings 或 ROTATE_BINDINGS_FILE', 2);
  if (!options.restartCmd) throw new Failure('缺少 --restart-cmd 或 ROTATE_RESTART_CMD', 2);
  if (!options.healthUrl && !options.healthCmd) throw new Failure('缺少 --health-url / --health-cmd（或对应环境变量）', 2);
  if (!Number.isInteger(options.attempts) || options.attempts < 1 || options.attempts > 600) throw new Failure('--health-attempts 无效', 2);
  if (!Number.isInteger(options.interval) || options.interval < 0 || options.interval > 60000) throw new Failure('--health-interval 无效', 2);
  return options;
}

export function validateValue(name, value) {
  if (typeof value !== 'string') throw new Failure('新值无效', 4);
  value = MULTILINE.has(name) ? value.replace(/\r\n/g, '\n').replace(/\n+$/, '') : value.replace(/\r?\n$/, '');
  if (!value.trim()) throw new Failure('新值为空，已取消。', 4);
  if (value.length > 16384 || value.includes('\0')) throw new Failure('新值过长或含非法字符。', 4);
  if (!MULTILINE.has(name) && /[\r\n]/.test(value)) throw new Failure(name + ' 只能是一行。', 4);
  if (value !== value.trim() && !MULTILINE.has(name)) throw new Failure('新值首尾有空白，请检查后重试。', 4);
  const format = FORMATS[name];
  if (format && !format[0].test(value)) throw new Failure(name + ' 必须是' + format[1] + '。', 4);
  return value;
}

export function readBindings(file) {
  let data;
  try { data = JSON.parse(readFileSync(file, 'utf8')); } catch (error) { throw new Failure('读不到或无法解析 bindings 文件（' + (error.code || 'JSON') + '）', 5); }
  if (!data || typeof data !== 'object' || Array.isArray(data) || Object.entries(data).some(([key, value]) => !/^[A-Z][A-Z0-9_]*$/.test(key) || typeof value !== 'string')) {
    throw new Failure('bindings 文件格式无效', 5);
  }
  return data;
}

/** Write `content` next to `target`, keep its owner, mode 600, fsync, then rename over it. */
export function atomicWrite(target, content, { uid, gid } = {}) {
  const temp = join(dirname(target), '.' + basename(target) + '.' + process.pid + '.' + Date.now() + '.tmp');
  const fd = openSync(temp, constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL, 0o600);
  try {
    fchmodSync(fd, 0o600);
    if (uid !== undefined && (uid !== fstatSync(fd).uid || gid !== fstatSync(fd).gid)) fchownSync(fd, uid, gid);
    writeSync(fd, content); fsyncSync(fd);
  } catch (error) { closeSync(fd); try { unlinkSync(temp); } catch {} throw error; }
  closeSync(fd);
  renameSync(temp, target);
  try { const dir = openSync(dirname(target), 'r'); try { fsyncSync(dir); } finally { closeSync(dir); } } catch {}
}

const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
function runShell(command, log) {
  const result = spawnSync('sh', ['-c', command], { stdio: ['ignore', 'pipe', 'pipe'], encoding: 'utf8', timeout: 120000 });
  if (result.status !== 0) log('  命令退出码 ' + (result.status ?? result.signal) + (result.stderr ? '：' + result.stderr.trim().split('\n').slice(-3).join(' / ') : ''));
  return result.status === 0;
}
async function healthy(options, log) {
  for (let attempt = 1; attempt <= options.attempts; attempt++) {
    if (attempt > 1) await sleep(options.interval);
    if (options.healthCmd) {
      if (spawnSync('sh', ['-c', options.healthCmd], { stdio: 'ignore', timeout: 30000 }).status === 0) return true;
      continue;
    }
    try {
      const response = await fetch(options.healthUrl, { redirect: 'manual', signal: AbortSignal.timeout(5000) });
      if (!response.ok) continue;
      if (options.expectEdition) { const body = await response.json().catch(() => ({})); if (body.edition !== options.expectEdition) continue; }
      return true;
    } catch {}
  }
  log('  健康检查 ' + options.attempts + ' 次都未通过');
  return false;
}

/** Hidden single-line prompt on the controlling terminal, asked twice. */
async function promptHidden(name, input, output) {
  const ask = label => new Promise((resolve, reject) => {
    output.write(label);
    let value = '';
    input.setRawMode(true); input.resume(); input.setEncoding('utf8');
    const done = (error, result) => { input.setRawMode(false); input.pause(); input.removeListener('data', onData); output.write('\n'); error ? reject(error) : resolve(result); };
    const onData = chunk => {
      for (const char of chunk) {
        if (char === '\r' || char === '\n') return done(null, value);
        if (char === '\u0003') return done(new Failure('已取消。', 130));
        if (char === '\u007f' || char === '\b') value = value.slice(0, -1);
        else if (char >= ' ') value += char;
      }
    };
    input.on('data', onData);
  });
  const first = await ask(`输入 ${name} 的新值（不回显）: `);
  const second = await ask('再输入一次确认: ');
  if (first !== second) throw new Failure('两次输入不一致，已取消。', 4);
  return first;
}
async function readAll(stream) { const chunks = []; for await (const chunk of stream) chunks.push(chunk); return Buffer.concat(chunks).toString('utf8'); }
export async function readNewValue(name, { input = process.stdin, output = process.stderr } = {}) {
  if (input.isTTY) {
    if (MULTILINE.has(name)) throw new Failure(name + ' 是多行值，请用管道传入，例如: cat key.p8 | …', 4);
    return promptHidden(name, input, output);
  }
  return readAll(input);
}

export async function rotate(options, value, { log = message => process.stderr.write(message + '\n'), now = new Date() } = {}) {
  const file = options.bindings;
  const original = readBindings(file);
  const exists = Object.hasOwn(original, options.name);
  if (!exists && !options.allowNew) throw new Failure(options.name + ' 目前不在 bindings 里；确实要新增请加 --allow-new。', 3);
  value = validateValue(options.name, value);
  if (exists && original[options.name] === value) throw new Failure('新值与当前值相同，没有改动。', 4);
  const stat = statSync(file);
  const stamp = now.toISOString().replace(/[-:]/g, '').replace(/\.\d+Z$/, 'Z');
  const backup = file + '.bak-' + stamp;
  if (options.dryRun) {
    log(`[演练] 将轮换 ${options.name}（${exists ? '替换现有值' : '新增'}），不会写入任何文件。`);
    log(`[演练] 1. 备份到 ${backup}（权限 600）`);
    log(`[演练] 2. 原子写入 ${file}（权限 600，保留属主 ${stat.uid}:${stat.gid}）`);
    log(`[演练] 3. 执行重启命令: ${options.restartCmd}`);
    log(`[演练] 4. 健康检查: ${options.healthCmd ? '命令 ' + options.healthCmd : options.healthUrl}${options.expectEdition ? '（edition=' + options.expectEdition + '）' : ''}，最多 ${options.attempts} 次`);
    log('[演练] 5. 检查失败则恢复备份、再次重启并检查。');
    return { status: 'dry-run', backup };
  }
  const raw = readFileSync(file);
  atomicWrite(backup, raw, { uid: stat.uid, gid: stat.gid });
  log(`已备份到 ${backup}`);
  atomicWrite(file, JSON.stringify({ ...original, [options.name]: value }, null, 2) + '\n', { uid: stat.uid, gid: stat.gid });
  log(`已写入新的 ${options.name}，正在重启服务…`);
  if (runShell(options.restartCmd, log) && await healthy(options, log)) {
    log(`完成：${options.name} 已轮换，服务健康。备份保留在 ${backup}，确认无误后可删除。`);
    return { status: 'rotated', backup };
  }
  log('新值未通过检查，正在自动回滚…');
  atomicWrite(file, raw, { uid: stat.uid, gid: stat.gid });
  const restarted = runShell(options.restartCmd, log), recovered = restarted && await healthy(options, log);
  if (recovered) throw new Failure(`已回滚到原值，服务恢复健康。${options.name} 没有更换；备份在 ${backup}。`, 6);
  throw new Failure(`已恢复原文件，但服务仍不健康，请立即 SSH 检查。原文件备份: ${backup}`, 7);
}

async function main() {
  const options = parseArgs(process.argv.slice(2));
  readBindings(options.bindings);
  const value = await readNewValue(options.name);
  await rotate(options, value);
}

const invokedDirectly = () => { try { return import.meta.url === pathToFileURL(realpathSync(resolve(process.argv[1]))).href; } catch { return false; } };
if (process.argv[1] && invokedDirectly()) {
  main().catch(error => {
    process.stderr.write((error instanceof Failure ? error.message : '出错: ' + (error.code || error.name)) + '\n');
    process.exit(error instanceof Failure ? error.code : 1);
  });
}
