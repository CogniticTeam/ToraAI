import { ReplyFinishedReason } from '@agentscope-ai/agentscope/event';
import {
	type ContentBlock,
	getContentBlocks,
	type Msg,
	type TextBlock,
	type ToolCallBlock,
} from '@agentscope-ai/agentscope/message';
import {
	TriangleAlert,
} from 'lucide-react';
import React, { useCallback, useEffect, useMemo, useState } from 'react';
import { toast } from 'sonner';


import {DeletableMessage, type DeleteMessage} from './DeletableMessage';
import {
	type SlashItem,
	commandsToSlashItems,
	fromLibrary as libraryToSlashItems,
} from './SlashCommandMenu';
import { useChatAutoScroll } from './useChatAutoScroll';
import { Button } from '../ui/button';
import { skillApi, type SkillView, type SkillRecord } from '@/api';
import type { GitStatus } from '@/api';
import type { KnowledgeBaseView, Skill, UserCommand } from '@/api';
import { getDesktopPluginBridge, isDesktopPluginSkillId, useDesktopPluginContributions } from '@/api/desktopPlugins';
import { ASMessageBubble, AssistantThinkingMessage } from '@/components/chat/ASMessageBubble.tsx';
import { ConfirmCard } from '@/components/chat/ConfirmCard.tsx';
import { ContextRing } from '@/components/chat/ContextRing';
import { FlipCard } from '@/components/chat/FlipCard.tsx';
import { TextInput } from '@/components/chat/TextInput.tsx';
import { WorkspacePicker } from '@/components/dialog/WorkspacePicker';
import { Alert, AlertAction, AlertDescription, AlertTitle } from '@/components/ui/alert.tsx';
import {
	MessageScroller,
	MessageScrollerButton,
	MessageScrollerContent,
	MessageScrollerItem,
	MessageScrollerProvider,
	MessageScrollerViewport,
} from '@/components/ui/message-scroller.tsx';
import { Spinner } from '@/components/ui/spinner';
import { CHAT_WIDTH_MAX, useChatWidth } from '@/hooks/useChatWidth';
import type { ReplyPhase } from '@/hooks/useMessages';
import { useSkills } from '@/hooks/useSkills';
import { useTranslation } from '@/i18n/useI18n';
import {restoreUIScroll} from '@/lib/uiCheckpoint';
import { cn } from '@/lib/utils';
import { getEmail, getUsername } from '@/utils/authStore';

/** How long a load may run before it is worth showing a spinner. */
const SPINNER_DELAY_MS = 150;

/**
 * A gap this long between two messages gets a marker stamping when the
 * conversation resumed — long enough that it *was* resumed, rather than
 * merely paused to read the last reply.
 */


/** Claude Desktop-style salutation: the part of the day, then the account name. */
function timeGreetingKey(hour: number) {
	if (hour >= 5 && hour < 12) return 'chat.greetingMorning';
	if (hour >= 12 && hour < 18) return 'chat.greetingAfternoon';
	if (hour >= 18 && hour < 23) return 'chat.greetingEvening';
	return 'chat.greetingNight';
}

function Greeting({ text }: { text: string }) {
	return <h1
		data-chat-greeting
		className="relative mx-auto max-w-full text-[clamp(1.5rem,2.1vw,1.875rem)] font-semibold leading-[1.25] tracking-[-0.02em] text-balance text-foreground [overflow-wrap:anywhere] motion-safe:animate-fade-up"
	>
		<span>{text}</span>
	</h1>;
}

/** Text of the nearest user turn before `index`, for reply feedback context. */
function previousUserText(messages: Msg[], index: number): string {
	for (let at = index - 1; at >= 0; at -= 1) {
		const message = messages[at];
		if (message.role !== 'user') continue;
		return message.content.flatMap(block => block.type === 'text' ? [block.text] : []).join('\n');
	}
	return '';
}

interface ChatContentProps {
	onDeleteMessage?: DeleteMessage;
	/** Mode-specific content; the default work composer layout stays unchanged. */
	greetingOverride?: string;
	showWorkspace?: boolean;
	composerVariant?: 'default' | 'capsule';
	autoFocusInput?: boolean;
	msgs: Msg[];
	/**
	 * Whether the history for the currently selected session is still on
	 * the wire. Takes precedence over {@link msgs}, which still holds the
	 * *previous* session's messages until the fetch effect clears them.
	 */
	loading?: boolean;
	/**
	 * Reply lifecycle phase from ``useMessages`` — forwarded to
	 * ``TextInput`` so the single send / stop button can pick its
	 * icon, tooltip, disabled state and click handler from one source.
	 */
	phase: ReplyPhase;
	disabled: boolean;
	sendDisabled?: boolean;
	onSend: (content: ContentBlock[], autoContext?: ContentBlock[], selectedSkills?: SlashItem[]) => void | Promise<void>;
	onUserConfirm: (
		toolCall: ToolCallBlock,
		confirm: boolean,
		replyId: string,
		rules?: ToolCallBlock['suggested_rules'],
	) => Promise<void>;
	autoComplete?: (input: string) => string | null;
	className?: string;
	/** Called when the user clicks the stop button. */
	onInterrupt?: () => void;
	onResume?: (replyId: string) => Promise<void>;
	/**
	 * Optional content pinned at the bottom of the chat — between the
	 * message scroll area and the text input (e.g. pending subagent HITL
	 * cards on a team leader's view). Rendered below the conversation so
	 * a pending confirmation sits next to the input, where the user is
	 * looking, rather than scrolled off the top.
	 */
	footerSlot?: React.ReactNode;
	composerNotice?: string;
	/** @see TextInputProps.allowedInputTypes */
	allowedInputTypes: string[];
	/** @see TextInputProps.fileProcessor */
	fileProcessor: (file: File) => Promise<ContentBlock | null>;
	/** Current working directory, relative to the workspace root. */
	cwd: string | null;
	/** 当前目录对应的项目展示名；空态欢迎语会使用它保持项目上下文。 */
	projectName?: string | null;
	/** Persists a new working directory. */
	onCwdChange: (cwd: string | null) => void | Promise<void>;
	/** Git state still feeds the agent's silent project context. */
	git?: GitStatus | null;
	/** Skills currently attached to this session's workspace, used by the "tools" context source. */
	workspaceSkills?: Skill[];
	/** Knowledge bases visible to the user; used by the "tools" context source. */
	workspaceKnowledgeBases?: KnowledgeBaseView[];
	/**
	 * The user's own slash commands (`~/.tora/commands/*.md` and
	 * `<cwd>/.tora/commands/*.md`). They appear above the skills in the
	 * `/` menu; picking one fills the composer with its body.
	 */
	userCommands?: UserCommand[];
	/**
	 * Live controls rendered in the composer footer. Owned by ChatViewport,
	 * which holds model and permission state.
	 */
	modelControl?: React.ReactNode;
	permissionControl?: React.ReactNode;
	/** Context-window usage for the ring at the end of the row under the composer. */
	contextUsage?: { used?: number | null; total?: number | null };
}

const ChatContentComponent: React.FC<ChatContentProps> = ({
	greetingOverride,
	showWorkspace = true,
	composerVariant = 'capsule',
	autoFocusInput = true,
	msgs: allMessages,
	onDeleteMessage,
	loading = false,
	phase,
	disabled,
	sendDisabled,
	onSend,
	onUserConfirm,
	autoComplete,
	className,
	onInterrupt,
	onResume,
	footerSlot,
	composerNotice,
	allowedInputTypes,
	fileProcessor,
	cwd,
	projectName = null,
	onCwdChange,
	git,
	modelControl,
	permissionControl,
	contextUsage,
	workspaceSkills,
	workspaceKnowledgeBases,
	userCommands,
}) => {
	useEffect(()=>restoreUIScroll(),[]);
	const { t } = useTranslation();
	// Hide retired model-switch notices without modifying saved conversation history.
	const msgs = useMemo(() => allMessages.filter(message => !(message.role === 'system' && message.metadata?.kind === 'model_switch')), [allMessages]);
	const latestReply = msgs.at(-1);
	const interrupted = latestReply?.finished_reason === ReplyFinishedReason.INTERRUPTED;
	const limitReached = latestReply?.finished_reason === ReplyFinishedReason.EXCEED_MAX_ITERS;
	// 空态没有消息视口；进入会话后跟随新消息，手动上滑时暂停。
	const isEmpty = !loading && msgs.length === 0;
	const { viewportRef, contentRef, onScroll, onWheel, onKeyDown, pause, resume: resumeAutoScroll } = useChatAutoScroll(!loading && !isEmpty);

	// ─────── silent auto-context ───────
	// Each send attaches an "auto_context" block alongside the user's
	// content: cwd + git, the last few turns of this session, and the
	// skills / knowledge bases attached to the workspace. The block goes
	// to the backend as a separate channel — the model sees it, the
	// user's bubble does not. There is no toggle, no chip, no "skip"
	// affordance: the load is invisible by design. The one escape hatch
	// we previously exposed lived on the premise the context was shown;
	// that premise is gone.
	const contextBlocks = useMemo<ContentBlock[]>(() => {
		// Ordinary Covey Chat already sends the role-preserving session history.
		if (!showWorkspace) return [];
		const sections: string[] = [];

		// Section 1 — workspace + git. The single most useful thing the
		// model needs to ground "the current file" / "this repo".
		{
			const lines: string[] = [];
			if (cwd) lines.push(`- CWD: ${cwd}`);
			else lines.push('- CWD: workspace root');
			if (git) {
				if (git.branch) lines.push(`- Git branch: ${git.branch}`);
				else if (git.head) lines.push(`- Git HEAD: ${git.head.slice(0, 7)}`);
				if (git.ahead || git.behind) {
					lines.push(
						`- Ahead/behind upstream: ${git.ahead ?? 0}/${git.behind ?? 0}`,
					);
				}
				if (git.staged || git.unstaged || git.untracked) {
					lines.push(
						`- Working tree: ${git.staged} staged, ${git.unstaged} unstaged, ${git.untracked} untracked`,
					);
				}
				if (git.insertions || git.deletions) {
					lines.push(`- Diff vs HEAD: +${git.insertions}/-${git.deletions}`);
				}
			}
			sections.push(lines.join('\n'));
		}

		// Section 2 — last few turns. Captured at *send* time, before any
		// compaction, so the model has a coherent snapshot even mid-summary.
		if (msgs.length > 0) {
			const tail = msgs.slice(-6);
			const fmt = tail
				.map((m) => {
					const text = m.content
						.filter((b: ContentBlock) => b.type === 'text')
						.map((b: ContentBlock & { text?: string }) => b.text ?? '')
						.join(' ')
						.trim();
					if (!text) return null;
					const label = m.role === 'user' ? 'User' : 'Assistant';
					return `${label}: ${text.length > 240 ? text.slice(0, 240) + '…' : text}`;
				})
				.filter((s): s is string => s !== null);
			if (fmt.length) sections.push(fmt.join('\n'));
		}

		// Section 3 — what tools the workspace is wired with.
		{
			const lines: string[] = [];
			const enabledSkills = (workspaceSkills ?? []).map((s) => s.name).filter(Boolean);
			if (enabledSkills.length) lines.push(`- Skills: ${enabledSkills.join(', ')}`);
			const enabledKBs = (workspaceKnowledgeBases ?? [])
				.map((k) => k.name)
				.filter(Boolean);
			if (enabledKBs.length) lines.push(`- Knowledge bases: ${enabledKBs.join(', ')}`);
			if (lines.length) sections.push(lines.join('\n'));
		}

		// Empty when there is nothing useful to add — sending an empty
		// block would still cost a round-trip and a confusing "[Loaded
		// context]" line on the model side. Bail outright.
		if (sections.length === 0) return [];

		const text = `[Loaded context]\n${sections.join('\n\n')}`;
		return [
			{
				id: crypto.randomUUID(),
				type: 'text',
				text,
				created_at: new Date().toISOString(),
			} as TextBlock,
		];
	}, [showWorkspace, cwd, git, msgs, workspaceSkills, workspaceKnowledgeBases]);

	// ─────── Skill auto-context ───────
	// The user's installed skills are the items the slash menu offers. We
	// pull the library up here so TextInput stays focused on input, and so
	// the markdown bodies resolve at send time without prop drilling.
	const library = useSkills();
	const plugins = useDesktopPluginContributions();
	const allSkills = useMemo(() => [...library.skills, ...(plugins?.skills ?? [])], [library.skills, plugins?.skills]);
	// Commands first, then skills. They read as two kinds of thing — a
	// command fills the composer, a skill gets attached — so the order is
	// what tells the user which is which before they hover anything.
	const slashItems = useMemo<SlashItem[]>(
		() => [
			...commandsToSlashItems([...(userCommands ?? []), ...(plugins?.commands ?? [])]),
			...libraryToSlashItems(allSkills),
		],
		[userCommands, plugins?.commands, allSkills],
	);
	const skillSpecsRef = React.useRef<Map<string, Promise<SkillView>>>(new Map());
	const getSkillRecord = useCallback((id: string): Promise<SkillRecord | SkillView> => {
		const cache = skillSpecsRef.current;
		let p = cache.get(id);
		if (!p) {
			p = skillApi
				.get(id)
				.catch((e): SkillView => {
					cache.delete(id);
					console.warn('[skill] getSkillRecord failed for', id, e?.message ?? e);
					return {
						id,
						name: id,
						enabled: false,
						display_name: null,
						description: '',
						tags: [],
						author: null,
						icon_url: null,
						url: null,
						hub_id: null,
						card_id: null,
						version: null,
					};
				});
			cache.set(id, p);
		}
		return p;
	}, []);

	/**
	 * Resolve all picked skills (fetches markdown if not cached) and build a
	 * single text block to inject into the LLM-side ``internal`` channel.
	 * Returns ``[]`` when nothing is picked so the caller can skip the merge.
	 *
	 * Markdown-less skills fall back to ``description`` rather than nothing —
	 * the model still benefits from the listing copy.
	 */
	const buildSkillContext = useCallback(
		async (selection: SlashItem[] | undefined): Promise<ContentBlock[]> => {
			// Desktop plugin instructions are resolved against the active revision on the host.
			const picked = (selection ?? []).filter(item => !isDesktopPluginSkillId(item.id));
			if (picked.length === 0) return [];
			const records = await Promise.all(picked.map((p) => getSkillRecord(p.id)));
			const lines: string[] = [];
			for (let i = 0; i < picked.length; i += 1) {
				const p = picked[i];
				const r = records[i];
				const label = p.display_name || p.name;
				// ``markdown`` exists on SkillRecord (the successful ``skillApi.get``
				// path) but not on the placeholder SkillView returned on failure.
				// The optional-chain keeps the type honest and lets TS narrow.
				const md = (r as SkillRecord).markdown || '';
				lines.push(
					md.trim().length > 0
						? `### ${label}\n\n${md}`
						: `### ${label}\n\n${p.description || '(no description)'}`,
				);
			}
			return [
				{
					id: crypto.randomUUID(),
					type: 'text',
					text: `[Selected skills]\n\n${lines.join('\n\n---\n\n')}`,
					created_at: new Date().toISOString(),
				} as TextBlock,
			];
		},
		[getSkillRecord],
	);

	// 请求触发与 SSE 首个可见块之间存在短暂空窗。用 state 而非 ref 记录流已
	// 开始，既让 React 生命周期可追踪，也避免异步 render 中修改 ref 的竞态。
	const [waitingForFirstResponse, setWaitingForFirstResponse] = useState(false);

	// Wrap onSend so the silent context block (cwd/git/turns/tools) plus the
	// picked-skill specs travel together as ``auto_context`` — appended to the
	// user-visible bubble only on the model side, never in the local Msg[] that
	// drives ASMessageBubble.
	const handleSend = useCallback(
		async (blocks: ContentBlock[], pickedSkills?: SlashItem[]) => {
			resumeAutoScroll();
			// 本地状态先于 SSE 生命周期：技能上下文构建、创建首个会话以及
			// 服务端接受 trigger 都可能造成短暂空窗，不能让“思考中”漏掉。
			setWaitingForFirstResponse(true);
			try {
				const skillCtx = await buildSkillContext(pickedSkills);
				const fullContext = [...contextBlocks, ...skillCtx];
				await onSend(blocks, fullContext.length > 0 ? fullContext : undefined, pickedSkills);
			} catch (error) {
				toast.error(error instanceof Error ? error.message : t('common.error'));
			} finally {
				// Trigger failures can return to idle before React ever observes streaming.
				setWaitingForFirstResponse(false);
			}
		},
		[onSend, contextBlocks, buildSkillContext, resumeAutoScroll, t],
	);
	// Only a session that finished loading with nothing in it is empty.
	// Treating "no messages yet" as empty would flash the greeting over
	// every session that does have history.
	// 从用户消息发出到第一个文本块或工具调用抵达 SSE 之间，模型已有任务
	// 但还没有可渲染内容。仅看最后一条消息，避免历史里旧的 assistant 回复
	// 错误地遮住当前轮的占位提示。
	const tailMessage = msgs[msgs.length - 1];
	const hasFirstAssistantContent =
		tailMessage?.role === 'assistant' && tailMessage.content.length > 0;
	const isWaitingForFirstResponse =
		!hasFirstAssistantContent && (waitingForFirstResponse ||
		phase === 'streaming' &&
		(!tailMessage ||
			tailMessage.role !== 'assistant' ||
			tailMessage.content.length === 0));
	// REPLY_START 之前使用独立 AI 占位；之后交由本轮 assistant 气泡承接。
	const waitingAssistantMessage = isWaitingForFirstResponse && tailMessage?.role === 'assistant'
		? tailMessage : undefined;

	// A spinner that appears and vanishes inside a couple of frames reads
	// as a flicker, not as feedback — so hold it back until the load has
	// gone on long enough to be worth reporting. The gap renders blank,
	// which is invisible at this duration.
	const [showSpinner, setShowSpinner] = useState(false);
	useEffect(() => {
		if (!loading) {
			setShowSpinner(false);
			return;
		}
		const timer = setTimeout(() => setShowSpinner(true), SPINNER_DELAY_MS);
		return () => clearTimeout(timer);
	}, [loading]);

	const toConfirmedToolCalls = useMemo(() => {
		if (msgs.length === 0) return [];

		const lastMsg = msgs[msgs.length - 1];
		return getContentBlocks(lastMsg, 'tool_call')
			.filter((tc) => tc.state === 'asking')
			.map((tc) => ({ replyId: lastMsg.id, toolCall: tc }));
	}, [msgs]);
	const accountName = getUsername() || getEmail()?.split('@')[0] || '';
	const timeGreeting = t(timeGreetingKey(new Date().getHours()));
	const greeting = greetingOverride ?? (projectName
		? t('chat.greetingProject', { project: projectName })
		: accountName ? t('chat.greetingWithName', { greeting: timeGreeting, name: accountName }) : timeGreeting);

	// On an empty session the prompt and the input centre together, so every box
	// down to the message list shrinks to its content instead of filling.
	const { width: chatWidth } = useChatWidth();
	return (
		<div
			data-chat-empty={isEmpty}
			data-chat-width={chatWidth}
			style={{ '--chat-max': CHAT_WIDTH_MAX[chatWidth] } as React.CSSProperties}
			className={cn(
				'flex flex-col h-full w-full items-center gap-4 [container-type:inline-size] [--chat-gutter:clamp(1rem,3cqw,2rem)]',
				isEmpty && 'justify-center',
				className,
			)}
		>
			{loading ? (
				<div className="flex flex-1 w-full items-center justify-center">
					{showSpinner ? <Spinner className="size-5 text-muted-foreground" /> : null}
				</div>
			) : isEmpty ? (
				// 空态标题保持纯文字。Electron 对文字背景裁剪的兼容渲染曾将
				// 渐变标题错误绘制成整块白色矩形，因此不再依赖 background-clip。
				<div className="relative flex w-full max-w-[46rem] flex-col items-center gap-3 px-4 text-center">
					<Greeting key={greeting} text={greeting} />
				</div>
			) : (
				<MessageScrollerProvider autoScroll={false} defaultScrollPosition={'end'}>
					<MessageScroller>
						<MessageScrollerViewport
							ref={viewportRef}
							onScroll={onScroll}
							onWheel={onWheel}
							onTouchMove={pause}
							onKeyDown={onKeyDown}
						>
							<MessageScrollerContent ref={contentRef} className="mx-auto w-full max-w-[calc(var(--chat-max)+var(--chat-gutter)*2)] pt-6 pb-2 px-[var(--chat-gutter)]">
								{msgs.map((message, index) => {
									return (
										<MessageScrollerItem
											key={message.id}
											messageId={message.id}
										>
											<DeletableMessage id={message.id} onDelete={onDeleteMessage} enabled={phase === 'idle' && !loading && message.role !== 'system'} hasNext={index < msgs.length - 1}>
											{deleteAction => <>
										<ASMessageBubble
											message={message}
												deleteAction={deleteAction}
												isGenerating={phase !== 'idle' && message.role === 'assistant' && index === msgs.length - 1}
											skillLibrary={allSkills}
											onUserConfirm={onUserConfirm}
											showThinking={message === waitingAssistantMessage}
											showTimestamp
											question={message.role === 'assistant' ? previousUserText(msgs, index) : undefined}
										/>
									</>}
										</DeletableMessage>
										</MessageScrollerItem>
									);
								})}
								{isWaitingForFirstResponse && !waitingAssistantMessage && (
									<MessageScrollerItem messageId="pending-assistant">
										<AssistantThinkingMessage />
									</MessageScrollerItem>
								)}
								{latestReply && (limitReached || (interrupted && onResume)) && phase === 'idle' && (
										<Alert
											variant={'default'}
											className="border-amber-200 bg-amber-50 text-amber-900 dark:border-amber-900 dark:bg-amber-950 dark:text-amber-50"
										>
											<TriangleAlert />
											<AlertTitle>
												{t(interrupted ? 'chat.runInterrupted.title' : 'chat.maxItersExceeded.title')}
											</AlertTitle>
											<AlertDescription>
												{t(interrupted ? 'chat.runInterrupted.description' : 'chat.maxItersExceeded.description')}
											</AlertDescription>
											<AlertAction>
												<Button
													size={'xs'}
													data-testid="resume-task"
													disabled={disabled || sendDisabled}
													onClick={() => {
														if (onResume) {
															void onResume(latestReply.id);
															return;
														}
														onSend([
															{
																id: crypto.randomUUID(),
																type: 'text',
																text: t(
																	'chat.maxItersExceeded.continue',
																),
																created_at:
																	new Date().toISOString(),
																finished_at:
																	new Date().toISOString(),
															} as TextBlock,
														]);
													}}
												>
													{t('chat.maxItersExceeded.continue')}
												</Button>
											</AlertAction>
										</Alert>
									)}
							</MessageScrollerContent>
						</MessageScrollerViewport>
						<MessageScrollerButton className="rounded-rect" behavior="instant" onClick={resumeAutoScroll} />
					</MessageScroller>
				</MessageScrollerProvider>
			)}

			{/* 输入区不随 loading 卸载：会话切换/恢复的加载窗口里，整块卸载会
			    连带拆掉 WorkspacePicker 与模型选择器——打开一半的弹层被销毁、
			    点击全部落空，用户视角就是"选不了文件夹、选不了模型、点不动"。
			    loading 只影响上方消息区（spinner 有 SPINNER_DELAY_MS 延迟，
			    短窗几乎无感），输入区始终可用。 */}
			{/* In a conversation the composer and the messages share the width chosen in settings; the new-chat page keeps it centered. */}
			<div className={cn('relative mx-auto w-[calc(100%-var(--chat-gutter)*2)] pb-1.5', isEmpty ? 'max-w-[46rem]' : 'max-w-(--chat-max)')}>
					<FlipCard
						visible={toConfirmedToolCalls.length > 0 || footerSlot !== null}
						className="absolute bottom-full left-0 right-0 z-50 mx-auto mb-2 max-w-[46rem]"
					>
						{toConfirmedToolCalls.length > 0 ? (
							<ConfirmCard
								key={`${toConfirmedToolCalls[0].replyId}:${toConfirmedToolCalls[0].toolCall.id}`}
								toolCall={toConfirmedToolCalls[0].toolCall}
								onUserConfirm={(confirm, rules) =>
									onUserConfirm(
										toConfirmedToolCalls[0].toolCall,
										confirm,
										toConfirmedToolCalls[0].replyId,
										rules,
									)
								}
							/>
						) : (
							footerSlot
						)}
					</FlipCard>
					{/* 新聊天保留项目入口；已创建的会话直接显示输入卡片。 */}
					<TextInput
						autoFocus={autoFocusInput}
						notice={composerNotice}
						variant={composerVariant}
						className="w-full"
						onSend={handleSend}
						commandItems={slashItems}
						skillCatalogReady={!library.loading && !library.error && (!getDesktopPluginBridge() || plugins !== undefined)}
						disabled={disabled}
						sendDisabled={sendDisabled}
						autoComplete={autoComplete}
						allowedInputTypes={allowedInputTypes}
						fileProcessor={fileProcessor}
						phase={phase}
						onInterrupt={onInterrupt}
						footerLeft={contextUsage ? <>{permissionControl}<ContextRing {...contextUsage} /></> : permissionControl}
						footerRight={modelControl}
						metaLeft={isEmpty && showWorkspace ? (
							<div className="composer-context flex min-w-0 items-center">
								<WorkspacePicker
									value={cwd}
									onChange={onCwdChange}
									composer
									className="max-w-full shrink-0 bg-transparent px-2 text-[13px] font-normal text-foreground hover:bg-accent"
								/>
							</div>
						) : undefined}
					/>
				</div>
		</div>
	);
};

export const ChatContent = React.memo(ChatContentComponent);
