// Build at most one retry hint from this run's observations. No workspace IO.
import { resolve } from 'node:path';
import { createHash } from 'node:crypto';
import { excerptChars } from '../context.js';
import { redact } from '../security.js';

function checkEvidence(output) {
  const lines = excerptChars(redact(output.split('\n[钩子补充]',1)[0]), 16000).split('\n').map(line => line.trim());
  const distinct = pattern => [...new Set(lines.filter(line => pattern.test(line)))];
  const cases = distinct(/^(?:FAILED |not ok \d+\b|[✖×]\s)/);
  const details = distinct(/^(?:E\s+\S|(?:[\w.]*Error|Exception):|(?:expected|actual)\s*[:=])/i);
  if (!cases.length && !details.length) return null;
  const example = lines.find(line => /\bexpected\s*=/.test(line));
  const selected = [...new Set([cases[0], example, ...details.slice(0,3)].filter(Boolean))];
  const summary = selected.map(line => excerptChars(line, 180)).join('\n');
  const totals = distinct(/^(?:\d+ (?:failed|passed|skipped)\b|(?:ℹ|#) (?:tests|fail|pass) \d+)/);
  const stable = [...cases, ...details, ...totals].join('\n').replace(/\b\d+(?:\.\d+)?\s*(?:ms|s)\b/g,'<time>');
  return { summary, signature: createHash('sha256').update(stable).digest('hex'), lines };
}

function location(lines, path, key) {
  const names = [key, path].filter(Boolean).map(value=>value.replaceAll('\\','/').replace(/^\.\//,''));
  for (let i = lines.length - 1; i >= 0; i--) {
    const line = lines[i].replaceAll('\\','/');
    for (const name of names) {
      const at = line.indexOf(name + ':');
      if (at < 0 || (at > 0 && !/[\s('"\[]/.test(line[at-1]) && !line.slice(0,at).endsWith('file://'))) continue;
      const number = /^(\d+)\b/.exec(line.slice(at + name.length + 1));
      if (number && Number.isSafeInteger(Number(number[1]))) return Number(number[1]);
    }
  }
  return null;
}

export function createEditRecovery() {
  let latestEdit, previousFailure, latestRead, activeFailure, noopFailure;
  let serial = 0, offered = false;

  function note(target, failure, focus, cause, context, mayUse) {
    if (offered || !mayUse('Read', target.path, target.key) || !mayUse('Edit', target.path, target.key)) return '';
    if (context.fileRevisions?.get(target.key) !== failure.edit.revision) return '';
    const line = failure.sourceLine || focus || 1;
    const start = Math.max(1, line - 2), end = line + 2;
    const ledger = context.fileReadRanges?.get(target.key);
    const page = latestRead?.path === target.key && ledger?.revision === latestRead.revision ? latestRead : null;
    const excerpt = page?.lines.filter(row => row.number >= start && row.number <= end).map(row=>row.text).join('\n');
    const read = excerpt ? '最近已显示的源码：\n' + excerpt :
      `请在当前版本 Read(path=${JSON.stringify(target.path)}, offset=${start}, limit=5)。`;
    offered = true;
    const caller = failure.firstFrame && failure.firstFrame !== failure.sourceLine ? `\n同一回溯也经过 ${target.path}:${failure.firstFrame}。` : '';
    return redact('[Covey Harness] ' + cause + '\n' +
      `最近失败的检查：${failure.command}\n${failure.summary}\n目标：${target.path}${failure.sourceLine || focus ? ':'+line : ''}\n` +
      read + caller + '\n若要修复这项失败，请对照输入、预期和实际行为，提交确有差异的 Edit；精确文本难以表达时，可先 Read 后用 ToolSearch 查找 EditLines。');
  }

  return {
    read(page) {
      if (offered || !page || page.evidence.end < page.evidence.start) return;
      if (latestEdit?.key === page.evidence.path && latestEdit.revision !== page.evidence.revision) {
        latestEdit = previousFailure = activeFailure = noopFailure = null;
      }
      const lines = [];
      for (const match of page.text.slice(0, 6000).matchAll(/^(\d+)\t([^\n]*)/gm)) {
        lines.push({number:Number(match[1]),text:match[1]+'\t'+excerptChars(match[2],180)});
      }
      latestRead = {path:page.evidence.path,revision:page.evidence.revision,lines};
    },
    observe({name,args,result,appliedEdit,check,repeats,context,mayUse}) {
      if (offered || !context.cwd) return '';
      const kind = result.meta?.failure?.kind;
      if (kind?.endsWith('-denied') || kind === 'file-changed' || kind === 'execution-unknown') {
        activeFailure = previousFailure = latestEdit = latestRead = null;
        return '';
      }
      const path = typeof args?.path === 'string' ? args.path : '';
      const key = path && resolve(context.sandboxRoots?.[0] ?? context.cwd, path);
      if (appliedEdit) {
        if (previousFailure && previousFailure.edit.key !== key) previousFailure = null;
        const fingerprint = name === 'Edit' && (args.old_string?.length || 0) + (args.new_string?.length || 0) <= 16384 ? createHash('sha256').update(JSON.stringify([
          args.old_string, args.new_string, args.start_line, args.end_line, args.replace_all === true,
        ])).digest('hex') : null;
        const revision = context.fileRevisions?.get(key);
        latestEdit = typeof revision === 'string' ? {path,key,fingerprint,serial:++serial,line:args.start_line,revision} : null;
        activeFailure = null;
        noopFailure = null;
        if (latestRead?.path === key) latestRead = null;
      } else if (check) {
        if (result.ok || !/^exit_code: [1-9]\d*\n/.test(result.result) || !latestEdit) {
          previousFailure = activeFailure = null;
          return '';
        }
        const evidence = checkEvidence(result.result);
        if (!evidence) { previousFailure = activeFailure = null; return ''; }
        const command = excerptChars(redact(args.command),220);
        const {lines,...diagnostic} = evidence;
        const sourceLine = location(lines,latestEdit.path,latestEdit.key);
        const firstFrame = sourceLine && location(lines.reverse(),latestEdit.path,latestEdit.key);
        const failure = {...diagnostic,command,sourceLine,firstFrame,edit:latestEdit,cwd:context.cwd};
        const previous = previousFailure;
        previousFailure = activeFailure = failure;
        const sameCheck = previous?.cwd === context.cwd && previous.command === command &&
          previous.signature === failure.signature && previous.edit.key === latestEdit.key;
        failure.persistedAcrossEdits = sameCheck && (previous.edit.serial !== latestEdit.serial || previous.persistedAcrossEdits);
        if (sameCheck && latestEdit.fingerprint && previous.edit.fingerprint === latestEdit.fingerprint &&
            previous.edit.serial !== latestEdit.serial) {
          return note(latestEdit,failure,latestEdit.line,'同一目标重复应用相同编辑后，同一检查仍报告相同失败。',context,mayUse);
        }
      } else if (name === 'Edit' && kind === 'edit-no-change' && activeFailure?.edit.key === key && activeFailure.cwd === context.cwd) {
        const repeated = repeats >= 2 && noopFailure?.signature === activeFailure.signature && noopFailure.command === activeFailure.command;
        noopFailure = activeFailure;
        if (repeated || activeFailure.persistedAcrossEdits) {
          return note({path,key},activeFailure,location([result.result],path,key),'相同编辑未改变文件，下面是当前版本的失败依据。',context,mayUse);
        }
      } else if (name === 'Bash' || (name !== 'Read' && name !== 'Grep' && name !== 'Glob' && name !== 'RepoMap' && name !== 'Edit')) {
        // An arbitrary command/tool may have changed either the source or the check.
        previousFailure = activeFailure = latestEdit = null;
      }
      return '';
    },
  };
}
