import {authJSON} from './auth-security.js';
import {readOfficialCatalog, resolvedModels, channelApiKey} from './official-model-catalog.js';

// Product policy explicitly permits distributing the official shared key to logged-in
// devices. This endpoint only provisions credentials; user content goes to DeepSeek.
export async function handleDeepSeekDirect(request, env, user) {
  if (!user) return authJSON({detail:'请先登录'},401);
  if (user.banned) return authJSON({detail:'此账号目前不可用'},403);
  if (request.method !== 'GET') return authJSON({detail:'Method Not Allowed'},405);
  let key;
  try {
    const model = resolvedModels(await readOfficialCatalog(env))['deepseek-flash'];
    const url = new URL(model?.url || 'https://invalid/');
    if (!model?.enabled || !model.channel?.enabled || model.channel.deleted || env.TOCHAT_ENABLED === '0' ||
        url.protocol !== 'https:' || url.hostname !== 'api.deepseek.com' || (url.port && url.port !== '443')) {
      return authJSON({detail:'DeepSeek 官方直连渠道暂不可用'},503);
    }
    key = await channelApiKey(env, model.channel);
  } catch { return authJSON({detail:'DeepSeek 官方凭证暂不可用'},503); }
  if (typeof key !== 'string' || !key || key.length > 8192 || /\s|[\x00-\x1f\x7f]/.test(key)) {
    return authJSON({detail:'DeepSeek 直连服务暂未配置'},503);
  }
  const response = authJSON({api_key:key});
  response.headers.set('Cache-Control','private, no-store, max-age=0');
  response.headers.set('Pragma','no-cache');
  return response;
}
