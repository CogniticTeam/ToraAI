import { test } from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { acquireShell, disposeAllShells, normalizeShellCwd, runOnce, shellPath, shellCwdExpression } from '../src/tools/shell.js';

test('Windows Bash 不使用 cmd 的 POSIX 参数，MSYS 工作路径转换为原生路径', () => {
  const bash = 'C:\\Program Files\\Git\\bin\\bash.exe';
  assert.equal(shellPath('win32', { ProgramFiles: 'C:\\Program Files' }, path => path === bash), bash);
  assert.equal(shellPath('win32', { SHELL: 'D:\\Tools\\Git\\bin\\bash.exe' }, () => true), 'D:\\Tools\\Git\\bin\\bash.exe');
  assert.throws(() => shellPath('win32', { SHELL: 'cmd.exe' }, () => false), /Git for Windows/);
  assert.equal(normalizeShellCwd('/c/Users/test/中文项目', 'win32'), 'C:\\Users\\test\\中文项目');
  assert.equal(normalizeShellCwd('/d/', 'win32'), 'D:\\');
  assert.equal(normalizeShellCwd('/Users/test', 'darwin'), '/Users/test');
  assert.equal(shellCwdExpression('darwin', '/bin/bash'), '$PWD');
  assert.equal(shellCwdExpression('win32', bash, path => path.endsWith('usr\\bin\\cygpath.exe')), '$("C:/Program Files/Git/usr/bin/cygpath.exe" -m "$PWD")');
  assert.throws(() => shellCwdExpression('win32', bash, () => false), /cygpath/);
});

test('持久 Bash 回显 printf 时不把格式串当作结束标记', { skip: !existsSync('/bin/bash') }, async t => {
  const directory = mkdtempSync(join(tmpdir(), 'tora-shell-protocol-'));
  const previousShell = process.env.SHELL;
  process.env.SHELL = '/bin/bash';
  t.after(() => {
    disposeAllShells();
    if (previousShell === undefined) delete process.env.SHELL;
    else process.env.SHELL = previousShell;
    rmSync(directory, { recursive: true, force: true });
  });
  const shell = acquireShell(directory);
  // verbose 模式确定性模拟 Linux CI 的输入回显。
  assert.equal((await shell.run('set -v', 5000)).exitCode, 0);
  assert.equal((await shell.run('export TORA_PROTOCOL_VALUE=retained', 5000)).exitCode, 0);
  const moved = await shell.run('mkdir -p sub && cd sub', 5000);
  assert.equal(moved.exitCode, 0);
  assert.ok(moved.cwd.endsWith('/sub'));
  // 不带换行的普通输出也必须与标记正确分离。
  const printed = await shell.run('printf %s "$TORA_PROTOCOL_VALUE"', 5000);
  assert.equal(printed.exitCode, 0);
  assert.match(printed.output, /retained/);
  assert.equal((await shell.run('false', 5000)).exitCode, 1);
});

test('large Bash logs preserve the first diagnostic, final summary and actual exit status in both shell modes', { skip: !existsSync('/bin/bash') }, async t => {
  const { bashTool, canonicalToolName } = await import('../src/tools/builtin.js');
  const { createToolRegistry } = await import('../src/tools/registry.js');
  const directory = mkdtempSync(join(tmpdir(), 'tora-large-shell-'));
  const previousShell = process.env.SHELL;
  process.env.SHELL = '/bin/bash';
  t.after(() => {
    disposeAllShells();
    if (previousShell === undefined) delete process.env.SHELL;
    else process.env.SHELL = previousShell;
    rmSync(directory, { recursive: true, force: true });
  });
  writeFileSync(join(directory, 'noisy.cjs'), [
    "process.stdout.write('FIRST_DIAGNOSTIC\\n' + '日志🧪'.repeat(240000), () => {",
    "  setTimeout(() => { require('fs').appendFileSync('effects', 'x');",
    "    process.stdout.write('\\nFINAL_SUMMARY\\n'); process.exitCode = Number(process.argv[2]); }, 30);",
    "});",
  ].join('\n'));
  const registry = createToolRegistry([bashTool], canonicalToolName);
  for (const persistentShell of [true, false]) {
    for (const code of [0, 7]) {
      const ctx = { cwd: directory, persistentShell, permissionMode: 'bypass', archiveToolOutput: true };
      const result = await registry.invoke({ function: { name: 'Bash' } }, { command: 'node noisy.cjs ' + code }, ctx);
      assert.equal(result.ok, code === 0, result.result.slice(0, 120));
      assert.match(result.result, new RegExp('^exit_code: ' + code + '\\n'));
      assert.ok(result.result.includes('FIRST_DIAGNOSTIC'));
      assert.ok(result.result.includes('FINAL_SUMMARY'));
      assert.match(result.result, /已省略 \d+ 字符/);
      assert.ok(result.result.length < 201000);
      assert.ok(result.result.isWellFormed?.() ?? true);
      assert.doesNotMatch(result.result, /\uFFFD|命令超时/);
    }
  }
  assert.equal(readFileSync(join(directory, 'effects'), 'utf8'), 'xxxx');
});

test('one-shot shell distinguishes timeout, cancellation and a signalled process after output', { skip: process.platform === 'win32' }, async () => {
  const cwd = tmpdir();
  const term = await runOnce('kill -TERM $$', cwd, 5000);
  assert.equal(term.exitCode, null);
  assert.equal(term.timedOut, false);
  const timeout = await runOnce('printf started; exec sleep 5', cwd, 150);
  assert.equal(timeout.timedOut, true);
  assert.match(timeout.output, /started/);
  const controller = new AbortController();
  const pending = runOnce('printf started; exec sleep 5', cwd, 5000, controller.signal);
  const timer = setTimeout(() => controller.abort(), 150);
  try {
    const cancelled = await pending;
    assert.equal(cancelled.aborted, true); assert.equal(cancelled.timedOut, false);
  } finally { clearTimeout(timer); }
});
