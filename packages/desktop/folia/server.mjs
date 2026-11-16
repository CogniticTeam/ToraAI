import { createServer } from 'node:http';
import { mkdir, readFile, writeFile, readdir } from 'node:fs/promises';
import { createRequire } from 'node:module';
import { dirname, join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { randomBytes } from 'node:crypto';
import express from 'express';
import { createNeteaseRuntime } from './netease-runtime.mjs';

// Folia 使用独立进程、回环地址和数据目录；本服务没有 Tora 凭证桥或文件读取接口。
const root = dirname(fileURLToPath(import.meta.url));
const require = createRequire(import.meta.url);
const edgeHeaders = new Set(['connection','content-length','host','transfer-encoding']);
const cleanParameters = value => Object.fromEntries(Object.entries(value || {}).filter(([key]) =>
  !['__proto__','constructor','prototype','proxy','realIP','ip'].includes(key)));

export async function startFoliaServer({ port = 43127, parentOrigin, dataDirectory, providers } = {}) {
  if (!/^http:\/\/127\.0\.0\.1:\d+$/.test(parentOrigin || '')) throw Error('Invalid parent origin');
  if (!dataDirectory) throw Error('Missing music data directory');
  await mkdir(join(dataDirectory, 'temporary'), { recursive: true });
  process.env.TMPDIR = process.env.TEMP = process.env.TMP = join(dataDirectory, 'temporary');
  process.env.ENABLE_GENERAL_UNBLOCK = 'false';
  const secretPath = join(dataDirectory, 'qq-session-secret');
  let secret;
  try { secret = await readFile(secretPath, 'utf8'); }
  catch { secret = randomBytes(32).toString('hex'); await writeFile(secretPath, secret, { mode: 0o600, flag: 'wx' }); }
  process.env.QQ_SESSION_SECRET = secret;
  const app = express();
  app.disable('x-powered-by');
  let origin = '';
  app.use((req, res, next) => {
    if (req.headers.host !== new URL(origin).host) return res.status(403).end();
    if (req.headers.origin && req.headers.origin !== origin) return res.status(403).end();
    if ((req.path.startsWith('/api/') || req.path.startsWith('/netease/') || req.path.startsWith('/kugou/'))
      && req.headers['sec-fetch-site'] === 'cross-site') return res.status(403).end();
    // 禁止上游 handler 将本地音乐接口变成任意网页可读取的 CORS 接口。
    const setHeader = res.setHeader.bind(res);
    res.setHeader = (name, value) => /^(access-control-|set-cookie$)/i.test(name) ? res : setHeader(name, value);
    res.setHeader('Content-Security-Policy', `frame-ancestors ${parentOrigin}; object-src 'none'; base-uri 'self'`);
    res.setHeader('X-Content-Type-Options', 'nosniff');
    res.setHeader('Referrer-Policy', 'no-referrer');
    next();
  });
  app.get('/healthz', (_req, res) => res.json({ ok: true, service: 'tora-folia' }));
  app.get('/sw.js', (_req, res) => res.type('js').set('Cache-Control','no-store').sendFile(join(root,'embedded-sw.js')));
  app.get('/runtime-config.js', (_req, res) => res.type('js').set('Cache-Control','no-store')
    .send('window.__FOLIA_RUNTIME_CONFIG__={aiProvider:"openai",deployment:"docker"};'));
  app.get('/api/navidrome-preset', (_req, res) => res.json({ configured: false }));

  const musicProviders = new Map();
  let neteaseRuntime;
  async function musicProvider(name) {
    if (!musicProviders.has(name)) musicProviders.set(name, (async () => {
      if (providers?.[name]) return providers[name];
      const packageName = name === 'netease' ? '@neteasecloudmusicapienhanced/api' : 'kugoumusicapi';
      const api = require(packageName);
      if (name === 'netease') {
        const { getXeapiPublicKey } = require(packageName + '/util/xeapiKey');
        const { generateDeviceId } = require(packageName + '/util');
        neteaseRuntime = createNeteaseRuntime({ directory:join(dataDirectory,'temporary'), getPublicKey:getXeapiPublicKey, generateDeviceId });
      }
      const modules = await readdir(join(dirname(require.resolve(packageName)), 'module'));
      return new Map(modules.filter(file => file.endsWith('.js')).map(file =>
        ['/' + file.slice(0,-3).replaceAll('_','/'), api[file.slice(0,-3)]]));
    })());
    return musicProviders.get(name);
  }
  const jsonBody = express.json({ limit: '4mb' });
  const formBody = express.urlencoded({ extended: false, limit: '4mb' });
  for (const name of ['netease','kugou']) app.use('/' + name, jsonBody, formBody, async (req, res) => {
    if (!['GET','POST'].includes(req.method)) return res.sendStatus(405);
    try {
      const api = await musicProvider(name);
      const handler = api.get(req.path.replace(/\/$/, '') || '/');
      if (typeof handler !== 'function') return res.status(404).json({ code:404, message:'Unknown music endpoint' });
      if (name === 'netease' && req.path.replace(/\/$/, '') === '/song/url/v1' && neteaseRuntime) {
        // The module entry omits server startup: xeapi playback needs device and protocol initialization.
        global.deviceId = await neteaseRuntime.prepare();
      }
      const parameters = { ...cleanParameters(req.query), ...cleanParameters(req.body) };
      let timer;
      let response;
      try { response = await Promise.race([handler(parameters), new Promise((_, reject) => {
        timer = setTimeout(() => reject(Error('Music provider timed out')), 25000);
      })]); } finally { clearTimeout(timer); }
      const body = response.body ?? response;
      if (body && typeof body === 'object' && !Array.isArray(body) && response.cookie?.length && !body.cookie) body.cookie = response.cookie.join(';');
      const status = Number.isInteger(response.status) && response.status >= 200 && response.status < 600 ? response.status : 200;
      res.status(status).json(body);
    } catch (error) {
      const status = Number.isInteger(error.status) && error.status >= 400 && error.status < 600 ? error.status : 502;
      res.status(status).json(error.body || { code: status, message:'Music provider unavailable' });
    }
  });
  for (const [path, file] of [['generate-theme_openai','generate-theme_openai.js'], ['segment-lyrics','segment-lyrics.js'], ['qq','qq.js']]) {
    app.use('/api/' + path, express.raw({ type: () => true, limit: '4mb' }), async (req, res) => {
      try {
        const { default: handler } = await import(pathToFileURL(join(root, 'upstream-api', file)).href);
        const target = new URL(req.originalUrl, origin);
        if (path === 'qq') {
          const suffix = target.pathname.slice('/api/qq'.length) || '/';
          target.pathname = '/api/qq'; target.searchParams.set('path', suffix);
        }
        const headers = Object.fromEntries(Object.entries(req.headers).filter(([key]) => !edgeHeaders.has(key.toLowerCase())));
        const response = await handler(new Request(target, { method:req.method, headers,
          ...(!['GET','HEAD'].includes(req.method) && req.body?.length ? {body:req.body} : {}) }));
        res.status(response.status);
        response.headers.forEach((value, key) => { if (!edgeHeaders.has(key.toLowerCase())) res.setHeader(key, value); });
        res.end(Buffer.from(await response.arrayBuffer()));
      } catch { res.status(502).json({ error:'Music service unavailable' }); }
    });
  }
  for (const [path, file] of [['generate-theme','generate-theme.js'], ['lyric-proxy','lyric-proxy.js']]) {
    app.use('/api/' + path, jsonBody, async (req, res) => {
      try { const { default: handler } = await import(pathToFileURL(join(root, 'upstream-api', file)).href); await handler(req,res); }
      catch { if (!res.headersSent) res.status(502).json({ error:'Music service unavailable' }); }
    });
  }
  app.use(['/api','/netease','/kugou'], (_req, res) => res.status(404).json({ error:'Unknown music endpoint' }));
  app.use(express.static(join(root, 'dist'), { dotfiles:'deny', fallthrough:true, index:'index.html' }));
  app.use((req, res) => req.method === 'GET' && !req.path.includes('.')
    ? res.sendFile(join(root, 'dist','index.html')) : res.sendStatus(404));
  app.use((_error, _req, res, _next) => { if (!res.headersSent) res.status(400).json({ error:'Invalid music request' }); });
  const server = createServer(app);
  await new Promise((resolve, reject) => { server.once('error',reject); server.listen(port,'127.0.0.1',resolve); });
  origin = `http://127.0.0.1:${server.address().port}`;
  return { url:origin+'/', server, close:() => new Promise(resolve => { server.closeAllConnections(); server.close(resolve); }) };
}

if (process.send && process.argv[2] === '--tora-folia') {
  try {
    const service = await startFoliaServer(JSON.parse(process.argv[3]));
    process.send({ type:'ready', url:service.url });
    const stop = () => { void service.close().finally(() => process.exit(0)); };
    process.on('disconnect',stop); process.on('SIGTERM',stop); process.on('SIGINT',stop);
  } catch (error) { process.send({ type:'failed', code:error.code === 'EADDRINUSE' ? 'port-in-use' : 'start-failed' }); process.exit(1); }
}
