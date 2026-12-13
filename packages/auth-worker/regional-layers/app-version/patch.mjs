// Usage: node patch.mjs bundle/index.js — wires tora-app-version.mjs into the live router.
// The public route goes in front of the signed-in /mobile/ handler; the admin route goes right
// after the existing admin key check (next to /admin/enforcement), so it inherits that check.
import { readFileSync, writeFileSync } from 'node:fs';
const file = process.argv[2];
let source = readFileSync(file, 'utf8');
if (source.includes('handleAppVersion')) throw new Error('already patched');

function insert(pattern, line, where) {
	const matches = [...source.matchAll(pattern)];
	if (matches.length !== 1) throw new Error(`${where} anchor found ${matches.length} times, expected once`);
	const at = matches[0].index + (where === 'before mobile' ? 0 : matches[0][0].length);
	source = source.slice(0, at) + line + source.slice(at);
}

insert(/^[ \t]*if ?\(p\.startsWith\(['"]\/mobile\/['"]\)\)/gm,
	'    if (isAppVersionPath(p)) return handleAppVersion(request, env);\n', 'before mobile');
insert(/^[ \t]*if ?\(p\.startsWith\(['"]\/admin\/enforcement['"]\)\) ?return handleAdminEnforcement\(request, ?env\);[^\n]*\n/gm,
	'      if (isAdminAppVersionPath(p)) return handleAdminAppVersion(request, env);\n', 'after admin');
source = 'import { handleAppVersion, handleAdminAppVersion, isAppVersionPath, isAdminAppVersionPath } from "./tora-app-version.mjs";\n' + source;
writeFileSync(file, source);
console.log('patched', file);
