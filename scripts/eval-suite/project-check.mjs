// Public workspace tests run in their own sandbox, in the calling Stop hook's
// process group, so cancelling the hook also stops its test descendants.
import { spawn } from 'node:child_process';
import { prepareShellSandbox } from '../../packages/core/src/tools/shell-sandbox.js';
import { buildChildEnv } from '../../packages/core/src/security.js';
import { CommandOutput } from '../../packages/core/src/tools/output.js';
import { emptyNodeTestRun } from '../../packages/core/src/tools/verification-feedback.js';

async function main() {
  const command = process.argv[2];
  if (!command) throw Error('缺少评测工作区测试命令');
  const sandbox = prepareShellSandbox(process.cwd(), {
    enabled: true, roots: [process.cwd()], networkAccess: false, scratchParent: process.argv[3],
  });
  try {
    const child = spawn(sandbox.executable, [...sandbox.args, '/bin/sh', '-c', command], {
      cwd: process.cwd(), env: buildChildEnv(process.env, sandbox.env), stdio: ['ignore', 'pipe', 'pipe'],
    });
    const capture = new CommandOutput();
    for (const stream of [child.stdout, child.stderr]) {
      stream.setEncoding('utf8').on('data', text => capture.append(text));
    }
    const code = await new Promise((resolve, reject) => {
      child.once('error', reject);
      child.once('close', resolve);
    });
    const { output } = capture.finish();
    if (code === null || [126, 127].includes(code)) {
      console.error('工作区测试未能正常启动或结束');
      process.exitCode = 3;
    } else if (code !== 0 || emptyNodeTestRun(output)) {
      if (code === 0) console.log('测试命令退出码为 0，但没有执行用例。请在工作区添加验证用户要求的测试，并用指定命令运行。');
      console.log(output);
      process.exitCode = 1;
    }
  } finally { sandbox.cleanup(); }
}

main().catch(error => {
  console.error('工作区测试环境不可用：' + error.message);
  process.exitCode = 3;
});
