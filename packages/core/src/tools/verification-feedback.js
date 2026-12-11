import { closeSync, constants, fstatSync, openSync, readSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { resolveInRoots } from '../security.js';
import { loadHooks, matcherMatches } from '../hooks.js';
import { langOf } from './repomap.js';
import { simpleCommandTokens } from './shell-argv.js';

export function isSourcePath(path) {
  if (typeof path !== 'string') return false;
  const language = langOf(path);
  return Boolean(language && language !== 'md') || /\.(?:html?|css|scss|sass|less|c|cc|cpp|cxx|h|hh|hpp|hxx)$/i.test(path);
}

// Inspect only the local manifest, never evaluate a project script or interpolate
// its contents into a command. Limit IO even for special or oversized files.
function packageTest(ctx, allowed) {
  if (!allowed('Read', {path:'package.json'})) return null;
  const manifest = resolveInRoots(join(ctx.cwd, 'package.json'), ctx.sandboxRoots);
  if (!manifest.ok || !allowed('Read', {path:manifest.path})) return null;
  // A normal Read might require a hook decision. Leave that inspection to the
  // regular tool path instead of executing a hook just to generate a hint.
  if (ctx.cfg.hooksEnabled !== false) {
    const trustProjectHooks = ctx.cfg.trustProjectHooks === true ||
      (Array.isArray(ctx.cfg.trustProjectHooksFor) && ctx.cfg.trustProjectHooksFor.includes(ctx.cwd));
    const { events } = loadHooks(ctx.cwd, { trustProjectHooks });
    if ([...(events.PreToolUse ?? []), ...(events.PostToolUse ?? [])].some(hook => matcherMatches(hook.matcher, 'Read'))) return null;
  }
  let fd;
  try {
    fd = openSync(manifest.path, constants.O_RDONLY | (constants.O_NOFOLLOW ?? 0) | (constants.O_NONBLOCK ?? 0));
    const stat = fstatSync(fd);
    if (!stat.isFile() || !stat.size || stat.size > 256 * 1024) return null;
    const buffer = Buffer.alloc(stat.size);
    if (readSync(fd, buffer, 0, stat.size, 0) !== stat.size) return null;
    const pkg = JSON.parse(buffer.toString('utf8'));
    if (typeof pkg.scripts?.test !== 'string' || !pkg.scripts.test.trim() || /no test specified/i.test(pkg.scripts.test)) return null;
    const manager = /^(npm|pnpm|yarn|bun)@/.exec(pkg.packageManager)?.[1] || 'npm';
    return manager + ' test';
  } catch { return null; }
  finally { if (fd !== undefined) closeSync(fd); }
}

export function codeCheckHint(path, ctx, previous, allowed) {
  const js = /\.(?:[cm]?[jt]sx?)$/i.test(path);
  const observed = previous?.cwd === ctx.cwd ? previous.command : '';
  const command = observed || (js && packageTest(ctx, allowed));
  const prefix = '[Covey Harness] 行为验证：修改前的检查不能验证这次改动。';
  if (command && allowed('Bash', {command})) return {
    text: prefix + '若任务允许，使用 Bash 运行 ' + command + '，检查当前改动。',
    nodeTest: Boolean(observed && previous.nodeTest),
  };
  return null;
}

export const zeroCaseGuidance = '若使用 node --test 验证且任务允许新增文件，可写 example.test.mjs，使用 node:test 的 test 和 node:assert/strict 断言真实输入及返回值，再运行指定命令。';

export function nodeDiscoveryNameHint(path) {
  if (typeof path !== 'string' || !/\.[cm]?js\.test$/i.test(path)) return '';
  const name = path.split(/[\\/]/).at(-1);
  return `[Covey Harness] node --test 默认不会收集 ${name}。若要自动发现，可使用 ${name.replace(/\.([cm]?js)\.test$/i, '.test.$1')}，再核对运行器列出的用例。`;
}

// Node emits TAP "# ..." or spec "ℹ ..." summaries. Sum suites when npm
// runs several commands, and never infer a test count from progress dots.
export function emptyNodeTestReason(output) {
  let tests = 0, passed = 0, skipped = 0, todo = 0, testLines = 0, passLines = 0;
  const result = output.split('\n[钩子补充]', 1)[0];
  if (/node:test run\(\) is being called recursively within a test file\. skipping running files\./i.test(result)) return 'runner-skipped';
  for (const match of result.matchAll(/^(?:#|ℹ)\s+(tests|pass|skipped|todo)\s+(\d+)\s*$/gm)) {
    const count = Number(match[2]);
    switch (match[1]) {
      case 'tests': tests += count; testLines++; break;
      case 'pass': passed += count; passLines++; break;
      case 'skipped': skipped += count; break;
      case 'todo': todo += count; break;
    }
  }
  if (testLines > 0 && testLines === passLines && passed === 0 && skipped + todo >= tests) return tests ? 'skipped' : 'zero';
  return null;
}

export const emptyNodeTestRun = output => Boolean(emptyNodeTestReason(output));

// Node counts a file that completes normally as one pass when it registers no
// subtests. Its report looks the same with or without top-level assertions.
export function fileOnlyNodeTestRun(output, argv, cwd) {
  if (argv?.[0] !== 'node' || argv[1] !== '--test' || !cwd) return false;
  const report = output.split('\n[钩子补充]', 1)[0].replace(/\x1b\[[0-9;]*m/g, '');
  const passed = Number(/^(?:ℹ|#)\s+pass\s+(\d+)\s*$/m.exec(report)?.[1]);
  if (!passed) return false;
  const labels = [];
  for (const line of report.split('\n')) {
    const spec = /^\s*[✔✓]\s+(.+?)\s+\([\d.]+(?:ms|s|µs)\)\s*$/.exec(line);
    const tap = /^\s*ok \d+ - (.+?)\s*$/.exec(line);
    if (spec) labels.push(spec[1]);
    else if (tap && !/\s+# (?:SKIP|TODO)\b/i.test(tap[1])) labels.push(tap[1]);
  }
  if (labels.length !== passed) return false;
  const targets = new Set(argv.slice(2).map(path => resolve(cwd, path)));
  return labels.every(label => targets.size
    ? targets.has(resolve(cwd, label))
    : /(?:^|[\\/])test[\\/].+\.[cm]?[jt]s$|(?:^|[.\-_\\/])test(?:[.\-_].*)?\.[cm]?[jt]s$/i.test(label));
}

// Only recognize standalone test/build invocations. An arbitrary shell
// command, pipeline, help screen or dry run can also return status zero.
export function verificationCommand(command) {
  const argv = simpleCommandTokens(command);
  if (!argv) return null;
  const [program, action, ...tail] = argv;
  if (['npm', 'pnpm', 'yarn', 'bun'].includes(program)) {
    if (!tail.length && (action === 'test' || (program !== 'npm' && action === 'build'))) return argv;
    return action === 'run' && tail.length === 1 && ['test', 'build'].includes(tail[0]) ? argv : null;
  }
  if ((program === 'node' && action === '--test') ||
      (['go', 'cargo', 'dotnet', 'swift'].includes(program) && ['test', 'build'].includes(action))) {
    return tail.every(arg => arg && !arg.startsWith('-')) ? argv : null;
  }
  const pytestArgs = program === 'pytest' ? argv.slice(1)
    : ['python', 'python3'].includes(program) && action === '-m' && tail[0] === 'pytest' ? tail.slice(1) : null;
  return pytestArgs?.every(arg => arg === '-q' || arg === '-v' || (arg && !arg.startsWith('-'))) ? argv : null;
}

export function isTestCommand(check) {
  return Boolean(check && (check[0] === 'pytest' || ['test', '--test'].includes(check[1]) ||
    (check[1] === 'run' && check[2] === 'test') || (check[1] === '-m' && check[2] === 'pytest')));
}
