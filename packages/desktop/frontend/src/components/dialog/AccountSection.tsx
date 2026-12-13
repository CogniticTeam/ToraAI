/** Account settings and the shared, step-by-step authentication entry.
 * AuthFlow owns sign-in/sign-up; cached profile data is never authentication.
 * AccountManager retains avatar, password, email, sponsors and appeal controls.
 */
import { AnimatePresence, motion, useReducedMotion } from 'framer-motion';
import { Camera, ChevronRight, Eye, EyeOff, Loader2, LogOut, Trash2 } from 'lucide-react';
import { useEffect, useId, useRef, useState } from 'react';

import '../auth/login-surface.css';

import {AccountBenefits} from './AccountBenefits';
import {AccountDevicesSection,DeleteAccountDialog} from './AccountDevices';
import {AuthFlow} from '@/components/auth/AuthFlow';
import {EnforcementPanel} from '@/components/auth/EnforcementPanel';
import {PasskeySection} from '@/components/auth/PasskeySection';
import { Button } from '@/components/ui/button';
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from '@/components/ui/dialog';
import { useTranslation } from '@/i18n/useI18n';
import { fileToAvatar } from '@/lib/avatarImage';
import { authBaseURL as authApi } from '@/lib/coveyService';
import { signOutAccount } from '@/utils/authLogout';
import {
	getToken, getEmail, getUsername,
	commitAuthProfile, setEmail as storeEmail, type AuthCommitReceipt,
	delToken, delEmail,
} from '@/utils/authStore';



/** 带 token 的 auth-worker 请求（401 时清掉本地凭证，视为已登出） */
async function authFetch(path: string, init?: RequestInit) {
	const res = await fetch(`${authApi()}${path}`, {
		...init,
		headers: {
			'content-type': 'application/json',
			authorization: `Bearer ${getToken() ?? ''}`,
			...init?.headers,
		},
	});
	if (res.status === 401) {
		await delToken();
		await delEmail();
	}
	return res;
}

/** worker 返回的中文 detail → 当前语言文案（未知消息原样显示）。
 *  登录/注册与账号管理共用一张映射表；顺序敏感（「用户名已被使用」先于通用「已被使用」）。 */
function localizeAuthError(detail: string, t: (key: string) => string): string {
	const map: [RegExp, string][] = [
		[/已注册/, 'settings.account.errors.alreadyRegistered'],
		[/用户名已被使用/, 'settings.account.errors.usernameTaken'],
		[/已被使用/, 'settings.account.errors.emailTaken'],
		[/邮箱格式/, 'settings.account.errors.invalidEmail'],
		[/用户名需为/, 'settings.account.errors.invalidUsername'],
		[/密码至少 8 位/, 'settings.account.errors.shortPassword'],
		[/密码过长/, 'settings.account.errors.longPassword'],
		[/账号或密码错误/, 'settings.account.errors.wrongCredentials'],
		[/邮箱或密码错误/, 'settings.account.errors.wrongCredentials'],
		[/当前密码错误/, 'settings.account.errors.wrongPassword'],
		[/发送过于频繁/, 'settings.account.errors.codeTooFrequent'],
		[/验证码发送失败/, 'settings.account.errors.codeSendFailed'],
		[/人机验证/, 'settings.account.errors.turnstileFailed'],
		[/验证码/, 'settings.account.errors.codeInvalid'],
		[/头像过大/, 'settings.account.errors.avatarTooLarge'],
		[/头像格式/, 'settings.account.errors.avatarInvalid'],
	];
	for (const [re, key] of map) if (re.test(detail)) return t(key);
	return detail;
}

export function AccountSection({ onAuthenticated, mode = 'settings', onNavigate }: {
	mode?: 'auth' | 'settings';
	onAuthenticated?: (user: { email: string; createdAt?: string }, commit: AuthCommitReceipt) => void;
	onNavigate?: (section: 'quota' | 'subscription') => void;
}) {
	const [user,setUser]=useState<{email:string;username?:string|null;createdAt?:string;avatar?:string|null}|null>(()=>{
		if(mode==='auth')return null;
		return getToken()?{email:getEmail()??'',username:getUsername()}:null;
	});
	useEffect(()=>{
		const initialToken=getToken();if(mode==='auth'||!initialToken)return;let alive=true;const controller=new AbortController();
		void fetch(`${authApi()}/auth/me`,{headers:{authorization:`Bearer ${initialToken}`},signal:controller.signal}).then(async response=>response.ok?response.json():null).then(async profile=>{
			if(!alive||!profile||getToken()!==initialToken)return;
			const commit=await commitAuthProfile({...profile,token:initialToken},{id:crypto.randomUUID(),signal:controller.signal,initialToken});
			if(alive&&commit.isCurrent())setUser({email:profile.email,username:profile.username,createdAt:profile.createdAt,avatar:profile.avatar??null});
		}).catch(()=>{});return()=>{alive=false;controller.abort();};
	},[mode]);
	if(mode==='settings'&&user)return <AccountManager user={user} onNavigate={onNavigate} onEmailChanged={async email=>{await storeEmail(email);setUser(value=>value?{...value,email}:value);}} onAvatarChanged={avatar=>setUser(value=>value?{...value,avatar}:value)} onLogout={async()=>{await signOutAccount();setUser(null);}}/>;
	return <AuthFlow onAuthenticated={async(profile,operation)=>{
		const commit=await commitAuthProfile(profile,operation);
		if(!commit.isCurrent())return;
		setUser({email:profile.email,username:profile.username,createdAt:profile.createdAt,avatar:profile.avatar??null});onAuthenticated?.({email:profile.email,createdAt:profile.createdAt},commit);
	}}/>;
}

// ==================== 账号管理（设置窗口 · 已登录） ====================

const INPUT_CLS =
	'h-8 w-full rounded-lg border border-input bg-muted px-3 text-sm outline-none placeholder:text-muted-foreground focus:ring-2 focus:ring-ring';

/** 可展开的设置行（修改密码 / 修改邮箱共用骨架） */
function CollapseRow({
	label,
	description,
	open,
	busy,
	disabled,
	buttonRef,
	children,
	onToggle,
}: {
	label: string;
	description: string;
	open: boolean;
	busy?: boolean;
	disabled?: boolean;
	buttonRef: React.RefObject<HTMLButtonElement | null>;
	children: React.ReactNode;
	onToggle: () => void;
}) {
	const id = useId();
	const reducedMotion = useReducedMotion();
	return (
		<div>
			<button
				ref={buttonRef}
				type="button"
				id={`${id}-toggle`}
				aria-expanded={open}
				aria-controls={`${id}-panel`}
				disabled={disabled}
				className="flex w-full cursor-pointer items-center gap-3 px-4 py-3.5 text-start transition-colors hover:bg-row-hover active:bg-accent focus-visible:outline-2 focus-visible:-outline-offset-2 focus-visible:outline-ring disabled:cursor-wait sm:px-5"
				onClick={onToggle}
			>
				<span className="min-w-0 flex-1">
					<span className="block text-sm font-medium">{label}</span>
					<span className="mt-0.5 block break-words text-xs text-muted-foreground">{description}</span>
				</span>
				{busy && <Loader2 className="size-3.5 animate-spin text-muted-foreground" />}
				<ChevronRight className={`size-4 shrink-0 text-muted-foreground transition-transform duration-150 motion-reduce:transition-none rtl:rotate-180 ${open ? 'rotate-90 rtl:rotate-90' : ''}`} />
			</button>
			<div id={`${id}-panel`} role="region" aria-labelledby={`${id}-toggle`} hidden={!open}>
			<AnimatePresence initial={false}>
				{open && (
					<motion.div
						initial={{ opacity: reducedMotion ? 1 : 0, y: reducedMotion ? 0 : -3 }}
						animate={{ opacity: 1, y: 0 }}
						transition={{ duration: reducedMotion ? 0 : 0.15 }}
					>
						<div className="border-t border-border bg-muted/30 p-4 sm:px-5 sm:py-5">{children}</div>
					</motion.div>
				)}
			</AnimatePresence>
			</div>
		</div>
	);
}

function AccountPasswordField({ label, value, onChange, autoComplete, disabled }: {
	label: string; value: string; onChange: (value: string) => void;
	autoComplete: 'current-password' | 'new-password'; disabled: boolean;
}) {
	const { t } = useTranslation();
	const id = useId();
	const [visible, setVisible] = useState(false);
	return (
		<div className="space-y-2">
			<label htmlFor={id} className="block text-xs font-medium">{label}</label>
			<div className="relative">
				<input id={id} type={visible ? 'text' : 'password'} value={value} onChange={e => onChange(e.target.value)}
					autoComplete={autoComplete} required disabled={disabled} className={`${INPUT_CLS} pe-10`} />
				<button type="button" aria-label={t(visible ? 'settings.account.hidePassword' : 'settings.account.showPassword')}
					aria-pressed={visible} className="absolute end-1 top-1 flex size-7 items-center justify-center rounded-md text-muted-foreground hover:bg-muted focus-visible:outline-2 focus-visible:outline-ring"
					onClick={() => setVisible(current => !current)}>
					{visible ? <EyeOff className="size-4" /> : <Eye className="size-4" />}
				</button>
			</div>
		</div>
	);
}

function AccountManager({
	user,
	onEmailChanged,
	onAvatarChanged,
	onLogout,
	onNavigate,
}: {
	user: { email: string; username?: string | null; createdAt?: string; avatar?: string | null };
	onEmailChanged: (email: string) => void | Promise<void>;
	onAvatarChanged?: (avatar: string | null) => void;
	onLogout: () => void | Promise<void>;
	onNavigate?: (section: 'quota' | 'subscription') => void;
}) {
	const { t } = useTranslation();
	const [avatar, setAvatar] = useState(user.avatar ?? null);
	const [avatarBusy, setAvatarBusy] = useState(false);

	// user.avatar 由父组件异步拉取（/auth/me），晚于本组件挂载；本地 avatar
	// 需跟随其变化，否则有历史头像的用户打开设置仍显示首字母占位。
	useEffect(() => {
		setAvatar(user.avatar ?? null);
	}, [user.avatar]);
	const [panel, setPanel] = useState<'none' | 'password' | 'email'>('none');
	const [busy, setBusy] = useState(false);
	const [error, setError] = useState<string | null>(null);
	const [note, setNote] = useState<string | null>(null);
	const [logoutOpen, setLogoutOpen] = useState(false);
	const [logoutBusy, setLogoutBusy] = useState(false);
	const [deleteOpen, setDeleteOpen] = useState(false);

	const [curPwd, setCurPwd] = useState('');
	const [newPwd, setNewPwd] = useState('');
	const [newPwd2, setNewPwd2] = useState('');
	const [emailPwd, setEmailPwd] = useState('');
	const [newEmail, setNewEmail] = useState('');
	const fileRef = useRef<HTMLInputElement>(null);
	const passwordToggleRef = useRef<HTMLButtonElement>(null);
	const emailToggleRef = useRef<HTMLButtonElement>(null);

	const flashNote = (msg: string) => {
		setNote(msg);
		window.setTimeout(() => setNote((cur) => (cur === msg ? null : cur)), 3000);
	};

	const fail = (e: unknown) => {
		setError(localizeAuthError(e instanceof Error ? e.message : String(e), t));
	};

	const pickAvatar = async (file: File | undefined) => {
		if (!file) return;
		setAvatarBusy(true);
		setError(null);
		setNote(null);
		try {
			const dataUrl = await fileToAvatar(file);
			const res = await authFetch('/auth/avatar', { method: 'POST', body: JSON.stringify({ avatar: dataUrl }) });
			const body = await res.json().catch(() => ({}));
			if (!res.ok) throw new Error(String(body?.detail ?? `HTTP ${res.status}`));
			const next = body.avatar ?? dataUrl;
			setAvatar(next);
			onAvatarChanged?.(next); // 回写父组件，重挂载后仍保持最新头像
			flashNote(t('settings.account.manager.avatarSaved'));
		} catch (e) {
			fail(e);
		} finally {
			setAvatarBusy(false);
		}
	};

	const submitPassword = async () => {
		if (newPwd !== newPwd2) { setError(t('settings.account.errors.confirmMismatch')); return; }
		if (newPwd.length < 8) { setError(t('settings.account.errors.shortPassword')); return; }
		setBusy(true);
		setError(null);
		try {
			const res = await authFetch('/auth/password', {
				method: 'POST',
				body: JSON.stringify({ currentPassword: curPwd, newPassword: newPwd }),
			});
			const body = await res.json().catch(() => ({}));
			if (!res.ok) throw new Error(String(body?.detail ?? `HTTP ${res.status}`));
			setPanel('none');
			setCurPwd(''); setNewPwd(''); setNewPwd2('');
			requestAnimationFrame(() => passwordToggleRef.current?.focus());
			flashNote(t('settings.account.manager.passwordSaved'));
		} catch (e) {
			fail(e);
		} finally {
			setBusy(false);
		}
	};

	const submitEmail = async () => {
		if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(newEmail.trim())) {
			setError(t('settings.account.errors.invalidEmail'));
			return;
		}
		setBusy(true);
		setError(null);
		try {
			const res = await authFetch('/auth/email', {
				method: 'POST',
				body: JSON.stringify({ currentPassword: emailPwd, newEmail: newEmail.trim() }),
			});
			const body = await res.json().catch(() => ({}));
			if (!res.ok) throw new Error(String(body?.detail ?? `HTTP ${res.status}`));
			await onEmailChanged(body.email ?? newEmail.trim());
			setPanel('none');
			setEmailPwd(''); setNewEmail('');
			requestAnimationFrame(() => emailToggleRef.current?.focus());
			flashNote(t('settings.account.manager.emailSaved'));
		} catch (e) {
			fail(e);
		} finally {
			setBusy(false);
		}
	};

	const toggle = (p: 'password' | 'email') => {
		setPanel((cur) => (cur === p ? 'none' : p));
		setError(null);
	};

	const initial = (user.username || user.email).trim().charAt(0).toUpperCase();
	const cancelEdit = () => {
		(panel === 'password' ? passwordToggleRef : emailToggleRef).current?.focus();
		setPanel('none');
		setError(null);
		setCurPwd(''); setNewPwd(''); setNewPwd2(''); setEmailPwd(''); setNewEmail('');
	};
	const confirmLogout = async () => {
		setLogoutBusy(true);
		try { await onLogout(); }
		catch (e) { fail(e); setLogoutOpen(false); }
		finally { setLogoutBusy(false); }
	};

	return (
		<div className="w-full" data-testid="account-manager">
			<section aria-labelledby="account-profile-heading" className="mb-8">
				<h4 id="account-profile-heading" className="sr-only">{t('settings.account.manager.profileTitle')}</h4>
				<div className="flex flex-wrap items-center gap-4 rounded-2xl border border-border bg-card px-5 py-4">
					<button type="button" aria-label={t('settings.account.manager.changeAvatar')} title={t('settings.account.manager.avatarHint')}
						disabled={avatarBusy || busy || logoutBusy}
						className="group relative size-14 shrink-0 cursor-pointer overflow-hidden rounded-full bg-primary-soft focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-ring"
						onClick={() => fileRef.current?.click()}>
						{avatar ? <img src={avatar} alt="" className="size-full object-cover" draggable={false} />
							: <span className="flex size-full items-center justify-center text-xl font-semibold text-primary">{initial}</span>}
						{avatarBusy ? <span className="absolute inset-0 flex items-center justify-center bg-scrim"><Loader2 className="size-4 animate-spin text-white" /></span>
							: <span className="absolute inset-0 hidden items-center justify-center bg-scrim text-white group-hover:flex group-focus-visible:flex"><Camera className="size-4" /></span>}
					</button>
					<div className="min-w-0 flex-1">
						<div className="break-words text-base font-semibold leading-tight">{user.username || user.email}</div>
						<dl className="mt-1 flex flex-wrap items-center gap-x-1.5 text-[13px] text-muted-foreground">
							{user.username && user.email && <><dt className="sr-only">{t('settings.account.manager.emailLabel')}</dt><dd className="break-all">{user.email}</dd></>}
							{user.createdAt && <>{user.username && user.email && <span aria-hidden>·</span>}<dt>{t('settings.account.manager.registeredAt')}</dt>
								<dd><time dateTime={user.createdAt}>{user.createdAt.slice(0, 10)}</time></dd></>}
						</dl>
					</div>
					<Button type="button" variant="outline" size="sm" className="w-fit gap-1.5 rounded-lg text-xs"
						title={t('settings.account.manager.avatarHint')} disabled={avatarBusy || busy || logoutBusy} onClick={() => fileRef.current?.click()}>
						{avatarBusy ? <Loader2 className="size-3.5 animate-spin" /> : <Camera className="size-3.5" />}
						{t('settings.account.manager.changeAvatar')}
					</Button>
					<input ref={fileRef} type="file" accept="image/png,image/jpeg,image/webp" className="hidden"
						onChange={e => { const file = e.target.files?.[0]; e.target.value = ''; void pickAvatar(file); }} />
				</div>
				<div role="status" aria-live="polite">
					{note && <div className="mt-3 rounded-lg bg-primary-soft px-3 py-2 text-xs text-foreground">{note}</div>}
				</div>
				{error && panel === 'none' && <div role="alert" className="mt-3 rounded-[12px] bg-destructive-soft px-3 py-2 text-xs text-destructive">{error}</div>}
			</section>

			<div className="mb-8"><AccountBenefits onNavigate={onNavigate} /></div>
			<section aria-labelledby="account-security-heading" className="mb-8">
				<h4 id="account-security-heading" className="mb-2 px-1 text-xs font-medium text-muted-foreground">{t('settings.account.manager.securityTitle')}</h4>
				<div className="divide-y divide-border overflow-hidden rounded-xl border border-border bg-card">
					<CollapseRow label={t('settings.account.manager.changePassword')} description={t('settings.account.manager.passwordHint')}
						buttonRef={passwordToggleRef} open={panel === 'password'} busy={busy && panel === 'password'} disabled={busy || avatarBusy || logoutBusy} onToggle={() => toggle('password')}>
						<form className="max-w-[430px] space-y-4" onSubmit={e => { e.preventDefault(); if (!busy && curPwd && newPwd && newPwd2) void submitPassword(); }}>
							<AccountPasswordField label={t('settings.account.manager.currentPassword')} value={curPwd} onChange={setCurPwd} autoComplete="current-password" disabled={busy} />
							<AccountPasswordField label={t('settings.account.manager.newPassword')} value={newPwd} onChange={setNewPwd} autoComplete="new-password" disabled={busy} />
							<AccountPasswordField label={t('settings.account.manager.confirmNewPassword')} value={newPwd2} onChange={setNewPwd2} autoComplete="new-password" disabled={busy} />
							{error && panel === 'password' && <div role="alert" className="text-xs text-destructive">{error}</div>}
							<div className="flex gap-2 pt-2">
								<Button type="submit" size="sm" className="gap-2 rounded-lg text-xs" disabled={busy || !curPwd || !newPwd || !newPwd2}>
									{busy && <Loader2 className="size-3.5 animate-spin" />}{t('settings.account.manager.savePassword')}
								</Button>
								<Button type="button" variant="secondary" size="sm" className="rounded-lg text-xs" disabled={busy} onClick={cancelEdit}>{t('common.cancel')}</Button>
							</div>
						</form>
					</CollapseRow>
					<CollapseRow label={t('settings.account.manager.changeEmail')} description={t('settings.account.manager.currentEmail', { email: user.email })}
						buttonRef={emailToggleRef} open={panel === 'email'} busy={busy && panel === 'email'} disabled={busy || avatarBusy || logoutBusy} onToggle={() => toggle('email')}>
						<form className="max-w-[430px] space-y-4" onSubmit={e => { e.preventDefault(); if (!busy && newEmail.trim() && emailPwd) void submitEmail(); }}>
							<label className="block space-y-2">
								<span className="block text-xs font-medium">{t('settings.account.manager.newEmail')}</span>
								<input type="email" value={newEmail} onChange={e => setNewEmail(e.target.value)} autoComplete="email" required disabled={busy} className={INPUT_CLS} />
							</label>
							<AccountPasswordField label={t('settings.account.manager.currentPassword')} value={emailPwd} onChange={setEmailPwd} autoComplete="current-password" disabled={busy} />
							<p className="text-xs text-muted-foreground">{t('settings.account.manager.emailPasswordHint')}</p>
							{error && panel === 'email' && <div role="alert" className="text-xs text-destructive">{error}</div>}
							<div className="flex gap-2 pt-2">
								<Button type="submit" size="sm" className="gap-2 rounded-lg text-xs" disabled={busy || !newEmail.trim() || !emailPwd}>
									{busy && <Loader2 className="size-3.5 animate-spin" />}{t('settings.account.manager.saveEmail')}
								</Button>
								<Button type="button" variant="secondary" size="sm" className="rounded-lg text-xs" disabled={busy} onClick={cancelEdit}>{t('common.cancel')}</Button>
							</div>
						</form>
					</CollapseRow>
				</div>
			</section>

			<PasskeySection />

			<AccountDevicesSection disabled={busy || avatarBusy || logoutBusy} />

			<section aria-labelledby="account-status-heading" className="mb-8">
				<h4 id="account-status-heading" className="mb-2 px-1 text-xs font-medium text-muted-foreground">{t('settings.account.manager.statusTitle')}</h4>
				<div className="flex flex-wrap items-center justify-between gap-4 rounded-xl border border-border bg-card px-4 py-3.5 sm:px-5">
					<div className="min-w-0">
						<div className="text-sm font-medium">{t('settings.account.manager.statusGood')}</div>
						<p className="mt-0.5 text-xs text-muted-foreground">{t('settings.account.manager.statusHint')}</p>
					</div>
					<div className="text-xs text-muted-foreground [&_.text-sm]:text-[13px] [&_a]:hover:text-foreground [&_button]:hover:text-foreground"><EnforcementPanel always/></div>
				</div>
			</section>

			<section aria-labelledby="account-actions-heading">
				<h4 id="account-actions-heading" className="mb-2 px-1 text-xs font-medium text-muted-foreground">{t('settings.account.manager.actionsTitle')}</h4>
				<div className="divide-y divide-border overflow-hidden rounded-xl border border-border bg-card">
					<div className="flex flex-wrap items-center justify-between gap-4 px-4 py-3.5 sm:px-5">
						<div className="min-w-0">
							<div className="text-sm font-medium">{t('settings.account.manager.logoutTitle')}</div>
							<p className="mt-0.5 text-xs text-muted-foreground">{t('settings.account.manager.logoutHint')}</p>
						</div>
						<Button type="button" variant="outline" size="sm" className="gap-1.5 rounded-lg text-xs"
							disabled={busy || avatarBusy || logoutBusy} onClick={() => setLogoutOpen(true)}><LogOut className="size-3.5" />{t('settings.account.logout')}</Button>
					</div>
					<div className="flex flex-wrap items-center justify-between gap-4 px-4 py-3.5 sm:px-5">
						<div className="min-w-0">
							<div className="text-sm font-medium text-destructive">{t('settings.account.delete.title')}</div>
							<p className="mt-0.5 text-xs text-muted-foreground">{t('settings.account.delete.hint')}</p>
						</div>
						<Button type="button" variant="ghost" size="sm" className="gap-1.5 rounded-lg bg-destructive-soft text-xs text-destructive hover:bg-destructive-soft-hover hover:text-destructive"
							disabled={busy || avatarBusy || logoutBusy} onClick={() => setDeleteOpen(true)}><Trash2 className="size-3.5" />{t('settings.account.delete.open')}</Button>
					</div>
				</div>
			</section>
			<DeleteAccountDialog open={deleteOpen} email={user.email} onClose={() => setDeleteOpen(false)} />
			<Dialog open={logoutOpen} onOpenChange={open => { if (!logoutBusy) setLogoutOpen(open); }}>
				<DialogContent showCloseButton={false} onEscapeKeyDown={e => { e.stopPropagation(); if (logoutBusy) e.preventDefault(); }}>
					<DialogHeader><DialogTitle>{t('settings.account.manager.logoutConfirmTitle')}</DialogTitle>
						<DialogDescription>{t('settings.account.manager.logoutConfirmDescription')}</DialogDescription></DialogHeader>
					<DialogFooter>
						<Button type="button" variant="outline" disabled={logoutBusy} onClick={() => setLogoutOpen(false)}>{t('common.cancel')}</Button>
						<Button type="button" variant="destructive" disabled={logoutBusy} onClick={() => void confirmLogout()}>
							{logoutBusy && <Loader2 className="size-4 animate-spin" />}{t('settings.account.logout')}</Button>
					</DialogFooter>
				</DialogContent>
			</Dialog>
		</div>
	);
}
