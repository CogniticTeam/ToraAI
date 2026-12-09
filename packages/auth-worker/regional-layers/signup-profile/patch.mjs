// Patches the live bundle's email sign-up (/auth/signup) to save the username and profile photo
// that Desktop sends. Both stay optional on the server so older clients (iOS, web) keep working;
// Desktop requires them. Checks run before the email code is consumed.
// Usage: node patch.mjs <bundle/index.js>
import { readFileSync, writeFileSync } from 'node:fs';
const file = process.argv[2];
let src = readFileSync(file, 'utf8');
const swap = (from, to) => {
  const count = src.split(from).length - 1;
  if (count !== 1) throw new Error(`expected 1 match, found ${count}: ${from.slice(0, 80)}`);
  src = src.replace(from, to);
};
const emailTaken = 'if (purpose === "signup" && await env.DB.prepare("SELECT id FROM users WHERE email=?").bind(email).first()) return authError2("email_registered", "\\u8BE5\\u90AE\\u7BB1\\u5DF2\\u6CE8\\u518C\\uFF0C\\u8BF7\\u76F4\\u63A5\\u767B\\u5F55", 409);';
swap(emailTaken, `${emailTaken}
  // tora-signup-profile: optional username + profile photo sent by Desktop at sign-up.
  const signupName = purpose === "signup" && typeof body.username === "string" && body.username.trim() ? body.username.trim() : null;
  if (signupName && !/^[\\p{L}\\p{N}_-]{2,32}$/u.test(signupName)) return authError2("invalid_username", "\\u7528\\u6237\\u540D\\u9700\\u4E3A 2\\u201332 \\u4F4D\\u5B57\\u6BCD\\u3001\\u6570\\u5B57\\u3001\\u4E0B\\u5212\\u7EBF\\u6216\\u8FDE\\u5B57\\u7B26\\u3002");
  if (signupName && await env.DB.prepare("SELECT id FROM users WHERE username=?").bind(signupName).first()) return authError2("username_taken", "\\u8BE5\\u7528\\u6237\\u540D\\u5DF2\\u88AB\\u4F7F\\u7528\\uFF0C\\u8BF7\\u6362\\u4E00\\u4E2A\\u3002", 409);
  const signupAvatar = purpose === "signup" && typeof body.avatar === "string" && body.avatar ? body.avatar : null;
  if (signupAvatar && (!/^data:image\\/(png|jpeg|webp);base64,/.test(signupAvatar) || signupAvatar.length > 300000)) return authError2("invalid_avatar", "\\u5934\\u50CF\\u683C\\u5F0F\\u4E0D\\u652F\\u6301\\u6216\\u56FE\\u7247\\u8FC7\\u5927", 422);`);
swap('const result = await env.DB.prepare("INSERT INTO users(email,salt,hash,created_at) VALUES(?,?,?,?)").bind(email, salt, hash, createdAt).run();\n      user = { id: result.meta.last_row_id, email, username: null, created_at: createdAt, avatar: null };',
  'const result = await env.DB.prepare("INSERT INTO users(email,salt,hash,created_at,username,avatar) VALUES(?,?,?,?,?,?)").bind(email, salt, hash, createdAt, signupName, signupAvatar).run();\n      user = { id: result.meta.last_row_id, email, username: signupName, created_at: createdAt, avatar: signupAvatar };');
writeFileSync(file, src);
console.log('patched', file);
