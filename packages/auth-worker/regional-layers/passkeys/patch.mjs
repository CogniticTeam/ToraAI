// Usage: node patch.mjs bundle/index.js  — wires tora-passkeys.mjs into the live router.
import {readFileSync,writeFileSync} from 'node:fs';
const file=process.argv[2];let source=readFileSync(file,'utf8');
if(source.includes('handleCoveyPasskeys'))throw new Error('already patched');
const importLine='import { handleCoveyPasskeys, isPasskeyPath } from "./tora-passkeys.mjs";\n';
const anchor='  if (p.startsWith("/auth/desktop-qr/")) {\n';
if(source.split(anchor).length!==2)throw new Error('route anchor not found exactly once');
source=importLine+source.replace(anchor,'  if (isPasskeyPath(p)) return handleCoveyPasskeys(request, env, { userFromRequest, createSession, hashPassword, timingSafeEqual, SESSION_TTL_MS });\n'+anchor);
writeFileSync(file,source);console.log('patched',file);
