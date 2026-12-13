import { createContext, useContext, useEffect, useState } from 'react';
import { toast } from 'sonner';

import {EnforcementPanel,type EnforcementState} from './EnforcementPanel';
import { useTranslation } from '@/i18n/useI18n';
import { registerDesktopDevice } from '@/lib/accountDevices';
import { systemMessageNotificationsEnabled } from '@/lib/systemNotifications';
import { clearAll, getToken } from '@/utils/authStore';
import { cloudApi, cloudFetch } from '@/utils/modelSync';

/** Token whose session already recorded this install as a device. */
let registeredDeviceToken: string | null = null;

export type AccountSubscriptionStatus = {
  accountKey: string;
  planId: string | null;
  source: string | null;
};

const AccountContext = createContext({
  unread: 0,
  revision: 0,
  subscription: null as AccountSubscriptionStatus | null,
});
export const useAccountPresence = () => useContext(AccountContext);

export function AccountPresence({ children,pollOnly=false }: { children: React.ReactNode;pollOnly?:boolean }) {
  const { t } = useTranslation();
  const [token, setToken] = useState(getToken);
  const [blocked, setBlocked] = useState(false);
  const [reason, setReason] = useState('');
  const [unread, setUnread] = useState(0);
  const [revision, setRevision] = useState(0);
  const [subscription, setSubscription] = useState<AccountSubscriptionStatus | null>(null);
  const [manual,setManual]=useState(false);
  const [enforcement,setEnforcement]=useState<EnforcementState|undefined>();
  useEffect(()=>{
    if(!blocked||manual||!enforcement?.banUntil)return;
    let timer:ReturnType<typeof setTimeout>|undefined;
    const tick=()=>{const remaining=new Date(enforcement.banUntil!).getTime()-Date.now();if(remaining<=0)window.dispatchEvent(new Event('tora-enforcement-refresh'));else timer=setTimeout(tick,Math.min(remaining+500,3600000));};
    tick();return()=>clearTimeout(timer);
  },[blocked,manual,enforcement?.banUntil]);
  useEffect(() => {
    const changed = () => setToken(getToken());
    window.addEventListener('tora-auth-changed', changed);
    return () => window.removeEventListener('tora-auth-changed', changed);
  }, []);
  useEffect(() => {
    let alive = true;
    let socket: WebSocket | null = null;
    let reconnect: ReturnType<typeof setTimeout> | undefined;
    let checking = false;
    let checkAgain = false;
    let lastPong = Date.now();
    let attempt = 0;
    const controller = new AbortController();
    setBlocked(false); setReason(''); setUnread(0);setEnforcement(undefined);
    setSubscription(null);
    if (!token) return;
    const desktop = (window as unknown as { toraWindow?: { refreshAccount?: () => Promise<unknown>; notifyNewMessage?: () => Promise<{ status: string }> } }).toraWindow;
    async function refresh() {
      if (checking) { checkAgain = true; return; }
      checking = true;
      try {
        const response = await cloudFetch(pollOnly ? '/auth/me' : '/auth/me?platform=desktop', { signal: controller.signal });
        if (!alive) return;
        if (response.status === 401 && response.headers.get('content-type')?.includes('application/json') && token === getToken()) { await clearAll(); return; }
        if (!response.ok) return;
        const account = await response.json();
        if (!alive || token !== getToken()) return;
        if (!pollOnly && !account.banned && Number.isSafeInteger(account.id) && Object.hasOwn(account, 'subscription')) {
          const next = {
            accountKey: cloudApi() + '|' + account.id,
            planId: typeof account.subscription?.planId === 'string' ? account.subscription.planId : null,
            source: typeof account.subscription?.source === 'string' ? account.subscription.source : null,
          };
          setSubscription(current => current?.accountKey === next.accountKey &&
            current.planId === next.planId && current.source === next.source ? current : next);
        } else {
          setSubscription(null);
        }
        setBlocked(!!account.banned); setReason(account.banReason || '');
        setEnforcement(account.enforcement);setManual(account.manualBanned??(!!account.banned&&!account.enforcement?.banned));
        // 主进程独立向服务器确认，暂停正在运行的任务并阻止新任务。
        void desktop?.refreshAccount?.();
        if(pollOnly)return;
        // Lists this install on the account's device page (shared with iOS).
        if (registeredDeviceToken !== token) { registeredDeviceToken = token; void registerDesktopDevice().catch(() => { registeredDeviceToken = null; }); }
        const messages = await cloudFetch('/account/messages?platform=desktop', { signal: controller.signal });
        if (messages.ok) {
          const data = await messages.json();
          if (alive) { setUnread(data.unread || 0); setRevision(value => value + 1); }
        }
      } catch { /* 断网保留上次状态，重连后同步。 */ }
      finally {
        checking = false;
        if (alive && checkAgain) { checkAgain = false; void refresh(); }
      }
    }
    async function connect() {
      if (!alive) return;
      try {
        const response = await cloudFetch('/account/events-ticket?platform=desktop', { method: 'POST', signal: controller.signal });
        if (!alive || token !== getToken()) return;
        if (response.status === 401 && response.headers.get('content-type')?.includes('application/json')) { await clearAll(); return; }
        if (!response.ok) throw new Error('Realtime unavailable');
        const { ticket } = await response.json();
        if (!alive) return;
        const url = new URL(cloudApi() + '/account/events');
        url.protocol = url.protocol === 'https:' ? 'wss:' : 'ws:';
        url.searchParams.set('ticket', ticket);
        socket = new WebSocket(url);
        socket.onopen = () => { attempt = 0; lastPong = Date.now(); void refresh(); };
        socket.onmessage = (message) => {
          if (!alive || token !== getToken()) return;
          lastPong = Date.now();
          if (message.data === 'pong') return;
          try {
            const event = JSON.parse(message.data);
            if (event.type === 'messages-changed') setRevision(value => value + 1);
            if (event.type === 'subscription-changed') window.dispatchEvent(new Event('tora-subscription-changed'));
            if (event.type === 'message-received') {
              setRevision(value => value + 1);
              // 保留原有的应用内提示；系统横幅是额外提醒，不应取代它。
              toast(t('inbox.newMessage'));
              if (systemMessageNotificationsEnabled() && desktop?.notifyNewMessage) {
                void Promise.resolve(desktop.notifyNewMessage())
                  .catch(() => { /* 原生通知失败不影响应用内提示。 */ });
              }
            }
            void refresh();
          } catch { /* 忽略非协议消息。 */ }
        };
        socket.onclose = retry;
        socket.onerror = () => socket?.close();
      } catch { retry(); }
    }
    function retry() {
      if (!alive) return;
      clearTimeout(reconnect);
      reconnect = setTimeout(connect, Math.min(15000, 1000 * 2 ** attempt++));
    }
    void refresh(); if(!pollOnly)void connect();
    const interval = setInterval(() => {
      if (socket?.readyState === WebSocket.OPEN) {
        if (Date.now() - lastPong > 45000) socket.close();
        else socket.send('ping');
      }
      // 短轮询兜底断线；正常连接仅定期校验会话。
      if (socket?.readyState !== WebSocket.OPEN) void refresh();
    }, 5000);
    const validation = setInterval(() => void refresh(), 60000);
    const focus = () => void refresh();
    window.addEventListener('focus', focus);
    const refreshEvent=()=>void refresh();window.addEventListener('tora-enforcement-refresh',refreshEvent);
    return () => { alive = false; controller.abort(); clearTimeout(reconnect); clearInterval(interval); clearInterval(validation); socket?.close(); window.removeEventListener('focus', focus);window.removeEventListener('tora-enforcement-refresh',refreshEvent); };
  }, [token, t,pollOnly]);
  return <AccountContext.Provider value={{ unread, revision, subscription }}>
    {!blocked && children}
    {blocked && <div role="alertdialog" aria-modal="true" aria-labelledby="account-blocked-title" className="fixed inset-0 z-[250] grid place-items-center bg-background p-8">
      <div className="max-w-md space-y-5 text-center">
        <h1 id="account-blocked-title" className="text-xl font-medium">{t('inbox.blocked')}</h1>
        <p className="whitespace-pre-wrap text-sm text-muted-foreground">{reason || t('inbox.blockedReason')}</p>
        <p className="text-xs text-muted-foreground">{t(!manual&&enforcement?.banUntil?'enforcement.autoRestore':'inbox.unbanHint')}</p>
        <EnforcementPanel state={enforcement} manual={manual} blocked onChanged={()=>window.dispatchEvent(new Event('tora-enforcement-refresh'))}/>
        <button className="rounded-xl border border-border px-4 py-2 text-sm" onClick={() => void clearAll()}>{t('inbox.signOut')}</button>
      </div>
    </div>}
    {!blocked&&<EnforcementPanel state={enforcement} onChanged={()=>window.dispatchEvent(new Event('tora-enforcement-refresh'))}/>}
  </AccountContext.Provider>;
}
