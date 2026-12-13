// Usage: node patch.mjs bundle/index.js — wires tora-history-sync.mjs into the live router.
import { readFileSync, writeFileSync } from 'node:fs';
const file = process.argv[2];
let source = readFileSync(file, 'utf8');
if (source.includes('handleHistorySync')) throw new Error('already patched');
const anchor = '  if (isPasskeyPath(p)) return handleCoveyPasskeys(';
if (source.split(anchor).length !== 2) throw new Error('route anchor not found exactly once');
source = 'import { handleHistorySync, isHistorySyncPath } from "./tora-history-sync.mjs";\n' +
	source.replace(anchor, '  if (isHistorySyncPath(p)) return handleHistorySync(request, env, { userFromRequest, publishAccountEvent });\n' + anchor);
writeFileSync(file, source);
console.log('patched', file);
