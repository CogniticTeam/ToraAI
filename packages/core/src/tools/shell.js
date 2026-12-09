// 持久 shell 会话：一条长驻 shell + 哨兵分隔符
//
// 为什么需要：`spawn(shell, ['-c', cmd])` 每次都是全新进程，`cd` / `export` /
// `source venv/bin/activate` 一律不保留，跨多步的构建流程根本走不通。
//
// 实现：长驻一条 `$SHELL -i`（加载用户 rc，所以 PATH/nvm/conda 都在），
// 每次执行把命令写进 stdin，再写一行哨兵 `printf '__TORA_DONE_<nonce>__%s|%s\n' "$?" "$PWD"`。
// 读到哨兵行即认为本次命令结束，同时拿到退出码与命令后的 $PWD
// （所以 `cd` 会真实影响后续所有工具的工作目录）。
//
// 失败兜底：shell 起不来 / 超时 / 进程死掉 → 自动回退一次性 spawn，
// 保证 Bash 工具在任何环境下都可用。
import { spawnOwnedProcess, signalOwnedProcessTree } from '../process-tree.js';
import { randomBytes } from 'node:crypto';
import { existsSync } from 'node:fs';
import { win32 } from 'node:path';
import { buildChildEnv } from '../security.js';
import { CommandOutput } from './output.js';
import { prepareShellSandbox, shellSandboxKey } from './shell-sandbox.js';

const DEFAULT_TIMEOUT = 120000;
/** 常驻 shell 实例（按 cwd 维度复用） */
const shells = new Map();

export function shellPath(platform = process.platform, env = process.env, exists = existsSync) {
  if (platform !== 'win32') return env.SHELL || (platform === 'darwin' ? '/bin/zsh' : '/bin/bash');
  // Bash 的持久会话协议不能发给 cmd.exe。Windows 使用 Git for Windows 的
  // Bash；找不到时明确报错，原生 cmd 仍可在内置终端使用。
  const candidates = [env.SHELL, ...[env.ProgramW6432, env.ProgramFiles, env['ProgramFiles(x86)'], 'C:\\Program Files'].filter(Boolean).map(root => win32.join(root, 'Git', 'bin', 'bash.exe')),
    env.LOCALAPPDATA && win32.join(env.LOCALAPPDATA, 'Programs', 'Git', 'bin', 'bash.exe')];
  const executable = candidates.find(path => path && /[\\/]bash\.exe$/i.test(path) && exists(path));
  if (!executable) throw new Error('Windows 的 Bash 工具需要 Git for Windows（包含 Bash）；请安装 Git，或通过 SHELL 配置 bash.exe 的完整路径。内置终端仍可运行 cmd.exe。');
  return executable;
}

export function normalizeShellCwd(cwd, platform = process.platform) {
  if (platform === 'win32' && /^\/[a-z](?:\/|$)/i.test(cwd)) return win32.normalize(`${cwd[1].toUpperCase()}:/${cwd.slice(3)}`);
  return cwd;
}

export function shellCwdExpression(platform, executable, exists = existsSync) {
  if (platform !== 'win32') return '$PWD';
  const directory = win32.dirname(executable);
  const converter = [win32.join(directory, 'cygpath.exe'), win32.join(directory, '..', 'usr', 'bin', 'cygpath.exe')].find(exists);
  if (!converter) throw new Error('Git for Windows 缺少 cygpath.exe，无法安全识别 Bash 工作目录');
  // /tmp 和 /usr 等 MSYS 挂载点不能仅靠 /c -> C: 字符串替换。
  return `$(${JSON.stringify(converter.replaceAll('\\', '/'))} -m "$PWD")`;
}

function spawnOptions(cwd, extraEnv = {}) {
  return {
    cwd,
    env: buildChildEnv(process.env, {
      // 让交互式 shell 别打提示符、别写历史、别用花哨的 zle 渲染，
      // 否则输出里会混进一堆控制字符。
      PS1: '', PS2: '', PROMPT: '', PROMPT2: '', RPROMPT: '',
      TERM: 'dumb', PROMPT_EOL_MARK: '', TORA_SHELL: '1', ...extraEnv
    }),
    stdio: ['pipe', 'pipe', 'pipe']
  };
}

/** 交互式 shell 的启动噪声（主题提示符、ANSI 序列、CR）都要洗掉 */
const ANSI_RE = /\u001b\[[0-9;?]*[ -/]*[@-~]|\u001b\][^\u0007]*\u0007|\u001b[=>]/g;

export function cleanShellOutput(s) {
  return String(s ?? '')
    .replace(ANSI_RE, '')
    .replace(/\r\n?/g, '\n')
    .replace(/\n{4,}/g, '\n\n\n');
}

/**
 * 关掉 shell 每次渲染提示符的钩子。
 * 单纯把 PS1 置空是不够的：oh-my-zsh / p10k / starship 这类主题是在
 * precmd 钩子里**每次**重设 PROMPT 的，所以必须把钩子清掉。
 */
const QUIET_PREAMBLE =
  'precmd_functions=(); preexec_functions=(); chpwd_functions=(); ' +
  "PROMPT=''; PS1=''; PS2=''; PROMPT2=''; RPROMPT=''; " +
  'unsetopt PROMPT_SP PROMPT_CR PROMPT_SUBST 2>/dev/null; unset HISTFILE\n';

class PersistentShell {
  constructor(cwd, sandbox = {}) {
    this.cwd = cwd;
    this.buf = '';
    this.pending = null;
    this.dead = false;
    this.cold = true;    // 首条命令用短超时探测：起不来就立刻回退一次性执行
    this.queue = Promise.resolve();
    const launch = prepareShellSandbox(cwd, sandbox);
    this.cleanupSandbox = launch.cleanup;
    try {
      const executable = shellPath();
      this.cwdExpression = shellCwdExpression(process.platform, executable);
      this.proc = spawnOwnedProcess(
        launch.executable || executable,
        launch.executable ? [...launch.args, executable, '-i'] : ['-i'],
        spawnOptions(cwd, launch.env)
      );
    } catch (error) { launch.cleanup(); throw error; }
    this.proc.stdout.setEncoding('utf8');
    this.proc.stderr.setEncoding('utf8');
    this.proc.stdout.on('data', (d) => this._onData(d));
    this.proc.stderr.on('data', (d) => this._onData(d));
    this.proc.stdin.on('error', () => this._die());
    this.proc.on('error', () => this._die());
    this.proc.on('exit', code => this._die(code));
    // 静音 rc 输出（含主题的 precmd 钩子）+ 固定提示符；同时把 cwd 拉到期望值
    this._write(QUIET_PREAMBLE);
    this._write(`cd ${JSON.stringify(cwd)} 2>/dev/null || true\n`);
  }

  _write(s) {
    try { this.proc.stdin.write(s); } catch { this._die(); }
  }

  _die(code) {
    this.dead = true;
    this.cleanupSandbox?.();
    if (this.pending) {
      clearTimeout(this.pending.timer);
      this.pending.cleanup?.();
      const dispatched = !this.cold;
      const knownExit = Number.isInteger(code);
      const notice = !dispatched ? '[shell 未就绪，将改用一次性执行]'
        : knownExit ? '[持久 shell 已退出，下次调用会启动新会话]'
        : '[shell 在运行期间断开，命令可能已执行。请先检查实际状态。]';
      const captured = this.pending.capture.finish(this.buf);
      this.pending.resolve({
        exitCode: knownExit ? code : -1,
        output: cleanShellOutput(captured.output) + '\n' + notice,
        truncated: captured.truncated,
        broken: true,
        dispatched,
        executionUnknown: dispatched && !knownExit,
      });
      this.pending = null;
    }
  }

  /** 丢弃当前缓冲（用于首次启动时吞掉 rc 的噪声输出） */
  _drain() {
    this.buf = '';
  }

  /** 底层执行：写命令 + 哨兵，等哨兵行返回 */
  _runRaw(command, timeoutMs, signal) {
    if (this.dead) return Promise.resolve({ broken: true, exitCode: -1, output: '' });
    if (signal?.aborted) {
      return Promise.resolve({ exitCode: -1, output: '[命令已被用户中止]', aborted: true });
    }
    const marker = `__TORA_DONE_${randomBytes(8).toString('hex')}__`;
    const capture = new CommandOutput();
    const completionPattern = new RegExp(marker + '(-?\\d+)\\|([^\\n]*)\\n');
    return new Promise((resolve) => {
      const timer = setTimeout(() => {
        if (this.pending?.marker !== marker) return;
        this.pending = null;
        this.dead = true;
        cleanup();
        // 命令可能挂住了（等 stdin / 死循环）：杀掉整条 shell，下次重建。
        signalOwnedProcessTree(this.proc, 'SIGKILL');
        const captured = capture.finish(this.buf);
        resolve({
          exitCode: -1,
          output: cleanShellOutput(captured.output) + `\n[命令超时 ${timeoutMs}ms，已终止 shell 会话]`,
          truncated: captured.truncated,
          timedOut: true,
          // 只有冷启动握手超时才让上层"改用一次性执行"；正常命令超时
          // 不该被重跑一遍（那会把一条慢命令执行两次）。
          broken: this.cold
        });
      }, Math.max(1000, timeoutMs));
      // 用户点停止：立即杀掉整条 shell 并收尾。不带 broken —— broken 会让
      // 上层用一次性执行把同一条命令重跑一遍，等于中止失效。
      const onAbort = () => {
        if (this.pending?.marker !== marker) return;
        clearTimeout(timer);
        this.pending = null;
        this.dead = true;
        cleanup();
        signalOwnedProcessTree(this.proc, 'SIGKILL');
        const captured = capture.finish(this.buf);
        resolve({
          exitCode: -1,
          output: cleanShellOutput(captured.output) + '\n[命令已被用户中止]',
          truncated: captured.truncated,
          aborted: true
        });
      };
      const cleanup = () => signal?.removeEventListener('abort', onAbort);
      this.pending = { marker, completionPattern, capture, resolve, timer, cleanup };
      if (signal?.aborted) { onAbort(); return; }
      signal?.addEventListener('abort', onAbort, { once: true });
      this._write(`${command}\nprintf '${marker}%s|%s\\n' "$?" "${this.cwdExpression}"\n`);
    });
  }

  /**
   * 执行一条命令。
   * 冷启动时先做一次握手（`:`），把 rc / 主题在首个提示符里吐出的噪声
   * 连同握手输出一起丢掉 —— 否则第一次调用的输出里会混进
   * `user@host dir %` 这类提示符。
   */
  run(command, timeoutMs, signal) {
    const result = this.queue.then(() => this._run(command, timeoutMs, signal));
    this.queue = result.catch(() => {});
    return result;
  }

  async _run(command, timeoutMs, signal) {
    if (signal?.aborted) return { exitCode: -1, output: '[命令已被用户中止]', aborted: true };
    if (this.dead) return { broken: true, exitCode: -1, output: '' };
    if (this.cold) {
      const warm = await this._runRaw(':', Math.min(timeoutMs, 8000), signal);
      if (warm.aborted) return warm;
      if (warm.timedOut || warm.broken) return warm; // 上层回退一次性执行
      this.cold = false;
    }
    return this._runRaw(command, timeoutMs, signal);
  }

  _onData(chunk) {
    this.buf += chunk;
    if (!this.pending) {
      // 没有等待中的命令时，缓冲只留最后一小段，避免无限增长
      if (this.buf.length > 8192) this.buf = this.buf.slice(-4096);
      return;
    }
    // 交互式 Bash 可能在 stderr 回显 printf 命令本身。只有实际输出的
    // 数字退出码 + 分隔符 + 完整行才是结束标记，不能解析 "%s|%s"。
    const completion = this.pending.completionPattern.exec(this.buf);
    if (!completion) {
      // Preserve enough contiguous input for a marker split across chunks,
      // including its following cwd. Previously this discarded the stdout prefix.
      const protocolWindow = 64 * 1024;
      if (this.buf.length > protocolWindow * 2) {
        this.pending.capture.append(this.buf.slice(0, -protocolWindow));
        this.buf = this.buf.slice(-protocolWindow);
      }
      return;
    }
    const idx = completion.index;
    const meta = completion[1] + '|' + completion[2];
    const captured = this.pending.capture.finish(this.buf.slice(0, idx));
    this.buf = this.buf.slice(idx + completion[0].length);

    const { resolve, timer, cleanup } = this.pending;
    this.pending = null;
    clearTimeout(timer);
    cleanup?.();

    const sep = meta.indexOf('|');
    const exitCode = Number(sep >= 0 ? meta.slice(0, sep) : meta);
    const pwd = normalizeShellCwd(sep >= 0 ? meta.slice(sep + 1).trim() : this.cwd);
    if (pwd) this.cwd = pwd;
    this.cold = false; // 握手成功：后续命令用完整超时
    resolve({
      exitCode: Number.isFinite(exitCode) ? exitCode : -1,
      output: cleanShellOutput(captured.output),
      cwd: pwd || this.cwd,
      truncated: captured.truncated
    });
  }

  dispose() {
    this._die();
    try { this.proc.stdin.end(); } catch { /* ignore */ }
    try { this.proc.kill('SIGTERM'); } catch { /* ignore */ }
    this.cleanupSandbox?.();
  }
}

/** 拿到（或创建）cwd 对应的常驻 shell */
export function acquireShell(cwd, sandbox = {}, owner = '') {
  const key = JSON.stringify([owner, shellSandboxKey(cwd, sandbox)]);
  let sh = shells.get(key);
  if (sh && !sh.dead) return sh;
  if (sh) shells.delete(key);
  try {
    sh = new PersistentShell(cwd, sandbox);
    sh.owner = owner;
    sh.initialCwd = cwd;
  } catch {
    return null;
  }
  shells.set(key, sh);
  return sh;
}

/** 用后即弃的 shell（持久模式不可用时回退） */
export function runOnce(command, cwd, timeoutMs, signal, sandbox = {}) {
  if (signal?.aborted) return Promise.resolve({ exitCode: -1, output: '[命令已被用户中止]', aborted: true, timedOut: false });
  const launch = prepareShellSandbox(cwd, sandbox);
  return new Promise((resolve) => {
    let proc;
    try {
      const shell = shellPath();
      proc = spawnOwnedProcess(launch.executable || shell,
        launch.executable ? [...launch.args, shell, '-c', command] : ['-c', command], {
          cwd, env: buildChildEnv(process.env, launch.env),
        });
    } catch (error) { launch.cleanup(); throw error; }
    const capture = new CommandOutput();
    let stopReason = null;
    const stop = reason => {
      if (stopReason) return;
      stopReason = reason;
      signalOwnedProcessTree(proc, 'SIGKILL');
      // An independently detached background service can inherit the pipes.
      // After cancellation its output no longer belongs to this command.
      proc.stdout.destroy();
      proc.stderr.destroy();
    };
    const onAbort = () => stop('aborted');
    const timer = timeoutMs > 0 ? setTimeout(() => stop('timeout'), timeoutMs) : null;
    signal?.addEventListener('abort', onAbort, { once: true });
    const onData = chunk => capture.append(chunk);
    proc.stdout.setEncoding('utf8').on('data', onData);
    proc.stderr.setEncoding('utf8').on('data', onData);
    let launchError;
    proc.on('error', error => { launchError = error; });
    proc.on('close', code => {
      clearTimeout(timer);
      signal?.removeEventListener('abort', onAbort);
      launch.cleanup();
      if (launchError) { resolve({ exitCode: -1, output: `执行失败: ${launchError.message}` }); return; }
      const { output: out, truncated } = capture.finish();
      const aborted = stopReason === 'aborted', timedOut = stopReason === 'timeout';
      resolve({
        exitCode: code,
        output: aborted ? `[命令已被用户中止]\n${out}` : timedOut ? `[命令超时 ${timeoutMs}ms，已终止]\n${out}` : out,
        truncated, timedOut, aborted,
      });
    });
  });
}

/** 关掉某目录的常驻 shell（工作目录变更 / 运行结束时调用） */
export function releaseShell(cwd, owner = '') {
  for (const [key, sh] of shells) {
    if (sh.owner === owner && (sh.initialCwd === cwd || sh.cwd === cwd)) { sh.dispose(); shells.delete(key); }
  }
}

export function disposeOwnerShells(owner) {
  for (const [key, sh] of shells) {
    if (sh.owner === owner) { sh.dispose(); shells.delete(key); }
  }
}

/** 关掉所有常驻 shell（进程退出保护） */
export function disposeAllShells() {
  for (const [, sh] of shells) sh.dispose();
  shells.clear();
}

let exitHookInstalled = false;
/** 进程退出时别留孤儿 shell */
export function installShellExitHook() {
  if (exitHookInstalled) return;
  exitHookInstalled = true;
  const bye = () => { try { disposeAllShells(); } catch { /* ignore */ } };
  process.once('exit', bye);
  process.once('SIGINT', () => { bye(); process.exit(130); });
}
