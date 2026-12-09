import {authError, authLimit, digest} from './auth-security.js';
import {handleGuestChat} from './guest-chat.js';

async function authorized(request, secret) {
  const supplied = request.headers.get('x-tora-web-guest-key') || '';
  if (typeof secret !== 'string' || !/^[a-f0-9]{64}$/.test(secret) || !/^[a-f0-9]{64}$/.test(supplied)) return false;
  const expected = await digest(secret);
  const actual = await digest(supplied);
  let difference = 0;
  for (let index = 0; index < expected.length; index++) {
    difference |= expected.charCodeAt(index) ^ actual.charCodeAt(index);
  }
  return difference === 0;
}

export async function handleWebGuestChat(request, env) {
  if (!await authorized(request, env.TORA_WEB_GUEST_SECRET)) {
    return authError('not_found', '接口不存在。', 404);
  }
  const visitor = request.headers.get('x-tora-web-guest-visitor');
  if (!visitor || !/^[a-f0-9]{64}$/.test(visitor)) {
    return authError('invalid_guest_source', '请求来源无效。', 400);
  }

  return handleGuestChat(request, env, {
    maxOutput: 2048,
    admit: async () =>
      await authLimit(env.DB, 'tochat-guest:visitor:' + visitor, 12, 60000) &&
      await authLimit(env.DB, 'tochat-guest:global', 120, 60000),
  });
}
