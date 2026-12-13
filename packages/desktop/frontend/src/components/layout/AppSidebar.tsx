import {
	BookText,
	CalendarClock,
	Gauge,
	GitPullRequest,
	Globe,
	ChevronDown,
	Languages,
	LogOut,
	Mail,
	Plus,
	Search,
	Settings,
} from 'lucide-react';
import { lazy, Suspense, useCallback, useEffect, useRef, useState } from 'react';
import { useNavigate, useLocation } from 'react-router-dom';
import { toast } from 'sonner';

import { useAccountPresence } from '@/components/auth/AccountPresence';
import { EditionBadge } from '@/components/auth/LoginAnimation';
import { NavHighlight } from '@/components/layout/NavHighlight';
import { SessionListSection } from '@/components/layout/SessionListSection';
import { Avatar, AvatarFallback, AvatarImage } from '@/components/ui/avatar';
import {
	DropdownMenu,
	DropdownMenuContent,
	DropdownMenuItem,
	DropdownMenuSeparator,
	DropdownMenuTrigger,
} from '@/components/ui/dropdown-menu';
import { Kbd } from '@/components/ui/kbd';
import {
	Sidebar,
	SidebarContent,
	SidebarFooter,
	SidebarGroup,
	SidebarGroupContent,
	SidebarHeader,
	SidebarMenu,
	SidebarMenuButton,
	SidebarMenuItem,
} from '@/components/ui/sidebar';
import { useAgents } from '@/hooks/useAgents';
import { useMacFullscreen } from '@/hooks/useMacFullscreen';
import { useSessions } from '@/hooks/useSessions';
import { useTranslation } from '@/i18n/useI18n';
import { normalizeSettingsSection, OPEN_SETTINGS_EVENT, type SettingsSection } from '@/lib/openSettings';
import { signOutAccount } from '@/utils/authLogout';
import { getEmail, getToken, getUsername } from '@/utils/authStore';
import { cloudFetch } from '@/utils/modelSync';
const MessagesDialog = lazy(async () => ({ default: (await import('@/components/dialog/MessagesDialog')).MessagesDialog }));
const LanguageDialog = lazy(async () => ({ default: (await import('@/components/dialog/LanguageDialog')).LanguageDialog }));
const SearchConversationsDialog = lazy(async () => ({ default: (await import('@/components/dialog/SearchConversationsDialog')).SearchConversationsDialog }));
const SessionImportDialog = lazy(async () => ({ default: (await import('@/components/dialog/SessionImportDialog')).SessionImportDialog }));

interface CoveyWindowBridge {
	platform?: string;
	hasNativeTitlebar?: boolean;
	isMaximized(): boolean;
	isFullScreen?(): boolean;
	onMaximizeChange(cb: (expanded: boolean) => void): (() => void) | void;
	onOpenMessagesFromNotification?: (cb: () => void) => () => void;
}

function getWindowBridge(): CoveyWindowBridge | undefined {
	return (window as unknown as { toraWindow?: CoveyWindowBridge }).toraWindow;
}

// 设置是用户触发的模态层；首屏任务页不预载它，缩短已登录用户的可交互时间。
const SettingsDialog = lazy(async () => ({
	default: (await import('@/components/dialog/SettingsDialog')).SettingsDialog,
}));

export function AppSidebar() {
	const navigate = useNavigate();
	const location = useLocation();
	const newTaskActive = /^\/chat(?:\/[\w-]+)?\/?$/.test(location.pathname);
	const { t } = useTranslation();
	const accountMenuRef = useRef<HTMLButtonElement | null>(null);
	const [settingsOpen, setSettingsOpen] = useState(false);
	const [messagesOpen, setMessagesOpen] = useState(false);
	const [languageOpen, setLanguageOpen] = useState(false);
	const [importOpen, setImportOpen] = useState(false);
	const [searchOpen, setSearchOpen] = useState(false);
	const { agents } = useAgents();
	const searchAgentId = location.pathname.match(/^\/chat\/([\w-]+)/)?.[1] ?? agents[0]?.id ?? null;
	const { sessions: searchSessions } = useSessions(searchAgentId);
	const isMac = getWindowBridge()?.platform === 'darwin' || /Mac/.test(navigator.platform);
	// ⌘K / Ctrl+K opens conversation search from anywhere in the workspace.
	useEffect(() => {
		const onKey = (event: KeyboardEvent) => {
			if (event.key.toLowerCase() !== 'k' || event.shiftKey || event.altKey || !(isMac ? event.metaKey : event.ctrlKey)) return;
			event.preventDefault();
			setSearchOpen(current => !current);
		};
		window.addEventListener('keydown', onKey);
		return () => window.removeEventListener('keydown', onKey);
	}, [isMac]);
	useEffect(() => getWindowBridge()?.onOpenMessagesFromNotification?.(() => setMessagesOpen(true)), []);
	const { unread } = useAccountPresence();
	const [settingsTab, setSettingsTab] = useState<SettingsSection>('general');
	const handleSettingsOpenChange = useCallback((open: boolean) => {
		setSettingsOpen(open);
	}, []);
	const [accountName, setAccountName] = useState(() => getUsername() || getEmail()?.split('@')[0] || 'Covey');
	const [avatarUrl, setAvatarUrl] = useState<string | null>(null);
	// 全局事件桥：任意页面 openSettings('model') → 此处打开设置窗口并定位板块
	useEffect(() => {
		const handler = (e: Event) => {
			setSettingsTab(normalizeSettingsSection((e as CustomEvent<unknown>).detail));
			setSettingsOpen(true);
		};
		window.addEventListener(OPEN_SETTINGS_EVENT, handler);
		return () => window.removeEventListener(OPEN_SETTINGS_EVENT, handler);
	}, []);

	useEffect(() => {
		let alive = true;
		const loadAccount = async () => {
			const fallbackName = getUsername() || getEmail()?.split('@')[0] || 'Covey';
			setAccountName(fallbackName);
			const token = getToken();
			if (!token) {
				setAvatarUrl(null);
				return;
			}
			try {
				const response = await cloudFetch('/auth/me');
				if (!response.ok) return;
				const body = (await response.json()) as {
					username?: string;
					email?: string;
					avatar?: string | null;
				};
				if (!alive) return;
				setAccountName(body.username || body.email?.split('@')[0] || fallbackName);
				setAvatarUrl(typeof body.avatar === 'string' && body.avatar ? body.avatar : null);
			} catch {
				// 保留本地账号信息和首字母头像作为离线兜底。
			}
		};
		const syncAccount = () => void loadAccount();
		void loadAccount();
		window.addEventListener('tora-auth-changed', syncAccount);
		return () => {
			alive = false;
			window.removeEventListener('tora-auth-changed', syncAccount);
		};
	}, []);

	// 新任务只进入草稿页，首次发送再建会话。裸 /chat 用于恢复上次会话，
	// 所以从其它页面新建时明确携带意图，避免恢复逻辑把用户送回旧会话。
	const handleNewTask = useCallback(() => {
		const agentId = location.pathname.match(/^\/chat\/([\w-]+)/)?.[1];
		navigate(agentId ? `/chat/${agentId}` : '/chat?new=1');
	}, [location.pathname, navigate]);

	// Logo 在全屏中仍显示；只有普通 macOS 窗口需要给原生按钮让位。
	const fullscreen = useMacFullscreen();
	const nativeTitlebar = getWindowBridge()?.hasNativeTitlebar === true;

	useEffect(() => {
		const bridge = (window as unknown as { toraWindow?: { onMenuCommand?: (cb: (action: string) => void) => () => void } }).toraWindow;
		return bridge?.onMenuCommand?.(action => {
			if (action === 'new-task') void handleNewTask();
			if (action === 'messages') setMessagesOpen(true);
			if (action === 'settings' || action === 'models') { setSettingsTab(action === 'models' ? 'model' : 'general'); setSettingsOpen(true); }
			if (action === 'browser') navigate('/browser');
			if (action === 'automations') navigate('/schedule');
			if (action === 'skills') navigate('/skill');
		});
	}, [handleNewTask, navigate]);

	return (
		// 展开态导航栏：256px (w-64，与 sidebar.tsx 的 SIDEBAR_WIDTH 一致)。
		// 原来用 w-80 (320px)，右侧面板（尤其内置浏览器）打开后主内容区被压到
		// 最小宽度 24rem + 面板列 20rem，窄窗口下几乎没有余量，故收窄 64px 让位。
		// 会话名本身是 truncate 的，且默认展开态下最多 6~8 个汉字就够分辨，
		// 收窄后仍可用。collapsible="none" 保证永不折叠。
		// 保留 新任务、自动化、Skill 中心、浏览器与可由管理员关闭的投票入口（频道/凭证/知识库/MCP 已隐藏，
		// 对应路由与页面仍可用，只是不在导航展示）。
		// 「自动化」复用已有的 /schedule 路由与页面（定时任务/自动化任务）。
		// 「浏览器」是全屏内置浏览器入口，复用 /browser 路由页（常驻 webview，见 BrowserPanel）。
		//
		// 拖拽区（-webkit-app-region: drag）**只**留在 SidebarHeader 的标题条上。
		// 不要把 app-drag 加到 Sidebar / SidebarContent：整条侧栏作为拖拽区时，
		// 内部再靠 app-no-drag 逐块"挖洞"在 Electron 里并不可靠（尤其
		// SidebarContent 还带 overflow-auto，Chromium 不支持滚动区当拖拽区），
		// 会表现为侧栏按钮点不动。窗口拖动有标题条 + 主内容区顶栏两处足够。
		<Sidebar collapsible="none" className="w-72! border-r-0 bg-sidebar">
			{!nativeTitlebar && <SidebarHeader className="h-12 shrink-0 p-0">
				<div data-testid="sidebar-brand" className={`app-drag flex h-12 items-center gap-2 pe-4 ${getWindowBridge()?.platform === 'darwin' && !fullscreen ? 'ps-24' : 'ps-4'}`}>
					<img src="/icon.png" alt="" width={20} height={20} draggable={false} className="size-5 shrink-0 rounded-[7px]" />
					<span className="text-[15px] font-semibold tracking-[-0.01em] text-foreground">Covey</span>
					<EditionBadge />
				</div>
			</SidebarHeader>}
			<SidebarContent>
				<SidebarGroup>
					<SidebarGroupContent>
						<SidebarMenu>
							<SidebarMenuItem key={'chat'} className="nav-highlight-host">
								<NavHighlight active={newTaskActive} />
								<SidebarMenuButton
									isActive={newTaskActive}
									data-testid="new-conversation"
									onClick={() => void handleNewTask()}
								>
									<Plus />
									<span>{t('common.new-task')}</span>
								</SidebarMenuButton>
							</SidebarMenuItem>
							<SidebarMenuItem className="nav-highlight-host">
								<NavHighlight active={false} />
								<SidebarMenuButton data-testid="open-conversation-search" className="group/search" onClick={() => setSearchOpen(true)}>
									<Search />
									<span className="flex-1">{t('conversationSearch.nav')}</span>
									<Kbd className="opacity-0 transition-opacity group-hover/search:opacity-100 group-focus-visible/search:opacity-100">{isMac ? '⌘K' : 'Ctrl K'}</Kbd>
								</SidebarMenuButton>
							</SidebarMenuItem>
							{/* 自动化：复用已有的 /schedule 路由（定时任务），置于 新任务 与 技能中心 之间 */}
							<SidebarMenuItem key={'automation'} className="nav-highlight-host">
								<NavHighlight active={location.pathname.startsWith('/schedule')} />
								<SidebarMenuButton
									id="tour-automation-nav"
									isActive={location.pathname.startsWith('/schedule')}
									onClick={() => navigate('/schedule')}
								>
									<CalendarClock />
									<span>{t('common.automation')}</span>
								</SidebarMenuButton>
							</SidebarMenuItem>
							<SidebarMenuItem className="nav-highlight-host">
								<NavHighlight active={location.pathname.startsWith('/skill')} />
								<SidebarMenuButton
									id="tour-skills-nav"
									isActive={location.pathname.startsWith('/skill')}
									onClick={() => navigate('/skill')}
								>
									<BookText />
									<span>{t('common.skill-hub')}</span>
								</SidebarMenuButton>
							</SidebarMenuItem>
							<SidebarMenuItem className="nav-highlight-host">
								<NavHighlight active={location.pathname.startsWith('/superagent')} />
								<SidebarMenuButton
									data-testid="superagent-nav"
									isActive={location.pathname.startsWith('/superagent')}
									onClick={() => navigate('/superagent')}
								>
									<GitPullRequest />
									<span>{t('superagent.title')}</span>
								</SidebarMenuButton>
							</SidebarMenuItem>
							{/* 浏览器：全屏内置浏览器，置于 技能中心 之下 */}
							<SidebarMenuItem key={'browser'} className="nav-highlight-host">
								<NavHighlight active={location.pathname.startsWith('/browser')} />
								<SidebarMenuButton
									id="tour-browser-nav"
									isActive={location.pathname.startsWith('/browser')}
									onClick={() => navigate('/browser',{state:{browserReturnTo:location.pathname.startsWith('/browser')?(location.state as {browserReturnTo?:string}|null)?.browserReturnTo:location.pathname+location.search}})}
								>
									<Globe />
									<span>{t('common.browser')}</span>
								</SidebarMenuButton>
							</SidebarMenuItem>
						</SidebarMenu>
					</SidebarGroupContent>
				</SidebarGroup>
				{/* 历史会话：菜单项之下（Covey 定制，自聊天页侧栏迁入） */}
				<SessionListSection />
			</SidebarContent>
			<SidebarFooter className="border-t border-(--sidebar-hairline) px-2 py-1.5">
				<DropdownMenu>
					<DropdownMenuTrigger asChild>
						<SidebarMenuButton ref={accountMenuRef} data-testid="account-menu-trigger" className="h-10 rounded-lg px-2 hover:bg-(--row-hover)">
							<Avatar className="size-6 rounded-full">
								<AvatarImage src={avatarUrl ?? undefined} alt={accountName} />
								<AvatarFallback className="rounded-full bg-(--clay) text-[11px] font-medium text-white">
									{accountName.slice(0, 1).toUpperCase()}
								</AvatarFallback>
							</Avatar>
							<span className="min-w-0 flex-1 truncate text-start text-[14px] text-foreground">{accountName}</span>
							<ChevronDown className="size-4 text-muted-foreground" />
						</SidebarMenuButton>
					</DropdownMenuTrigger>
					<DropdownMenuContent side="top" align="start" className="tora-account-menu w-64">
						<DropdownMenuItem onClick={() => setMessagesOpen(true)}>
							<Mail /><span className="flex-1">{t('inbox.title')}</span>
							{unread > 0 && <span className="text-xs text-muted-foreground">{unread}</span>}
						</DropdownMenuItem>
						<DropdownMenuItem
							onClick={() => {
								setSettingsTab('general');
								setSettingsOpen(true);
							}}
						>
							<Settings />
							<span>{t('common.settings')}</span>
						</DropdownMenuItem>
						<DropdownMenuItem data-testid="open-quota" onSelect={() => {
							setSettingsTab('quota');
							setSettingsOpen(true);
						}}>
							<Gauge />
							<span>{t('quotaSettings.viewQuota')}</span>
						</DropdownMenuItem>
						<DropdownMenuItem onClick={() => setLanguageOpen(true)}>
							<Languages />
							<span>{t('settings.general.language.title')}</span>
						</DropdownMenuItem>
						<DropdownMenuSeparator />
						<DropdownMenuItem data-testid="account-sign-out" onSelect={() => void signOutAccount().catch(() => toast.error(t('common.error')))}>
							<LogOut />
							<span>{t('settings.account.logout')}</span>
						</DropdownMenuItem>
					</DropdownMenuContent>
				</DropdownMenu>
			</SidebarFooter>
			{/* key=settingsTab：同一 tab 重开时靠 open effect 复位；不同 tab 重挂载强制切换 */}
			{messagesOpen && <Suspense fallback={null}><MessagesDialog onClose={() => setMessagesOpen(false)} /></Suspense>}
			{languageOpen && <Suspense fallback={null}><LanguageDialog onClose={() => setLanguageOpen(false)} /></Suspense>}
			{searchOpen && <Suspense fallback={null}><SearchConversationsDialog open={searchOpen} onOpenChange={setSearchOpen} agentId={searchAgentId} sessions={searchSessions} /></Suspense>}
			{importOpen && <Suspense fallback={null}><SessionImportDialog onClose={() => setImportOpen(false)} /></Suspense>}
			{settingsOpen && (
				<Suspense fallback={null}>
					<SettingsDialog
						key={settingsTab}
						open={settingsOpen}
						onOpenChange={handleSettingsOpenChange}
						initialTab={settingsTab}
						returnFocusRef={accountMenuRef}
						onImportSessions={() => { handleSettingsOpenChange(false); setImportOpen(true); }}
					/>
				</Suspense>
			)}
		</Sidebar>
	);
}
