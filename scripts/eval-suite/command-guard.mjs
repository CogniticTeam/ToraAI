// The task's project test can be run through the desktop's ordinary Bash approval path.
import { readFileSync, realpathSync, statSync } from 'node:fs';
import { isAbsolute, relative, sep } from 'node:path';
import { simpleCommandTokens } from '../../packages/core/src/tools/shell-argv.js';

const testCommand = process.argv[2];
const command = String(JSON.parse(readFileSync(0, 'utf8')).tool_input?.command || '').trim();
const allowed = ['pwd', 'ls', 'ls -la', testCommand].includes(command);
let targeted = false;
if (!allowed && testCommand === 'node --test') {
  const argv = simpleCommandTokens(command);
  if (argv?.[0] === 'node' && argv[1] === '--test' && argv.length > 2) {
    const root = realpathSync(process.cwd());
    targeted = argv.slice(2).every(file => {
      if (!file || file.startsWith('-') || /[~*?\[\]#!\u0000-\u001f]/u.test(file) || isAbsolute(file)) return false;
      try {
        const path = realpathSync(file), rel = relative(root, path);
        return rel && rel !== '..' && !rel.startsWith('..' + sep) && !isAbsolute(rel) && statSync(path).isFile();
      } catch { return false; }
    });
  }
}
if (!allowed && !targeted) {
  const options = testCommand === 'node --test'
    ? 'node --test 或 node --test <已存在的工作区测试文件>。可在工作区写 *.test.mjs，使用 node:test 和 node:assert/strict。'
    : testCommand + '。';
  process.stdout.write(JSON.stringify({ decision: 'deny', reason: '评测允许的测试命令是 ' + options + '用 Read、Glob、Grep 查看项目文件。' }));
}
