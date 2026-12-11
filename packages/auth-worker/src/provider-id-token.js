function decodePart(value) {
  if (!/^[A-Za-z0-9_-]+$/.test(value)) throw new Error('invalid_token');
  return Uint8Array.from(atob(value.replaceAll('-', '+').replaceAll('_', '/')), char => char.charCodeAt(0));
}

export function fetchProvider(transport, url, options) {
  return typeof transport === 'function' ? transport(url, options) : transport.fetch(url, options);
}

export function identityTokenVerifier({ keysURL, issuers, defaultAudience }) {
  const caches = new WeakMap();

  async function loadKeys(fetcher) {
    try {
      const response = await fetchProvider(fetcher, keysURL, { redirect: 'manual', signal: AbortSignal.timeout(10000) });
      if (!response.ok) throw new Error('key_endpoint_error');
      const raw = await response.text();
      if (raw.length > 65536) throw new Error('key_response_too_large');
      const { keys } = JSON.parse(raw);
      if (!Array.isArray(keys) || !keys.length || keys.length > 20 || keys.some(key => !key || typeof key !== 'object')) {
        throw new Error('key_response_invalid');
      }
      const fetchedAt = Date.now();
      const maxAge = Number(/(?:^|,)\s*max-age=(\d+)/i.exec(response.headers.get('cache-control') || '')?.[1] ?? 3600);
      const age = Number(response.headers.get('age')) || 0;
      const expiresAt = fetchedAt + Math.max(0, Math.min(3600, maxAge - age)) * 1000;
      return { keys, fetchedAt, expiresAt };
    } catch {
      throw new Error('provider_unavailable');
    }
  }

  async function keyFor(kid, fetcher) {
    let cache = caches.get(fetcher);
    const now = Date.now();
    if (!cache || cache.expiresAt <= now || (!cache.keys.some(key => key.kid === kid) && now - cache.fetchedAt > 60000)) {
      // Keep resolved keys in the cache. An in-flight Worker fetch belongs to its request.
      cache = await loadKeys(fetcher);
      caches.set(fetcher, cache);
    }
    const key = cache.keys.find(key => key.kid === kid && key.kty === 'RSA' && key.alg === 'RS256' && (!key.use || key.use === 'sig'));
    if (!key) throw new Error('invalid_token');
    return crypto.subtle.importKey('jwk', key, { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' }, false, ['verify']);
  }

  return async function verifyIdentityToken(token, { audience = defaultAudience, nonceHash, createdAt = 0, fetcher = fetch } = {}) {
    if (typeof token !== 'string' || token.length > 16384 || typeof nonceHash !== 'string' || !nonceHash) throw new Error('invalid_token');
    const parts = token.split('.');
    if (parts.length !== 3) throw new Error('invalid_token');
    const decoder = new TextDecoder('utf-8', { fatal: true });
    const header = JSON.parse(decoder.decode(decodePart(parts[0])));
    const claims = JSON.parse(decoder.decode(decodePart(parts[1])));
    const now = Math.floor(Date.now() / 1000);
    if (header?.alg !== 'RS256' || typeof header.kid !== 'string' || !header.kid || header.kid.length > 128 ||
        !issuers.includes(claims?.iss) || claims.aud !== audience || claims.nonce !== nonceHash ||
        typeof claims.sub !== 'string' || !claims.sub || claims.sub.length > 255 ||
        !Number.isFinite(claims.exp) || claims.exp <= now || !Number.isFinite(claims.iat) ||
        claims.iat > now + 60 || claims.iat < Math.floor(createdAt / 1000) - 60 ||
        (claims.nbf !== undefined && (!Number.isFinite(claims.nbf) || claims.nbf > now + 60))) {
      throw new Error('invalid_token');
    }
    const key = await keyFor(header.kid, fetcher);
    if (!await crypto.subtle.verify('RSASSA-PKCS1-v1_5', key, decodePart(parts[2]), new TextEncoder().encode(parts[0] + '.' + parts[1]))) {
      throw new Error('invalid_token');
    }
    return claims;
  };
}
