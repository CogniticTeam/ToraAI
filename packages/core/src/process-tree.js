// POSIX children get their own process group. Windows taskkill walks the live
// parent/child tree. Never signal an inherited group or a caller-supplied PID.
import { spawn } from 'node:child_process';
import { join } from 'node:path';

const owned = new WeakSet();

export function spawnOwnedProcess(command, args, options) {
  const proc = spawn(command, args, { ...options, detached: process.platform !== 'win32' });
  owned.add(proc);
  proc.once('close', () => owned.delete(proc));
  return proc;
}

export function signalOwnedProcessTree(proc, signal) {
  if (!proc?.pid || !owned.has(proc)) return false;
  const signalParent = () => {
    try { return owned.has(proc) && proc.kill(signal); } catch { return false; }
  };
  if (process.platform === 'win32') {
    // A numeric PID is no longer safe for taskkill after the parent exits.
    if (proc.exitCode !== null || proc.signalCode !== null) return false;
    try {
      const command = process.env.SystemRoot ? join(process.env.SystemRoot, 'System32', 'taskkill.exe') : 'taskkill';
      const killer = spawn(command, ['/PID', String(proc.pid), '/T', '/F'], { windowsHide: true, stdio: 'ignore' });
      killer.once('error', signalParent);
      killer.once('exit', code => { if (code !== 0) signalParent(); });
      killer.unref();
      return true;
    } catch { return signalParent(); }
  }
  try { process.kill(-proc.pid, signal); return true; }
  catch { return signalParent(); }
}
