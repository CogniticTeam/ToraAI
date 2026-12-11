// Second step of the signup-profile layer: the web (/auth/register) and provider
// (/auth/federated/register, used by iOS and Desktop after Apple/Google/QQ/GitHub sign-in)
// registration routes also accept and store an optional profile photo.
// Usage: node patch-register.mjs <bundle/index.js>
import { readFileSync, writeFileSync } from 'node:fs';
const file = process.argv[2];
let src = readFileSync(file, 'utf8');
const swap = (from, to) => {
  const count = src.split(from).length - 1;
  if (count !== 1) throw new Error(`expected 1 match, found ${count}: ${from.slice(0, 80)}`);
  src = src.replace(from, to);
};
const check = (name, fail) => `const ${name} = typeof body.avatar === "string" && body.avatar ? body.avatar : null;
    if (${name} && (!/^data:image\\/(png|jpeg|webp);base64,/.test(${name}) || ${name}.length > 300000)) return ${fail};`;
const invalid = (fn) => `${fn}("invalid_avatar", "\\u5934\\u50CF\\u683C\\u5F0F\\u4E0D\\u652F\\u6301\\u6216\\u56FE\\u7247\\u8FC7\\u5927", 422)`;

// Provider registration.
swap("const username = registrationUsername(body.username);\n  if (!username) return invalidUsername();\n  await ensureFederatedAuth(db);",
  `const username = registrationUsername(body.username);\n  if (!username) return invalidUsername();\n  // tora-signup-profile: optional profile photo.\n  ${check('avatar', invalid('authError'))}\n  await ensureFederatedAuth(db);`);
swap("db.prepare('INSERT INTO users(email,salt,hash,created_at,username) SELECT ?,?,?,?,? FROM federated_signups WHERE token_hash=? AND expires_at>?' + checkEmail)\n        .bind(accountKey, salt, hash, new Date(now).toISOString(), username, tokenHash, now, ...codeFields),",
  "db.prepare('INSERT INTO users(email,salt,hash,created_at,username,avatar) SELECT ?,?,?,?,?,? FROM federated_signups WHERE token_hash=? AND expires_at>?' + checkEmail)\n        .bind(accountKey, salt, hash, new Date(now).toISOString(), username, avatar, tokenHash, now, ...codeFields),");

// Web registration.
swap('if (password.length > 128) return bad("\\u5BC6\\u7801\\u8FC7\\u957F");\n    if (!await authIPLimit2(env.DB, request) || !await authAccountLimit2(env.DB, email))',
  `if (password.length > 128) return bad("\\u5BC6\\u7801\\u8FC7\\u957F");\n    // tora-signup-profile: optional profile photo.\n    ${check('registerAvatar', invalid('authError2'))}\n    if (!await authIPLimit2(env.DB, request) || !await authAccountLimit2(env.DB, email))`);
swap('"INSERT INTO users (email, salt, hash, created_at, username) VALUES (?, ?, ?, ?, ?)").bind(email, salt, hash, createdAt, username).run();',
  '"INSERT INTO users (email, salt, hash, created_at, username, avatar) VALUES (?, ?, ?, ?, ?, ?)").bind(email, salt, hash, createdAt, username, registerAvatar).run();');
swap('return json6({ token, email, username, createdAt, avatar: null });',
  'return json6({ token, email, username, createdAt, avatar: registerAvatar });');
writeFileSync(file, src);
console.log('patched', file);
