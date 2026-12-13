import {createSystemFontService} from './system-fonts.js';
import {createUIUpdater} from './ui-updates.js';
import {createUIUpdateController} from './ui-update-controller.js';
// Covey 桌面版主进程：启动本地 ASAPI 服务（agentscope 前端协议），加载构建好的前端
// 渲染层无任何 Node 集成（contextIsolation 默认开启）；前端通过 127.0.0.1 HTTP/SSE 通信，
// 与浏览器打开完全同构。preload 在页面脚本执行前预置本地服务连接，首屏只加载一次。
import { app, BrowserWindow, dialog, ipcMain, Menu, nativeTheme, net, Notification, safeStorage, shell, systemPreferences } from 'electron';
import electronUpdater from 'electron-updater';
import { join, dirname, basename, resolve } from 'node:path';
import { homedir } from 'node:os';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { readFileSync, writeFileSync, existsSync, mkdirSync, renameSync, lstatSync } from 'node:fs';
import { optimizePrompt } from './prompt-optimizer.js';
import { isAppUrl, normalizeExternalHttpUrl } from './navigation-security.js';
import { applicationMenuTemplate } from './application-menu.js';
import { normalizeNativeLanguage, nativeText } from './native-i18n.js';
import { createAccountMessageNotification } from './message-notifications.js';
import { desktopStorageName } from './brand-compat.js';
import { createWindowIpc } from './window-ipc.js';
import { createReleaseNotesService, releasePage, releaseVersion } from './release-notes.js';

import { approveCoveyRegion, DEFAULT_TORA_SERVICE, detectCoveyCountry } from './regional-service.js';
import { checkDesktopVersionPolicy } from './app-version-policy.js';
import { PASSKEY_SCHEME, parsePasskeyLink, passkeyLinkFromArgv } from './passkey-link.js';
import { nativePasskeysAvailable, runNativePasskey } from './native-passkeys.js';

app.setName(desktopStorageName(app.getPath('appData')));
const gotLock = app.requestSingleInstanceLock();
if (!gotLock) app.exit(0);

// covey://passkey links come back from the browser passkey page (see passkey-link.js).
// In development the protocol is registered to this Electron binary plus the app path.
if (gotLock) {
  if (process.defaultApp && process.argv.length >= 2) app.setAsDefaultProtocolClient(PASSKEY_SCHEME, process.execPath, [resolve(process.argv[1])]);
  else app.setAsDefaultProtocolClient(PASSKEY_SCHEME);
  app.on('open-url', (event, url) => {
    if (!url.toLowerCase().startsWith(`${PASSKEY_SCHEME}:`)) return;
    event.preventDefault();
    deliverPasskeyLink(parsePasskeyLink(url));
  });
}

const regionalCache = join(app.getPath('userData'), 'regional-service.json');
let storageEdition = null;
try {
  const { edition } = JSON.parse(readFileSync(regionalCache, 'utf8'));
  if (['china', 'global'].includes(edition)) storageEdition = edition;
} catch { /* Use the existing default storage location. */ }

async function confirmRegionalStartup() {
  const consentPath = join(app.getPath('userData'), 'region-consent-v1.json');
  let state = {};
  try { state = { ...JSON.parse(readFileSync(consentPath, 'utf8')) }; } catch { /* First launch. */ }
  const t = english => nativeText(app.getLocale(), english);
  const agreements = [t('Agree and continue'), t('Disagree and quit')];
  const pages = {
    cloudflareNotice: {
      message: t('Covey is using Cloudflare'),
      detail: t('Under the laws and regulations of your current region, we cannot offer Covey there. To improve your connection, Covey will switch to a Cloudflare edge node that connects to our database. This does not mean Covey officially supports your region.'),
      buttons: [t('Next and remind me every time'), t('Next and don’t remind me again')],
      cancelId: 0,
    },
    mainlandTransfer: {
      message: t('Covey Mainland China Cross-Border Data Transfer Agreement'),
      detail: t('We detected that you are in mainland China. To continue, you must agree to transfer your account data to Cognitic’s overseas database. We will keep your information confidential and will not use it for other purposes.'),
      buttons: agreements,
    },
    globalTransfer: {
      message: t('Covey Global Cross-Border Data Transfer Agreement'),
      detail: t('We detected that you are accessing Covey from outside Singapore. Cognitic stores your data on its servers in Singapore. You must agree to continue using Covey, or quit the app.'),
      buttons: agreements,
    },
    unverified: {
      message: t('Unable to verify the network region'),
      detail: t('Check your network connection and try again.'),
      buttons: [t('Retry'), t('Quit Covey')],
    },
  };
  return approveCoveyRegion({
    detect: () => detectCoveyCountry((url, options) => net.fetch(url, options)),
    state,
    save: next => {
      try {
        mkdirSync(dirname(consentPath), { recursive: true });
        const staging = consentPath + '.' + process.pid + '.tmp';
        writeFileSync(staging, JSON.stringify(next), { mode: 0o600 });
        renameSync(staging, consentPath);
      } catch (error) { console.warn('[region] Could not save the local choice:', error.code); }
    },
    prompt: async page => (await dialog.showMessageBox({
      title: 'Covey', type: 'none', noLink: true, defaultId: 0, cancelId: 1, ...pages[page],
    })).response,
  });
}

// A different network route still uses the previously selected local profile.
if (storageEdition) {
  const coreHome = process.env.TORA_HOME || join(homedir(), '.tora');
  process.env.TORA_HOME = join(coreHome, 'editions', storageEdition);
}


const __dirname = dirname(fileURLToPath(import.meta.url));

// 使用 Chromium 原生的刷新率同步和后台调度，支持高刷屏，同时避免无上限渲染耗电。

// 打包后的 core 被放入 resources/core；开发态仍直接加载工作区的 packages/core。
// 这样安装包不会依赖 app.asar 外的相对路径，且本地 `electron .` 调试保持不变。
const coreRoot = app.isPackaged ? join(process.resourcesPath, 'core') : join(__dirname, '..', 'core');
const { autoUpdater } = electronUpdater;
let coveyService;
let desktopStarted = false;
let startASAPIServer, setDesktopAccessBlocked, acquireUIUpdateLock, configureHistorySync;
let desktopPlugins, desktopMcpWorkshop, desktopAccessBlockReason, DesktopPluginError;
let clearBrowserDriver, setBrowserDriver, disconnectCodex;
let voiceStatus, transcribeSamples;

let win = null;
// A link that arrives before the window has loaded waits here for the renderer to ask.
let pendingPasskeyLink = null;
function deliverPasskeyLink(link) {
  if (!link) return;
  if (win && !win.isDestroyed()) {
    win.isMinimized() ? win.restore() : win.show();
    win.focus();
    if (!win.webContents.isLoading()) { win.webContents.send('passkey:return', link); return; }
  }
  pendingPasskeyLink = link;
}
let serverUrl = '';
let localServer = null;
let windowCreation = null;
let notificationLanguage = 'zh';
let uiUpdater=null,uiController=null,uiInitialization=null,uiTimersStarted=false;
const bundledUI=join(app.isPackaged?process.resourcesPath:join(__dirname,'..'),'desktop','frontend','dist');
const UI_UPDATE_FEED='https://cogniticteam.com/tora-updates/ui/stable.json';
async function initializeUIUpdates(){
 if(!app.isPackaged&&process.env.TORA_HOT_UI_DEV!=='1')return;
 if(!uiInitialization)uiInitialization=(async()=>{
  try{
   const html=readFileSync(join(bundledUI,'index.html'),'utf8'),build=Number(/name="tora-ui-build" content="(\d+)"/.exec(html)?.[1]||0);
   uiUpdater=createUIUpdater({directory:join(app.getPath('userData'),'ui-updates'),publicKey:readFileSync(join(__dirname,'assets','hot-ui-public-key.pem'),'utf8'),shellVersion:app.getVersion(),bundledDirectory:bundledUI,bundledBuild:build,feed:UI_UPDATE_FEED,fetcher:(url,init)=>net.fetch(url,{...init,credentials:'omit',bypassCustomProtocolHandlers:true})});
   await uiUpdater.initialize();uiController=createUIUpdateController({updater:uiUpdater,getWindow:()=>win,acquireLock:acquireUIUpdateLock});
  }catch(error){uiUpdater=null;console.warn('[ui-update] Initialization failed; using bundled UI:',error.message);}
 })();
 await uiInitialization;
}
async function checkUIUpdates(){
 await initializeUIUpdates();if(!uiUpdater)return {status:'disabled'};
 try{const state=await uiUpdater.check();uiController.request();return state;}
 catch(error){console.warn('[ui-update]',error.message);return {...uiUpdater.info(),status:'error'};}
}
function scheduleUIUpdates(){
 if(!uiUpdater||uiTimersStarted)return;uiTimersStarted=true;
 void checkUIUpdates();setInterval(()=>void checkUIUpdates(),6*60*60*1000).unref();
 setInterval(()=>uiController?.request(),30000).unref();
}
ipcMain.on('ui-updates:state',event=>{event.returnValue=isMainWindowSender(event)?uiController?.state()||null:null;});
ipcMain.handle('ui-updates:check',event=>isMainWindowSender(event)?checkUIUpdates():{status:'denied'});
ipcMain.handle('ui-updates:prepared',(event,nonce,ready)=>isMainWindowSender(event)?uiController?.prepared(nonce,ready===true):false);
ipcMain.handle('ui-updates:ready',async(event,version,nonce)=>{
  if(!isMainWindowSender(event))return false;
  const ready=await uiController?.ready(version,nonce);if(ready)console.info('[ui-update] Activated',version);return ready;
});
ipcMain.handle('ui-updates:failed',(event,version)=>isMainWindowSender(event)?uiController?.failed(version):false);
const activeMessageNotifications = new Set();

function isMainWindowSender(event) {
  return !!win && event.sender === win.webContents
    && (!event.senderFrame || event.senderFrame === win.webContents.mainFrame);
}

async function showNativeMessageNotification() {
  const notice = createAccountMessageNotification({ Notification, window: win, language: notificationLanguage });
  if (!notice) return { status: 'unsupported' };
  activeMessageNotifications.add(notice);
  notice.on('click', () => activeMessageNotifications.delete(notice));
  notice.on('close', () => activeMessageNotifications.delete(notice));
  const result = await new Promise(resolve => {
    let settled = false;
    const finish = status => {
      if (settled) return;
      settled = true;
      clearTimeout(timeout);
      resolve({ status });
    };
    const timeout = setTimeout(() => finish('unconfirmed'), 3000);
    timeout.unref?.();
    notice.once('show', () => finish('shown'));
    notice.once('failed', (_event, error) => {
      activeMessageNotifications.delete(notice);
      console.warn('[notifications] Native notification failed:', error);
      finish('failed');
    });
    try { notice.show(); }
    catch (error) {
      activeMessageNotifications.delete(notice);
      console.warn('[notifications] Native notification threw:', error);
      finish('failed');
    }
  });
  // close 在部分系统/超时场景并不保证触发；为最近通知保留引用，同时限制内存。
  if (activeMessageNotifications.size > 100) activeMessageNotifications.delete(activeMessageNotifications.values().next().value);
  return result;
}
const requestNativeMessageNotification = event => isMainWindowSender(event)
  ? showNativeMessageNotification() : { status: 'denied' };
ipcMain.handle('notifications:new-message', requestNativeMessageNotification);
ipcMain.handle('notifications:test', requestNativeMessageNotification);
const readSystemFonts = createSystemFontService();
ipcMain.handle('fonts:list', async (event, refresh) => {
  if (!isMainWindowSender(event)) return {status:'denied',families:[]};
  try { return {status:'ready',families:await readSystemFonts(refresh === true)}; }
  catch { return {status:'error',families:[]}; }
});

// preload 在页面脚本运行前同步读取 Electron 解析后的系统区域设置，供首次语言选择。
ipcMain.on('app:get-system-locale', (event) => {
  event.returnValue = app.getLocale();
});
ipcMain.on('app:get-version', (event) => {
  event.returnValue = app.getVersion();
});
ipcMain.on('app:quit', () => app.quit());

// macOS 和 Windows 均由 electron-updater 下载、校验并安装 GitHub Release。
// macOS 更新元数据不可用时，再通过公开 Release 检测新版并提供官网下载兜底。
// Installers and latest*.yml live on the official site (GitHub Releases are retired).
const UPDATE_FEED_URL = 'https://cogniticteam.com/downloads/';
const OFFICIAL_DOWNLOAD_URL = 'https://cogniticteam.com/products/tora/#download';
const UPDATE_INTERVAL_MS = 6 * 60 * 60 * 1000;
let updaterReady = false;
let updateCheckPromise = null;
let updateChecksScheduled = false;
let requiredUpdate = null;
const releaseNotesService = createReleaseNotesService({
  currentVersion: () => app.getVersion(),
  readState: () => JSON.parse(readFileSync(join(app.getPath('userData'), 'release-notes-state.json'), 'utf8')),
  writeState: state => writeFileSync(join(app.getPath('userData'), 'release-notes-state.json'), JSON.stringify(state)),
  fetchRelease: url => net.fetch(url, { credentials: 'omit', bypassCustomProtocolHandlers: true,
    headers: { Accept: 'application/vnd.github+json', 'User-Agent': `Covey/${app.getVersion()}` }, signal: AbortSignal.timeout(10_000) }),
});
const allowedReleaseVersion = value => {
  const version = releaseVersion(value ?? app.getVersion());
  return version && (version === app.getVersion() || version === requiredUpdate?.version) ? version : null;
};
ipcMain.handle('updates:release-notes', async (event, version) => {
  const allowed = allowedReleaseVersion(version);
  if (!isMainWindowSender(event) || !allowed) return null;
  const notes = await releaseNotesService.get(allowed);
  if (requiredUpdate?.version === allowed) publishRequiredUpdate({ releaseNotes: notes });
  return notes;
});
ipcMain.handle('updates:installed-notes', event => isMainWindowSender(event) && app.isPackaged ? releaseNotesService.installed() : null);
ipcMain.handle('updates:acknowledge-notes', (event, version) => isMainWindowSender(event) && releaseNotesService.acknowledge(version));
ipcMain.handle('updates:open-release', async (event, version) => {
  const allowed = allowedReleaseVersion(version);
  if (!isMainWindowSender(event) || !allowed) return false;
  const notes = await releaseNotesService.get(allowed);
  return openSafeExternal(notes?.url ?? releasePage(allowed));
});

function loadRequiredReleaseNotes(info) {
  const version = releaseVersion(info.version);
  if (!version) return;
  // Cache the GitHub updater feed immediately, even if the user restarts before REST returns.
  const immediate = releaseNotesService.prime?.(info);
  publishRequiredUpdate({ releaseNotes: immediate ?? { version, status: 'loading', notes: '', url: releasePage(version) } });
  void releaseNotesService.get(version, info, { refresh: !!immediate }).then(notes => {
    if (requiredUpdate?.version === version) publishRequiredUpdate({ releaseNotes: notes });
  });
}

function observeUpdateDownload(result) {
  // checkForUpdates 启动后台下载后立即返回；订阅 Promise 防止网络错误成为未处理拒绝。
  if (result?.downloadPromise) void result.downloadPromise.catch((error) => {
    console.warn('[updater] Background download failed:', error?.message || error);
    if (requiredUpdate?.status === 'downloading') publishRequiredUpdate({ status: 'error' });
  });
}

function publishRequiredUpdate(patch) {
  // 新下载、重试及终态不能沿用上一轮的速度和文件大小。
  if (patch.status && (patch.status !== 'downloading' || patch.percent === 0)) {
    patch = { bytesPerSecond: null, totalBytes: null, transferredBytes: null, progressAt: null, ...patch };
  }
  requiredUpdate = { ...requiredUpdate, ...patch };
  setDesktopAccessBlocked('update', '请更新 Covey 后继续使用');
  if (win && !win.isDestroyed()) win.webContents.send('updates:required', requiredUpdate);
}
function clearRequiredUpdate() {
  if (!requiredUpdate) return;
  requiredUpdate = null;
  setDesktopAccessBlocked('update', '');
  if (win && !win.isDestroyed()) win.webContents.send('updates:required', null);
}
ipcMain.on('updates:state', event => { event.returnValue = requiredUpdate; });
ipcMain.handle('updates:action', async (_event, action) => {
  if (!requiredUpdate) return;
  if (action === 'download') return openSafeExternal(OFFICIAL_DOWNLOAD_URL);
  if (action === 'quit') return app.quit();
  if (action === 'install' && requiredUpdate.status === 'ready' && ['darwin', 'win32'].includes(process.platform)) {
    autoUpdater.quitAndInstall(false, true);
  }
  if (action === 'retry' && requiredUpdate.status === 'error' && ['darwin', 'win32'].includes(process.platform)) {
    publishRequiredUpdate({ status: 'downloading', percent: 0 });
    try {
      const result = await autoUpdater.checkForUpdates();
      observeUpdateDownload(result);
      if (!result?.isUpdateAvailable) clearRequiredUpdate();
    }
    catch { publishRequiredUpdate({ status: 'error' }); }
  }
});

async function openSafeExternal(rawUrl) {
  let url;
  try {
    url = normalizeExternalHttpUrl(rawUrl);
  } catch (error) {
    console.warn('[navigation] Blocked external URL:', error instanceof Error ? error.message : error);
    return false;
  }
  try {
    await shell.openExternal(url);
    return true;
  } catch (error) {
    console.warn('[navigation] Failed to open external URL:', error instanceof Error ? error.message : error);
    return false;
  }
}

function compareVersions(left, right) {
  const parts = (version) => String(version || '')
    .replace(/^v/i, '')
    .split('-', 1)[0]
    .split('.')
    .map((part) => Number.parseInt(part, 10) || 0);
  const a = parts(left);
  const b = parts(right);
  for (let i = 0; i < Math.max(a.length, b.length); i += 1) {
    if ((a[i] || 0) !== (b[i] || 0)) return (a[i] || 0) > (b[i] || 0) ? 1 : -1;
  }
  return 0;
}

/** Reads the website's update feed directly when electron-updater cannot (for example, a broken download). */
async function checkMacForUpdateFallback() {
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), 10_000);
  let response;
  try {
    response = await fetch(UPDATE_FEED_URL + 'latest-mac.yml', {
      headers: { 'User-Agent': `Covey/${app.getVersion()}` }, cache: 'no-store', signal: controller.signal,
    });
  } finally {
    clearTimeout(timeout);
  }
  if (!response.ok) throw new Error(`更新服务返回 ${response.status}`);
  const feed = await response.text();
  const version = (/^version:\s*['"]?([^'"\s]+)/m.exec(feed)?.[1] || '').replace(/^v/i, '');
  if (!/^\d+\.\d+\.\d+$/.test(version)) throw new Error('更新服务返回的版本号无效');
  if (compareVersions(version, app.getVersion()) <= 0) {
    return { status: 'up-to-date', currentVersion: app.getVersion() };
  }
  return { status: 'available', version, url: OFFICIAL_DOWNLOAD_URL, currentVersion: app.getVersion(), releaseInfo: { version } };
}

function setupUpdater() {
  if (!['darwin', 'win32'].includes(process.platform) || !app.isPackaged || updaterReady) return;
  updaterReady = true;
  autoUpdater.autoDownload = true;
  autoUpdater.autoInstallOnAppQuit = false;
  autoUpdater.on('error', (error) => {
    console.warn('[updater] Update failed:', error?.message || error);
    if (requiredUpdate) publishRequiredUpdate({ status: 'error' });
  });
  autoUpdater.on('update-available', info => {
    publishRequiredUpdate({ version: info.version, status: 'downloading', percent: 0, platform: process.platform, releaseNotes: null });
    loadRequiredReleaseNotes(info);
  });
  autoUpdater.on('download-progress', progress => publishRequiredUpdate({
    status: 'downloading', percent: Math.round(progress.percent),
    bytesPerSecond: progress.bytesPerSecond, totalBytes: progress.total,
    transferredBytes: progress.transferred, progressAt: Date.now(),
  }));
  autoUpdater.on('update-downloaded', info => {
    publishRequiredUpdate({ version: info.version, status: 'ready', percent: 100, platform: process.platform });
    if (requiredUpdate.releaseNotes?.version !== info.version) loadRequiredReleaseNotes(info);
  });
}

async function checkDesktopForUpdate() {
  setupUpdater();
  if (!updaterReady) return { status: 'unavailable' };
  const result = await autoUpdater.checkForUpdates();
  observeUpdateDownload(result);
  if (!result?.isUpdateAvailable) {
    clearRequiredUpdate();
    return { status: 'up-to-date', currentVersion: app.getVersion() };
  }
  // autoDownload=true：后台下载完成后由 update-downloaded 提示重启安装。
  return { status: 'downloading', version: result.updateInfo?.version || '' };
}

// Server rule (forced update): the website has no update feed, so the server names the version that
// must be installed. Blocks with a download-from-website screen; any failure blocks nothing.
async function checkServerVersionPolicy() {
  const result = await checkDesktopVersionPolicy({
    installed: app.getVersion(),
    fetcher: (url, init) => net.fetch(url, { ...init, bypassCustomProtocolHandlers: true }),
  });
  lastPolicyCheck = Date.now();
  if (result.status === 'required') {
    if (requiredUpdate?.status !== 'manual' || requiredUpdate.version !== result.version || requiredUpdate.message !== result.message) {
      publishRequiredUpdate({ version: result.version, status: 'manual', platform: process.platform, message: result.message, percent: 0, releaseNotes: null });
    }
    return { status: 'available', version: result.version, url: OFFICIAL_DOWNLOAD_URL, currentVersion: app.getVersion() };
  }
  if (result.status === 'current' && requiredUpdate?.status === 'manual') clearRequiredUpdate();
  return null;
}
let lastPolicyCheck = 0;

async function checkForUpdates() {
  if (!app.isPackaged) return { status: 'development' };
  if (requiredUpdate && ['downloading', 'ready'].includes(requiredUpdate.status)) {
    return { status: requiredUpdate.status, version: requiredUpdate.version };
  }
  if (updateCheckPromise) return updateCheckPromise;
  updateCheckPromise = (async () => {
    try {
      const policy = await checkServerVersionPolicy();
      if (policy) return policy;
      if (['darwin', 'win32'].includes(process.platform)) return await checkDesktopForUpdate();
      return { status: 'unavailable' };
    } catch (error) {
      console.warn('[updater] Check failed:', error?.message || error);
      if (process.platform === 'darwin') {
        try {
          const fallback = await checkMacForUpdateFallback();
          if (fallback.status === 'available') {
            publishRequiredUpdate({ version: fallback.version, status: 'error', platform: 'darwin' });
            loadRequiredReleaseNotes(fallback.releaseInfo);
            return fallback;
          }
        } catch (fallbackError) {
          console.warn('[updater] macOS fallback check failed:', fallbackError?.message || fallbackError);
        }
      }
      return { status: 'error', message: error instanceof Error ? error.message : String(error) };
    } finally {
      updateCheckPromise = null;
    }
  })();
  return updateCheckPromise;
}

function scheduleUpdateChecks() {
  if (!app.isPackaged || updateChecksScheduled) return;
  updateChecksScheduled = true;
  void checkForUpdates();
  setInterval(() => { void checkForUpdates(); }, UPDATE_INTERVAL_MS).unref();
  // Like iOS returning to the foreground: re-check the server rule when Covey is brought back.
  app.on('browser-window-focus', () => {
    if (Date.now() - lastPolicyCheck > 10 * 60 * 1000) void checkForUpdates();
  });
}

ipcMain.handle('updates:check', async event => {
  if(!isMainWindowSender(event))return {status:'unavailable'};
  const ui=await checkUIUpdates(),shellResult=await checkForUpdates();
  if(['ready','applying'].includes(ui.status)&&['up-to-date','development'].includes(shellResult.status))return {status:'ui-ready'};
  return shellResult;
});

// 窗口原生背景 = 「加载页」：首帧渲染前用户看到的就是这块底色，必须跟深浅色。
// 取值与前端 index.css 的 --bg 保持一致（浅 #f7f7f7 / 深 #151515），转场无缝。
// 取值优先级（高 → 低）：
//   1. 上次会话渲染层上报的主题（userData/theme-cache.json）—— 主进程读不到
//      localStorage，但用户在应用内固定过的主题值得跨启动记住，二次启动零偏差；
//   2. 系统主题（nativeTheme）—— 首次启动 / 从未上报过时的最优猜测，与
//      index.html 内联脚本的 system 分支判断一致；
//   3. 渲染层主题就绪后上报实际深浅（win:set-background）—— 以渲染层为准，
//      并持久化进缓存供下次启动用。此后系统主题再变化沿用上报值，
//      避免把用户固定的主题冲掉。
const THEME_CACHE_FILE = () => join(app.getPath('userData'), 'theme-cache.json');
const readCachedDark = () => {
  try { return JSON.parse(readFileSync(THEME_CACHE_FILE(), 'utf8')).dark === true; }
  catch { return null; }
};
let reportedDark = null;
const winBackgroundFor = (dark) => (dark ? '#151515' : '#f7f7f7');

/**
 * 安装自定义应用菜单，替掉 Electron 默认菜单。
 *
 * 目的：禁止 ⌘R / Ctrl+R「重新载入页面」。默认菜单的视图项里有 reload
 * （⌘R/Ctrl+R）和 forceReload（⇧⌘R/Ctrl+Shift+R），误按会把整个应用重刷，
 * 打断正在跑的任务。macOS 下菜单快捷键在原生层就被消费，渲染层或
 * before-input-event 都拦不住，只能从菜单模板上把这两个 role 去掉。
 * 其余标准快捷键（⌘Q 退出、⌘C/⌘V 剪贴板、⌘W 关窗、⌘M 最小化）全部保留。
 */
function installApplicationMenu(language = app.getLocale()) {
  Menu.setApplicationMenu(Menu.buildFromTemplate(applicationMenuTemplate({
    language, isMac: process.platform === 'darwin',
    send: action => { if (!requiredUpdate && win && !win.isDestroyed()) win.webContents.send('app:menu-command', action); },
    checkUpdates: async () => {
      const result = await checkForUpdates();
      if (['available', 'downloading', 'ready'].includes(result.status)) return;
      const selected = normalizeNativeLanguage(language);
      const zh = selected === 'zh';
      await dialog.showMessageBox(win, { type: result.status === 'error' ? 'warning' : 'info', title: 'Covey',
		message: result.status === 'up-to-date' ? (zh ? '当前已是最新版本' : nativeText(selected, 'Covey is up to date'))
		  : result.status === 'development' ? (zh ? '开发版本不检查更新' : nativeText(selected, 'Updates are disabled in development'))
		  : (zh ? '暂时无法检查更新' : nativeText(selected, 'Unable to check for updates')),
      });
    },
    openWebsite: () => openSafeExternal('https://cogniticteam.com'),
    openDownloads: () => openSafeExternal(OFFICIAL_DOWNLOAD_URL),
    openLogs: () => shell.openPath(app.getPath('logs')),
    about: () => app.showAboutPanel(),
  })));
}

ipcMain.on('app:language', (_event, language) => {
  notificationLanguage = normalizeNativeLanguage(language);
  installApplicationMenu(notificationLanguage);
});
app.setAboutPanelOptions({ applicationName: 'Covey', applicationVersion: app.getVersion() });

async function createWindow() {
  await initializeUIUpdates();
  await uiController?.bootstrap();
  notificationLanguage = normalizeNativeLanguage(app.getLocale());
  installApplicationMenu(notificationLanguage);
  scheduleUpdateChecks();
  setDesktopAccessBlocked('account', '正在验证 Covey 账户');

  // Windows：设置 AppUserModelID，否则任务栏/通知归属到 electron.exe，
  // 图标和「固定到任务栏」都不会按 Covey 处理。
  if (process.platform === 'win32') {
    app.setAppUserModelId('com.cocode.desktop');
  }

  // macOS Dock 图标：开发模式（electron .）下 Electron 默认图标会被这个覆盖；
  // 打包后由安装器里的 icon.icns 决定，这里再设一次也无妨（所见即所得）。
  if (process.platform === 'darwin' && app.dock) {
    try { app.dock.setIcon(join(__dirname, 'assets', 'icon.png')); } catch { /* 图标缺失不阻塞启动 */ }
  }

  // 在本地端口启动 ASAPI 服务（含静态前端托管）。
  // 固定端口（默认 3210）保留按 origin 存储的主题和浏览器设置。
  // 地区同意记录由主进程存储，不依赖端口。
  // 3210 被占用（比如浏览器直连着 dev 服务）时退回随机端口，保证能启动。
  if (!localServer) {
    try {
      localServer = await startASAPIServer({ port: 3210, desktopMemory: true, desktopPlugins, desktopHarness: true, uiResources:()=>uiUpdater?.resources() });
    } catch (e) {
      if (e?.code !== 'EADDRINUSE') throw e;
      localServer = await startASAPIServer({ port: 0, desktopMemory: true, desktopPlugins, desktopHarness: true, uiResources:()=>uiUpdater?.resources() });
    }
  }
  const { port } = localServer.address();
  serverUrl = `http://127.0.0.1:${port}`;

  // 首选上次上报过的主题（用户固定的），没有缓存才跟系统。
  const initialDark = readCachedDark() ?? nativeTheme.shouldUseDarkColors;
  win = new BrowserWindow({
    width: 1440,
    height: 900,
    minWidth: 960,
    minHeight: 600,
    title: coveyService.edition ? 'Covey ' + (coveyService.edition === 'china' ? '中国版' : '海外版') : 'Covey',
    // Windows/Linux 任务栏与窗口图标（macOS 走下面的 app.dock.setIcon）。
    // Windows 正式格式是 .ico（多尺寸内嵌），Linux 用 PNG。
    icon: process.platform === 'win32'
      ? join(__dirname, 'assets', 'icon.ico')
      : join(__dirname, 'assets', 'icon.png'),
    backgroundColor: winBackgroundFor(initialDark),
    // macOS 普通窗口隐藏系统标题栏，原生窗口按钮留在侧栏标题区。
    ...(process.platform === 'darwin'
      ? { titleBarStyle: 'hidden', trafficLightPosition: { x: 16, y: 18 } }
      : {}),
    webPreferences: {
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: true,
      // 隐藏或最小化时允许 Chromium 节流；模型生成和工具任务由主进程/core 继续运行。
      backgroundThrottling: true,
      // 禁用 DevTools：屏蔽 F12 / Cmd+Opt+I / Ctrl+Shift+I 等快捷键，
      // 同时让 webContents.openDevTools() 调用失效（发布形态要求）。
      devTools: false,
      preload: join(__dirname, 'preload.cjs'),
      ...(storageEdition ? { partition: 'persist:tora-' + storageEdition } : {}),
      // 内置浏览器（右侧「浏览器」面板）需要 <webview>。注意这**只**给宿主页面
      // 开了"能创建 webview 元素"的权限；webview 自身的能力在下面的
      // will-attach-webview 里被显式收窄（无 preload、无 Node）。
      webviewTag: true
    }
  });

  // 窗口状态桥：渲染层据此决定 Covey 标题是否给红绿灯让位
  const windowIpc = createWindowIpc(ipcMain);
  windowIpc.on('account:service', (event) => { event.returnValue = coveyService; });
  windowIpc.on('win:is-maximized', (e) => { e.returnValue = win.isMaximized(); });
  windowIpc.on('win:is-fullscreen', (e) => { e.returnValue = win.isFullScreen(); });
  const updateTitlebarState = () => {
    const fullscreen = win.isFullScreen();
    const expanded = win.isMaximized() || fullscreen;
    if (process.platform === 'darwin' && !fullscreen) {
      // 全屏时由系统接管按钮，避免重绘原生按钮造成额外标题栏占位。
      win.setWindowButtonPosition({ x: 16, y: 18 });
      win.setWindowButtonVisibility(true);
    }
    win.webContents.send('win:maximized-changed', expanded);
  };
  for (const event of ['maximize', 'unmaximize', 'enter-full-screen', 'leave-full-screen']) {
    win.on(event, updateTitlebarState);
  }
  win.webContents.on('did-finish-load', updateTitlebarState);

  // 深浅色桥：渲染层主题就绪/变化时上报实际深浅，同步窗口原生背景（加载页底色）。
  // 同时持久化进 theme-cache.json，下次启动建窗直接用它（用户固定主题零偏差）。
  // 系统主题运行时切换也跟随 —— 但渲染层已上报过（用户固定了主题）则以渲染层为准。
  windowIpc.on('win:set-background', (_e, isDark) => {
    reportedDark = Boolean(isDark);
    win?.setBackgroundColor(winBackgroundFor(reportedDark));
    try { writeFileSync(THEME_CACHE_FILE(), JSON.stringify({ dark: reportedDark })); } catch { /* 只影响下次启动的初值，失败可忽略 */ }
  });
  const updateNativeBackground = () => {
    win?.setBackgroundColor(winBackgroundFor(reportedDark ?? nativeTheme.shouldUseDarkColors));
  };
  nativeTheme.on('updated', updateNativeBackground);


  // 系统文件夹选择器（macOS NSOpenPanel / Windows IFileOpenDialog / Linux zenity）
  // 替代前端自定义目录浏览器：用户在原生对话框里选目录，无需翻页 + 上传 baseURL 后端代理
  windowIpc.handle('dialog:open-folder', async () => {
    const r = await dialog.showOpenDialog(win, {
      properties: ['openDirectory', 'createDirectory'],
      title: '选择文件夹',
      defaultPath: app.getPath('home'),
    });
    if (r.canceled || !r.filePaths[0]) return null;
    return r.filePaths[0];
  });

  // ---------------------------------------------------------------- 语音识别
  // GLM-ASR-2512 云端转写（智谱）：无需本地模型。
  // 双通道：用户自配 Key 时直连；无 Key 时用登录 token 走免费 Covey ASR。
  // getSecure 在下方凭证存储块定义（函数提升）。
  windowIpc.handle('voice:status', () => voiceStatus({ token: getSecure('token') }));
  windowIpc.handle('voice:transcribe', (_e, samples) => transcribeSamples(samples, { token: getSecure('token'), gatewayBase: coveyService.origin + '/asr/v1' }));

  // ---------------------------------------------------------------- 提示词优化
  // DeepSeek deepseek-flash 改写输入框草稿（Key 从环境变量 DEEPSEEK_API_KEY
  // 或 ~/.tora/.env 读取，不入库不进包；渲染层直连会被 CORS 拦截，故走主进程代理）。
  windowIpc.handle('prompt-optimizer:run', (_e, text) => optimizePrompt(text));

  // ---------------------------------------------------------------- 凭证安全存储
  // 登录令牌/邮箱/用户名用 safeStorage（macOS Keychain / Windows DPAPI /
  // Linux libsecret）加密后存到 userData 下的 JSON，替代明文 localStorage。
  // XSS 也无法读到密文。safeStorage 不可用时降级明文（dev/无密钥环环境）。
  const AUTH_FILE = join(app.getPath('userData'), storageEdition ? 'auth-storage-' + storageEdition + '.json' : 'auth-storage.json');
  const readAuthStore = () => { try { return existsSync(AUTH_FILE) ? JSON.parse(readFileSync(AUTH_FILE, 'utf8')) : {}; } catch { return {}; } };
  const writeAuthStore = (obj) => writeFileSync(AUTH_FILE, JSON.stringify(obj));
  let authCommitFence=0,activeAuthCommit=null;
  const authOperationId=id=>typeof id==='string'&&/^[0-9a-f-]{36}$/i.test(id);
  const authCommitSender=event=>isMainWindowSender(event)&&event.senderFrame===win.webContents.mainFrame;
  function getSecure(key) {
    const enc = readAuthStore()[key];
    if (!enc) return null;
    if (safeStorage.isEncryptionAvailable()) {
      try { return safeStorage.decryptString(Buffer.from(enc, 'base64')); } catch { return null; }
    }
    return enc; // 降级明文（无密钥环）
  }
  function setSecure(key, val) {
    activeAuthCommit=null;authCommitFence++;
    if (key === 'token' && val == null) {
      disconnectCodex();
      desktopPlugins?.stopMcp();
    }
    const obj = readAuthStore();
    if (val == null) delete obj[key];
    else if (safeStorage.isEncryptionAvailable()) obj[key] = safeStorage.encryptString(val).toString('base64');
    else obj[key] = val;
    writeAuthStore(obj);
    if (key === 'token') void refreshAccountAccess();
  }
  let pendingAccountCheck = null;
  function refreshAccountAccess() {
    const token = getSecure('token');
    if (!token) { setDesktopAccessBlocked('account', '请先登录 Covey'); return { status: 'expired' }; }
    if (pendingAccountCheck?.token === token) return pendingAccountCheck.promise;
    const promise = verifyAccountAccess(token).finally(() => {
      if (pendingAccountCheck?.promise === promise) pendingAccountCheck = null;
    });
    pendingAccountCheck = { token, promise };
    return promise;
  }
  async function verifyAccountAccess(token) {
    try {
      const response = await net.fetch(coveyService.origin + '/auth/me', {
        redirect: 'error',
        headers: { authorization: `Bearer ${token}` }, signal: AbortSignal.timeout(10000),
      });
      if (token !== getSecure('token')) return { status: 'stale' };
      if (response.status === 401 && response.headers.get('content-type')?.includes('application/json')) {
        setDesktopAccessBlocked('account', '登录已过期'); return { status: 'expired' };
      }
      if (!response.ok) return { status: 'unavailable' };
      const account = await response.json();
      if (token !== getSecure('token')) return { status: 'stale' };
      if (typeof account?.email !== 'string') return { status: 'unavailable' };
      setDesktopAccessBlocked('account', account.banned ? account.banReason || '账户已被封禁' : '');
      return { status: account.banned ? 'banned' : 'ok' };
    } catch { return { status: 'unavailable' }; /* 断网不覆盖已确认的限制状态。 */ }
  }
  windowIpc.handle('account:refresh', refreshAccountAccess);
  // Chat-history sync talks to the account service with the signed-in token; the sync key and the
  // device key are kept with safeStorage like the token. Without OS encryption they stay readable
  // only to this user account's files (mode 0600).
  configureHistorySync?.({
    account: (path, init = {}) => {
      const token = getSecure('token');
      if (!token) return Promise.reject(Object.assign(new Error('请先登录 Covey'), { code: 'signed_out' }));
      return net.fetch(coveyService.origin + path, { ...init, redirect: 'error', credentials: 'omit', signal: AbortSignal.timeout(30000), headers: { ...init.headers, authorization: `Bearer ${token}` } });
    },
    ...(safeStorage.isEncryptionAvailable() ? {
      protect: text => 'safe:' + safeStorage.encryptString(text).toString('base64'),
      unprotect: text => text.startsWith('safe:') ? safeStorage.decryptString(Buffer.from(text.slice(5), 'base64')) : text,
    } : {}),
  });
  void refreshAccountAccess();
  const KEYS = ['token', 'email', 'username'];
  for (const k of KEYS) {
    // get 同步（sendSync → returnValue）：前端与 localStorage.getItem 同步语义
    windowIpc.on(`auth:get-${k}`, (e) => { e.returnValue = getSecure(k); });
    // set/del 异步（invoke）：写文件不阻塞渲染层
    windowIpc.handle(`auth:set-${k}`, (_e, v) => setSecure(k, v));
    windowIpc.handle(`auth:del-${k}`, () => setSecure(k, null));
  }

  // These new IPCs accept only the main window's main frame, never a webview/iframe.
  windowIpc.on('auth:begin-profile',(event,id,expectedToken)=>{
    // Electron sends the first assignment to returnValue immediately.
    if(!authCommitSender(event)||!authOperationId(id)||
       (expectedToken!==null&&(typeof expectedToken!=='string'||expectedToken.length>4096))||
       getSecure('token')!==expectedToken){
      event.returnValue=null;
      return;
    }
    const fence=++authCommitFence;
    activeAuthCommit={id,fence,expectedToken};
    event.returnValue=fence;
  });
  windowIpc.on('auth:cancel-profile',(event,id,fence)=>{
    if(!authCommitSender(event)||!activeAuthCommit||activeAuthCommit.id!==id||activeAuthCommit.fence!==fence){
      event.returnValue=false;
      return;
    }
    activeAuthCommit=null;
    authCommitFence++;
    event.returnValue=true;
  });
  windowIpc.handle('auth:commit-profile',(event,id,fence,profile)=>{
    if(!authCommitSender(event)||!activeAuthCommit||activeAuthCommit.id!==id||activeAuthCommit.fence!==fence||authCommitFence!==fence)return false;
    const expectedToken=activeAuthCommit.expectedToken;
    if(getSecure('token')!==expectedToken||!profile||typeof profile!=='object')return false;
    const {token,email}=profile,username=profile.username??'';
    if(typeof token!=='string'||!token||token.length>4096||typeof email!=='string'||email.length>254||typeof username!=='string'||username.length>128||(email?!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email):!username.trim()))return false;
    const record=readAuthStore(),encrypted=safeStorage.isEncryptionAvailable();
    for(const [key,value] of Object.entries({token,email,username}))record[key]=encrypted?safeStorage.encryptString(value).toString('base64'):value;
    // No await between CAS and this one complete-record write: cancellation/new login
    // is ordered before or after this persistence linearization point, never mid-profile.
    writeAuthStore(record);
    activeAuthCommit=null;authCommitFence++;
    if(token!==expectedToken)void refreshAccountAccess();
    return true;
  });

  windowIpc.handle('desktop-plugins:request', async (event, action, ...args) => {
    const token = authCommitSender(event) ? getSecure('token') : null;
    const allowed = () => token && authCommitSender(event) && isAppUrl(event.senderFrame.url, serverUrl)
      && getSecure('token') === token && !desktopAccessBlockReason();
    if (!allowed()) return { ok: false, code: 'unavailable' };
    try {
      let value;
      switch (action) {
        case 'list': value = desktopPlugins.list(); break;
        case 'contributions': value = desktopPlugins.contributions(); break;
        case 'preview': value = await desktopPlugins.preview(args[0]); break;
        case 'previewDirectory': {
          const selection = await dialog.showOpenDialog(win, { properties: ['openDirectory'] });
          if (selection.canceled || !selection.filePaths[0]) return { ok: false, code: 'cancelled' };
          if (!allowed()) return { ok: false, code: 'unavailable' };
          const directory = selection.filePaths[0];
          const manifest = join(directory, 'tora.plugin.json');
          let content;
          try {
            const stat = lstatSync(manifest);
            if (!stat.isFile() || stat.size > 256 * 1024) throw new Error();
            content = readFileSync(manifest, 'utf8');
          } catch { throw new DesktopPluginError('missingPackageManifest'); }
          value = await desktopPlugins.preview({ type: 'file', content, label: basename(directory), expectedId: args[0] });
          break;
        }
        case 'indexes': value = desktopPlugins.indexes.list(); break;
        case 'addIndex': value = await desktopPlugins.indexes.add(args[0], allowed); break;
        case 'catalog': value = await desktopPlugins.indexes.catalog(args[0]); break;
        case 'removeIndex': desktopPlugins.indexes.remove(args[0]); break;
        case 'connectGithub': {
          try { value = await desktopMcpWorkshop.connectGithub(args[0], allowed); }
          catch { throw new DesktopPluginError('githubAuthFailed'); }
          break;
        }
        case 'disconnectGithub': desktopMcpWorkshop.disconnectGithub(); break;
        case 'install': value = desktopPlugins.install(args[0]); break;
        case 'remove': desktopPlugins.remove(args[0], args[1]); break;
        case 'enable': {
          const [id, revision, enabled] = args;
          const plugin = desktopPlugins.inspect(id, revision);
          if (enabled === true && !plugin.enabled && plugin.mcpServers.length) {
            const zh = notificationLanguage.startsWith('zh');
            const commands = plugin.mcpServers.map(server => {
              const command = JSON.stringify([server.command, ...server.args]);
              return command.length > 420 ? `${command.slice(0, 420)}…` : command;
            }).join('\n');
            const { response } = await dialog.showMessageBox(win, {
              type: 'warning', title: 'Covey',
              message: zh ? '启用包含 MCP 的插件？' : 'Enable a plugin with MCP servers?',
              detail: `${plugin.name}\n\n${zh
                ? '工作对话会启动插件声明的本机程序。完整命令可在插件详情查看。'
                : 'Work conversations will launch the local programs listed in the plugin details.'}\n\n${commands}`,
              buttons: zh ? ['取消', '启用'] : ['Cancel', 'Enable'], defaultId: 0, cancelId: 0, noLink: true,
            });
            if (response !== 1) return { ok: false, code: 'cancelled' };
            if (!allowed()) return { ok: false, code: 'unavailable' };
          }
          value = desktopPlugins.setEnabled(id, revision, enabled);
          break;
        }
        default: return { ok: false, code: 'invalidRequest' };
      }
      return allowed() ? { ok: true, value } : { ok: false, code: 'unavailable' };
    } catch (error) {
      if (error instanceof DesktopPluginError) return { ok: false, code: error.code };
      return { ok: false, code: 'unexpected' };
    }
  });

  // 权限白名单：只放行麦克风/通知/全屏/指针锁/剪贴板写；其余（剪贴板读、
  // HID、USB、openExternal、摄像头等）一律拒绝，防止嵌入网页借宿主权限越权。
  // clipboard-sanitized-write 必须放行：设置了 PermissionCheckHandler 后，
  // navigator.clipboard.writeText 会走该权限检查（见 electron#31319），
  // 拒绝它会让消息气泡的「复制」按钮无声失败。只放「写」，读剪贴板
  // （clipboard-read）仍被拒，不破坏防越权初衷。
  // 旧版对非 macOS 的任意 permission 直接 callback(true)，等于裸奔。
  const ALLOWED_PERMISSIONS = new Set([
    'media',
    'notifications',
    'pointerLock',
    'fullscreen',
    'clipboard-sanitized-write',
  ]);
  win.webContents.session.setPermissionRequestHandler((_wc, permission, callback) => {
    if (permission === 'media' && process.platform === 'darwin') {
      systemPreferences.askForMediaAccess('microphone').then(callback);
      return;
    }
    callback(ALLOWED_PERMISSIONS.has(permission));
  });
  // 同步校验：已授权权限的运行时查询也走白名单
  win.webContents.session.setPermissionCheckHandler((_wc, permission) =>
    ALLOWED_PERMISSIONS.has(permission)
  );

  // CSP 纵深防御：connect-src 只允许同源 + auth worker 域名；object-src 禁用。
  // 即使渲染层发生 XSS，token 与数据也 fetch 不出到任意第三方域名。
  // challenges.cloudflare.com 是 Cloudflare Turnstile 人机验证的固定域：
  // script-src 加载 api.js、frame-src 渲染其 sandbox iframe、connect-src 供
  // iframe 内部换 token。白名单只到该域，不放通配。
  win.webContents.session.webRequest.onHeadersReceived((details, callback) => {
    // 只给自家 origin 注入 CSP。onHeadersReceived 覆盖所有响应——若不加判断，
    // Turnstile iframe（challenges.cloudflare.com）自己的文档也会被强加
    // default-src 'self'，其内部 blob worker/eval 全被拦 → widget 渲染为空白。
    if (!serverUrl || !details.url.startsWith(serverUrl)) {
      callback({ responseHeaders: details.responseHeaders });
      return;
    }
    callback({
      responseHeaders: {
        ...details.responseHeaders,
        'Content-Security-Policy': [
          "default-src 'self'; " +
          "script-src 'self' https://challenges.cloudflare.com; " +
          "style-src 'self' 'unsafe-inline'; " +
          "img-src 'self' data: blob: https:; " +
          `connect-src 'self' ${coveyService.origin} ${coveyService.origin.replace('https:', 'wss:')} https://challenges.cloudflare.com; ` +
          "media-src 'self' blob:; " +
          "font-src 'self' data:; " +
          "object-src 'none'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'; " +
          'frame-src https://challenges.cloudflare.com;',
        ],
      },
    });
  });

  // 内置浏览器的安全收窄：<webview> 只用来显示网页，不需要任何 Node 能力。
  // 不写这一条的话，webview 会继承宿主的一些默认值，等于凭空多一个攻击面。
  win.webContents.on('will-attach-webview', (event, webPreferences, params) => {
    delete webPreferences.preload;
    webPreferences.nodeIntegration = false;
    webPreferences.contextIsolation = true;
    // 内置浏览器的 <webview> 同样禁 DevTools（右键「检查」/ inspect 属性入口）
    webPreferences.devTools = false;
    const src = params.src || '';
    if (src && src !== 'about:blank' && !/^https?:/i.test(src)) event.preventDefault();
  });

  // 不让主窗口被页面或 XSS 导航到外站；外链交给系统浏览器，内部弹窗也不新开
  // 带 Electron 能力的窗口。字符串 startsWith 会误把 127.0.0.1:3210.evil 当站内，
  // 因而必须按 URL origin 比较。
  win.webContents.on('will-navigate', (event, url) => {
    if (isAppUrl(url, serverUrl)) return;
    event.preventDefault();
    void openSafeExternal(url);
  });
  win.webContents.setWindowOpenHandler(({ url }) => {
    if (!isAppUrl(url, serverUrl)) void openSafeExternal(url);
    return { action: 'deny' };
  });

  // Register cleanup before loading: the user may close the window mid-load.
  const createdWindow = win;
  win.on('closed', () => {
    uiController?.close();
    windowIpc.dispose();
    nativeTheme.removeListener('updated', updateNativeBackground);
    win = null;
    // 驱动持有 win 引用；窗口没了必须摘掉，否则工具会对着一个销毁的
    // webContents 调 executeJavaScript（报错信息还很难懂）。
    clearBrowserDriver();
    // 语音识别已改为云端 GLM-ASR（voice.js 无本地识别器），原
    // disposeVoiceRecognizer() 随 sherpa-onnx 一起移除，此处无需释放。
  });
  // preload 在 React 执行前写入当前 origin，无需整页刷新和重复初始化。
  try { await createdWindow.loadURL(serverUrl + '/'); }
  catch (error) { if (win === createdWindow) throw error; }
  if (win !== createdWindow) return;

  // 仅供本地签名构建验收：无需账户或管理消息，不会在正常启动时弹出通知。
  if (process.argv.includes('--tora-notification-self-test')) {
    void showNativeMessageNotification().then(result => console.log('[notifications] Self-test:', result.status));
  }
  attachBrowserDriver(win);
  scheduleUpdateChecks();
  scheduleUIUpdates();
}

function ensureWindow() {
  if (win) return Promise.resolve();
  if (!windowCreation) windowCreation = createWindow().finally(() => { windowCreation = null; });
  return windowCreation;
}

/**
 * 把 Browser 工具接到渲染层的内置浏览器上。
 *
 * 链路是两跳：主进程 → `executeJavaScript` 调渲染层的 `window.__toraBrowser` →
 * 面板里的 `<webview>`。之所以不把浏览器做成主进程的 WebContentsView：面板是
 * HTML 布局的一部分（可拖拽、可上下堆叠），让浏览器跟着 React 树走最省事，代价
 * 是中间多一跳转发。
 *
 * 面板没打开时渲染层里没有这个桥，所以先派发事件请前端把面板打开，再轮询等它注册。
 * 这段等待必须有超时 —— 否则工具会永久挂住，而模型只会看到"卡住了"。
 */
function attachBrowserDriver(win) {
  const call = (action, params) =>
    win.webContents.executeJavaScript(
      `(window.__toraBrowser
         ? window.__toraBrowser.call(${JSON.stringify(action)}, ${JSON.stringify(params || {})})
         : Promise.reject(new Error('__NO_BRIDGE__')))`,
      true
    );

  setBrowserDriver(async (action, params) => {
    try {
      return await call(action, params);
    } catch (e) {
      if (!String(e?.message || e).includes('__NO_BRIDGE__')) throw e;
    }

    // 面板还没开：请前端把它打开
    await win.webContents.executeJavaScript(
      `window.dispatchEvent(new CustomEvent('tora:open-panel', { detail: 'browser' }));true`,
      true
    );

    const deadline = Date.now() + 8000;
    let lastErr = null;
    while (Date.now() < deadline) {
      await new Promise((r) => setTimeout(r, 250));
      if (win.isDestroyed()) throw new Error('窗口已关闭');
      try {
        return await call(action, params);
      } catch (e) {
        lastErr = e;
      }
    }
    throw new Error(`内置浏览器面板没能就绪${lastErr ? '：' + lastErr.message : ''}`);
  });
}

// 单实例
if (gotLock) {
  app.on('second-instance', (_event, argv) => {
    if (win) { win.isMinimized() ? win.restore() : win.focus(); }
    deliverPasskeyLink(passkeyLinkFromArgv(argv));
  });
  // Windows/Linux: a link can also be what started the app.
  pendingPasskeyLink = passkeyLinkFromArgv(process.argv);
  ipcMain.on('passkey:take-pending', event => {
    event.returnValue = isMainWindowSender(event) ? pendingPasskeyLink : null;
    if (event.returnValue) pendingPasskeyLink = null;
  });
  // In-app passkey sheet (macOS release builds); the renderer falls back to the browser otherwise.
  ipcMain.on('passkey:native-available', event => {
    event.returnValue = isMainWindowSender(event) && nativePasskeysAvailable(app);
  });
  let nativePasskeyBusy = false;
  ipcMain.handle('passkey:native', async (event, purpose, options) => {
    if (!isMainWindowSender(event) || !nativePasskeysAvailable(app)) return { ok: false, error: { code: 'failed', message: 'unavailable' } };
    if (nativePasskeyBusy) return { ok: false, error: { code: 'failed', message: 'busy' } };
    const owner = BrowserWindow.fromWebContents(event.sender);
    if (!owner) return { ok: false, error: { code: 'failed', message: 'no window' } };
    nativePasskeyBusy = true;
    try { return { ok: true, response: await runNativePasskey(owner, purpose, options) }; }
    catch (error) { return { ok: false, error: { code: String(error?.code || 'failed'), message: String(error?.message || ''), nativeCode: Number(error?.nativeCode) || 0 } }; }
    finally { nativePasskeyBusy = false; }
  });

  // webview 里的页面尝试弹新窗口（target="_blank"、window.open()）。
  // 前提：前端给 <webview> 开了 allowpopups，否则请求在 guest 渲染层就被
  // Chromium 拦掉，根本到不了这里。到达后一律 deny（不真的开系统窗口），
  // 把 url 转给渲染层，由内置浏览器开成一个新的标签页。
  app.on('web-contents-created', (_event, contents) => {
    if (contents.getType() !== 'webview') return;
    contents.setWindowOpenHandler(({ url }) => {
      if (/^https?:/i.test(url) && win && !win.isDestroyed()) {
        win.webContents.send('browser:popup', url);
      }
      return { action: 'deny' };
    });
  });

  app.whenReady().then(async () => {
    coveyService = app.isPackaged || process.env.TORA_REGIONAL_ROUTING === '1'
      ? await confirmRegionalStartup()
      : { edition: null, origin: DEFAULT_TORA_SERVICE };
    if (!coveyService) { app.quit(); return; }

    const [asapi, browser, web, transport, codex, voice, pluginRuntime, mcpHttp, mcpWorkshop] = await Promise.all([
      import(pathToFileURL(join(coreRoot, 'src', 'asapi', 'server.js')).href),
      import(pathToFileURL(join(coreRoot, 'src', 'tools', 'browser.js')).href),
      import(pathToFileURL(join(coreRoot, 'src', 'tools', 'web.js')).href),
      import(pathToFileURL(join(coreRoot, 'src', 'model-transport.js')).href),
      import(pathToFileURL(join(coreRoot, 'src', 'codex-auth.js')).href),
      import('./voice.js'),
      import(pathToFileURL(join(coreRoot, 'src', 'asapi', 'desktop-plugins.js')).href),
      import(pathToFileURL(join(coreRoot, 'src', 'tools', 'mcp-http.js')).href),
      import(pathToFileURL(join(coreRoot, 'src', 'tools', 'mcp-workshop.js')).href),
    ]);
    ({ startASAPIServer, setDesktopAccessBlocked, acquireUIUpdateLock, configureHistorySync, accessBlockReason: desktopAccessBlockReason } = asapi);
    ({ DesktopPluginError } = pluginRuntime);
    desktopPlugins = pluginRuntime.createDesktopPluginRegistry({ fetcher: (url, init) => net.fetch(url, init) });
    desktopMcpWorkshop = mcpWorkshop;
    mcpHttp.setMcpHttpFetcher((url, init) => net.fetch(url, { ...init, credentials: 'omit', bypassCustomProtocolHandlers: true }));
    ({ clearBrowserDriver, setBrowserDriver } = browser);
    ({ disconnectCodex } = codex);
    ({ voiceStatus, transcribeSamples } = voice);
    // OAuth secrets never cross the renderer bridge. Without OS encryption they stay in memory.
    if (safeStorage.isEncryptionAvailable() && safeStorage.getSelectedStorageBackend?.() !== 'basic_text') {
      codex.setCodexStorage({
        encrypt: text => safeStorage.encryptString(text).toString('base64'),
        decrypt: text => safeStorage.decryptString(Buffer.from(text, 'base64')),
      });
    }
    // 模型生成与命名使用和登录相同的网络栈，保留流式响应及取消信号。
    // 不附带浏览器 Cookie；鉴权仅来自请求中显式设置的 API Key。
    transport.setModelFetcher((url, init) => net.fetch(url, {
      ...init, credentials: 'omit', bypassCustomProtocolHandlers: true,
    }));
    // WebFetch/WebSearch 使用 Chromium 网络栈以继承系统代理；Node fetch 不会。
    // URL 与逐跳 DNS 安全校验仍由 core/src/tools/web.js 在请求前执行。
    // 不带内置浏览器的登录 Cookie，避免模型的网页读取继承用户会话。
    web.setWebFetcher((url, init) => net.fetch(url, {
      ...init, credentials: 'omit', bypassCustomProtocolHandlers: true,
    }));
    desktopStarted = true;
    return ensureWindow();
  }).catch(error => {
    console.error('[startup]', error);
    app.quit();
  });
  app.on('window-all-closed', () => process.platform !== 'darwin' && app.quit());
  app.on('activate', () => { if (desktopStarted && !win) void ensureWindow().catch(error => console.error('[window]', error)); });
}
