export const authJSON=(body,status=200)=>new Response(JSON.stringify(body),{status,headers:{'content-type':'application/json; charset=utf-8','access-control-allow-origin':'*','cache-control':'no-store'}});
export const authError=(code,detail,status=400)=>authJSON({code,detail},status);
export const randomToken=()=>Array.from(crypto.getRandomValues(new Uint8Array(32)),value=>value.toString(16).padStart(2,'0')).join('');
export async function digest(value){return Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',new TextEncoder().encode(value))),byte=>byte.toString(16).padStart(2,'0')).join('');}
export async function readAuthBody(request){
 const text=await request.text();if(new TextEncoder().encode(text).length>32768)throw new Error('AUTH_BODY_TOO_LARGE');
 try{const body=JSON.parse(text);return body&&typeof body==='object'&&!Array.isArray(body)?body:{};}catch{return{};}
}
export async function readBoundedJSONBody(request, maximum = 262144, { allowEmpty = false } = {}) {
  if (Number(request.headers.get('content-length')) > maximum) throw Error('body_too_large');
  const reader = request.body?.getReader();
  if (!reader) return {};
  const parts = [];
  let total = 0;
  try {
    while (true) {
      const { value, done } = await reader.read();
      if (done) break;
      total += value.byteLength;
      if (total > maximum) {
        await reader.cancel();
        throw Error('body_too_large');
      }
      parts.push(value);
    }
  } finally {
    reader.releaseLock();
  }
  if (total === 0 && allowEmpty) return {};
  const bytes = new Uint8Array(total);
  let offset = 0;
  for (const part of parts) {
    bytes.set(part, offset);
    offset += part.byteLength;
  }
  const body = JSON.parse(new TextDecoder().decode(bytes));
  if (!body || typeof body !== 'object' || Array.isArray(body)) throw Error('invalid_body');
  return body;
}
/** Atomic fixed window limit, keyed only by hashed account/IP identifiers. */
export async function authLimit(db,key,total=20,span=3600000){
 if(!Number.isFinite(span)||span<=0||span>3600000)throw new Error('INVALID_AUTH_LIMIT_WINDOW');
 const now=Date.now(),window=Math.floor(now/span)*span,id=await digest(key);
 // All auth windows are at most one hour. The covering index keeps each reclamation
 // to at most 128 expired keys; repeated traffic drains old backlogs faster than inserts.
 await db.prepare('DELETE FROM auth_flow_limits WHERE id IN (SELECT id FROM auth_flow_limits WHERE window<=? ORDER BY window LIMIT 128)').bind(now-3600000).run();
 const row=await db.prepare('INSERT INTO auth_flow_limits(id,window,total) VALUES(?,?,1) ON CONFLICT(id) DO UPDATE SET window=excluded.window,total=CASE WHEN auth_flow_limits.window=excluded.window THEN auth_flow_limits.total+1 ELSE 1 END RETURNING total').bind(id,window).first();
 return Number(row?.total)<=total;
}
// Both legacy and current auth routes share independent IP and canonical-account budgets.
export const authIPLimit=(db,request)=>authLimit(db,`auth-ip:${request.headers.get('cf-connecting-ip')||'local'}`,40);
export const authAccountLimit=(db,account)=>authLimit(db,`auth-account:${account}`,40);
export const authEmailDispatchAllowed=(db,request)=>authLimit(db,`email-dispatch-ip:${request.headers.get('cf-connecting-ip')||'local'}`,4,1000);

/** Reserve delivery, not the code itself: a failed resend must preserve the last valid issuance. */
export async function reserveEmailSend(db,email,purpose,cooldownIdentity=email){
 const now=Date.now(),cutoff=now-60000,id=await digest(`email-cooldown:${cooldownIdentity}:${purpose}`);
 const legacy=purpose==='signup'?' AND NOT EXISTS(SELECT 1 FROM verification_codes WHERE email=? AND sent_at>?)':'';
 const values=[id,now,email,purpose,cutoff,...(purpose==='signup'?[email,cutoff]:[]),cutoff];
 return await db.prepare('INSERT INTO auth_flow_limits(id,window,total) SELECT ?,?,1 WHERE NOT EXISTS(SELECT 1 FROM auth_email_codes WHERE email=? AND purpose=? AND sent_at>?)'+legacy+' ON CONFLICT(id) DO UPDATE SET window=excluded.window,total=1 WHERE auth_flow_limits.window<=? RETURNING id,window').bind(...values).first();
}
export const releaseEmailSend=(db,reservation)=>db.prepare('DELETE FROM auth_flow_limits WHERE id=? AND window=?').bind(reservation.id,reservation.window).run();

/** The legacy endpoints keep their original pool; it is never a login/reset proof. */
export async function consumeLegacyCode(db,email,code){
 const value=String(code).trim(),now=Date.now();
 if(!/^\d{6}$/.test(value))return false;
 const attempt=await db.prepare('UPDATE verification_codes SET attempts=attempts+1 WHERE email=? AND expires_at>? AND attempts<5 RETURNING code,sent_at').bind(email,now).first();
 if(!attempt||attempt.code!==value)return false;
 return await db.prepare('DELETE FROM verification_codes WHERE email=? AND code=? AND sent_at=? AND expires_at>? RETURNING email').bind(email,value,attempt.sent_at,Date.now()).first()||false;
}

export async function verifyEmailCode(db,email,purpose,code){
 const hash=await digest(`${purpose}:${email}:${String(code).trim()}`);
 // Reserve one of five guesses atomically before comparing, including concurrent requests.
 const attempt=await db.prepare('UPDATE auth_email_codes SET attempts=attempts+1 WHERE email=? AND purpose=? AND expires_at>? AND attempts<5 RETURNING code_hash,sent_at').bind(email,purpose,Date.now()).first();
 return attempt?.code_hash===hash?attempt:null;
}

export async function consumeEmailCode(db,email,purpose,code){
 const attempt=await verifyEmailCode(db,email,purpose,code);
 if(!attempt)return false;
 // Bind consumption to this exact issuance so a resend cannot be consumed by a stale attempt.
 return await db.prepare('DELETE FROM auth_email_codes WHERE email=? AND purpose=? AND code_hash=? AND sent_at=? AND expires_at>? RETURNING email,user_id').bind(email,purpose,attempt.code_hash,attempt.sent_at,Date.now()).first()||false;
}
