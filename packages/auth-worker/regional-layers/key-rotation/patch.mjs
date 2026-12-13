// Usage: node patch.mjs bundle/index.js — wires tora-key-rotation.mjs into the live bundle.
// 1) admin channel-key routes right after the admin key check (next to /admin/enforcement);
// 2) DeepSeek speech uses the DeepSeek channel key instead of env.DEEPSEEK_API_KEY;
// 3) iOS official models take their key from the owning channel (env as fallback).
// Every anchor must match exactly once or nothing is written.
import { readFileSync, writeFileSync } from 'node:fs';
const file = process.argv[2];
let source = readFileSync(file, 'utf8');
if (source.includes('tora-key-rotation.mjs')) throw new Error('already patched');

function replace(pattern, replacement, where) {
  const matches = [...source.matchAll(pattern)];
  if (matches.length !== 1) throw new Error(`${where}: anchor found ${matches.length} times, expected once`);
  const [match] = matches;
  source = source.slice(0, match.index) + (typeof replacement === 'function' ? replacement(match) : replacement) + source.slice(match.index + match[0].length);
}

replace(/^([ \t]*)if ?\(p\.startsWith\(['"]\/admin\/enforcement['"]\)\) ?return handleAdminEnforcement\(request, ?env\);[^\n]*\n/gm,
  match => match[0] + `${match[1]}if (isAdminKeyRotationPath(p, request.method)) return handleAdminKeyRotation(request, env);\n`, 'admin route');

// Speech: resolve the key once, after the method/path checks, then use it for the upstream call.
replace(/if ?\(!env\.DEEPSEEK_API_KEY\) return (failure\d*)\(("DeepSeek [^"]*"), 503\);/g,
  match => `let speechKey; try { speechKey = await officialSecret(env, "DEEPSEEK_API_KEY"); } catch { return ${match[1]}("DeepSeek \\u8BED\\u97F3\\u670D\\u52A1\\u6682\\u4E0D\\u53EF\\u7528\\uFF0C\\u8BF7\\u7A0D\\u540E\\u91CD\\u8BD5", 503); }\n  if (!speechKey) return ${match[1]}(${match[2]}, 503);`, 'speech key');
replace(/authorization: `Bearer \$\{env\.DEEPSEEK_API_KEY\}`/g, 'authorization: `Bearer ${speechKey}`', 'speech header');

// iOS: channel-backed keys for both the model list and chat (handleToChat reads model.channel).
replace(/const models = Object\.fromEntries\(\(edition === "china" \? china : global\)\.map\(\(model\) => \[model\.id, model\]\)\);/g,
  'const models = Object.fromEntries((await mobileModelsWithKeys(env, edition === "china" ? china : global)).map((model) => [model.id, model]));', 'mobile models');
replace(/\.filter\(\(model\) => env\.MOBILE_APP_ATTEST && env\[model\.secret\]\)/g,
  '.filter((model) => env.MOBILE_APP_ATTEST && model.keyAvailable)', 'mobile list');

source = 'import { handleAdminKeyRotation, isAdminKeyRotationPath, officialSecret, mobileModelsWithKeys } from "./tora-key-rotation.mjs";\n' + source;
writeFileSync(file, source);
console.log('patched', file);
