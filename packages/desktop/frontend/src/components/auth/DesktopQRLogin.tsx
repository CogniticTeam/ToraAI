import { useEffect, useRef, useState } from 'react';
import { QRCodeSVG } from 'qrcode.react';

import appleLogo from '@/assets/providers/login-Apple.png';
import googleLogo from '@/assets/providers/login-Google.png';
import githubLogo from '@/assets/providers/login-GitHub.svg';
import qqLogo from '@/assets/providers/login-QQ.png';
import { useTranslation } from '@/i18n/useI18n';
import { authRequest, type AuthProfile } from '@/lib/authFlow';
import { getToken } from '@/utils/authStore';

const providers = {
  apple: { name: 'Apple', icon: appleLogo },
  google: { name: 'Google', icon: googleLogo },
  github: { name: 'GitHub', icon: githubLogo },
  qq: { name: 'QQ', icon: qqLogo },
} as const;

export type QRProvider = keyof typeof providers;

export function DesktopProviderButtons({ onChoose }: { onChoose: (provider: QRProvider) => void }) {
  const { t } = useTranslation();
  return (Object.keys(providers) as QRProvider[]).map(id => (
    <button key={id} type="button" className="tora-auth-secondary" onClick={() => onChoose(id)}>
      <img width={20} height={20} src={providers[id].icon} alt=""
           className={id === 'apple' || id === 'github' ? 'dark:invert' : undefined} />
      <span>{t('authFlow.providerLogin', {provider:providers[id].name})}</span>
    </button>
  ));
}

type Challenge = { deviceToken: string; qr: string; code: string; expiresAt: number };
type Poll = { status: 'pending' | 'expired' } | { status: 'approved'; token: string };
type Finish = (profile: AuthProfile, signal: AbortSignal, initialToken: string | null) => Promise<void>;

export function DesktopQRLogin({ finish, provider }: { finish: Finish; provider?: QRProvider }) {
  const { t } = useTranslation();
  const [challenge, setChallenge] = useState<Challenge | null>(null);
  const [renew, setRenew] = useState(0);
  const [state, setState] = useState<'loading' | 'waiting' | 'expired' | 'error'>('loading');
  const onFinish = useRef(finish);
  useEffect(() => { onFinish.current = finish; }, [finish]);

  useEffect(() => {
    const controller = new AbortController();
    const { signal } = controller;
    const initialToken = getToken();
    let timer: number | undefined;

    function later(action: () => void) {
      if (!signal.aborted) timer = window.setTimeout(action, 2000);
    }

    async function poll(flow: Challenge) {
      if (signal.aborted) return;
      if (Date.now() >= flow.expiresAt) {
        setState('expired');
        return;
      }
      try {
        const response = await authRequest<Poll>('/auth/desktop-qr/poll', { deviceToken: flow.deviceToken }, { signal });
        if (response.status === 'expired') {
          setState('expired');
        } else if (response.status === 'approved') {
          const profile = await authRequest<Omit<AuthProfile, 'token'> & { banned?: boolean }>('/auth/me', undefined, { signal, token: response.token });
          if (profile.banned) throw new Error('ACCOUNT_BANNED');
          await onFinish.current({ ...profile, token: response.token }, signal, initialToken);
        } else {
          later(() => void poll(flow));
        }
      } catch (error) {
        if (signal.aborted) return;
        if (error instanceof Error && error.message === 'network') later(() => void poll(flow));
        else setState('error');
      }
    }

    void authRequest<Challenge>('/auth/desktop-qr/start', provider ? {provider} : {}, { signal }).then(flow => {
      if (signal.aborted) return;
      setChallenge(flow);
      setState('waiting');
      later(() => void poll(flow));
    }).catch(() => { if (!signal.aborted) setState('error'); });

    return () => {
      controller.abort();
      window.clearTimeout(timer);
    };
  }, [renew, provider]);

  return (
    <>
      <h1>{provider ? t('authFlow.providerLogin', {provider:providers[provider].name}) : t('authFlow.qrLogin')}</h1>
      <p className="tora-auth-description">{provider
        ? t('authFlow.providerQrInstructions', {provider:providers[provider].name})
        : t('authFlow.qrInstructions')}</p>
      {state === 'waiting' && challenge && (
        <div className="mx-auto flex w-fit flex-col items-center gap-3">
          <div className="rounded-2xl bg-white p-3">
            <QRCodeSVG value={challenge.qr} size={176} marginSize={2} title={t('authFlow.qrLogin')} />
          </div>
          <p className="tora-auth-description">{t('authFlow.qrMatch')}</p>
          <output className="font-mono text-xl tracking-widest" dir="ltr">{challenge.code}</output>
        </div>
      )}
      {state === 'loading' && <p role="status" className="tora-auth-description">{t('authFlow.working')}</p>}
      {state === 'expired' && <p role="status" className="tora-auth-description">{t('authFlow.qrExpired')}</p>}
      {state === 'error' && <p role="alert" className="tora-auth-error">{t('authFlow.errors.request_failed')}</p>}
      {(state === 'expired' || state === 'error') && (
        <button className="tora-auth-secondary" type="button" onClick={() => { setState('loading'); setChallenge(null); setRenew(value => value + 1); }}>
          {t('authFlow.qrRefresh')}
        </button>
      )}
    </>
  );
}
