/**
 * Read-aloud and feedback buttons for a finished assistant reply.
 *
 * Read aloud uses the account's speech service (the same one as iOS) and falls
 * back to the system voice when it is unavailable. Feedback is sent to the
 * account service's `/tochat/feedback`, which expects UUIDs: desktop ids are
 * mapped to stable name-based UUIDs so a later change updates the same record.
 */
import { Loader2, Square, ThumbsDown, ThumbsUp, Volume2 } from 'lucide-react';
import { useEffect, useState, useSyncExternalStore } from 'react';
import { useParams } from 'react-router-dom';
import { toast } from 'sonner';

import { Button } from '@/components/ui/button';
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from '@/components/ui/dialog';
import { useTranslation } from '@/i18n/useI18n';
import { cn } from '@/lib/utils';
import { cloudFetch } from '@/utils/modelSync';

// ---------- Read aloud ----------

type Playback = { id: string; state: 'loading' | 'playing' } | null;
let playback: Playback = null;
let stopCurrent: (() => void) | null = null;
const listeners = new Set<() => void>();
const setPlayback = (next: Playback) => { playback = next; listeners.forEach(listener => listener()); };
const subscribe = (listener: () => void) => { listeners.add(listener); return () => { listeners.delete(listener); }; };

function stopReadAloud() {
	stopCurrent?.();
	stopCurrent = null;
	setPlayback(null);
}

/** Markdown read literally sounds wrong ("asterisk asterisk"); keep the words only. */
function speakable(markdown: string): string {
	return markdown
		.replace(/```[\s\S]*?```/g, ' ')
		.replace(/`([^`]*)`/g, '$1')
		.replace(/!\[[^\]]*\]\([^)]*\)/g, ' ')
		.replace(/\[([^\]]*)\]\([^)]*\)/g, '$1')
		.replace(/^\s{0,3}(#{1,6}|>|[-*+]|\d+\.)\s+/gm, '')
		.replace(/[*_~|]+/g, '')
		.replace(/\n{2,}/g, '\n')
		.trim();
}

function speakWithSystemVoice(id: string, text: string) {
	if (!('speechSynthesis' in window)) throw new Error('speech unavailable');
	const utterance = new SpeechSynthesisUtterance(text);
	utterance.lang = /[一-鿿]/.test(text) ? 'zh-CN' : document.documentElement.lang || 'en-US';
	utterance.onend = utterance.onerror = () => { if (playback?.id === id) { stopCurrent = null; setPlayback(null); } };
	stopCurrent = () => window.speechSynthesis.cancel();
	window.speechSynthesis.cancel();
	window.speechSynthesis.speak(utterance);
	setPlayback({ id, state: 'playing' });
}

async function startReadAloud(id: string, markdown: string) {
	stopReadAloud();
	const plain = speakable(markdown);
	const text = [...plain].slice(0, 10_000).join('');
	if (!text) return;
	const controller = new AbortController();
	stopCurrent = () => controller.abort();
	setPlayback({ id, state: 'loading' });
	try {
		const response = await cloudFetch('/tochat/audio/speech', { method: 'POST', body: JSON.stringify({ text }), signal: controller.signal });
		if (!response.ok) throw new Error(`speech ${response.status}`);
		const url = URL.createObjectURL(await response.blob());
		if (controller.signal.aborted) { URL.revokeObjectURL(url); return; }
		const audio = new Audio(url);
		const finish = () => { URL.revokeObjectURL(url); if (playback?.id === id) { stopCurrent = null; setPlayback(null); } };
		audio.onended = finish;
		audio.onerror = finish;
		stopCurrent = () => { audio.pause(); URL.revokeObjectURL(url); };
		await audio.play();
		setPlayback({ id, state: 'playing' });
	} catch (error) {
		if (controller.signal.aborted) return;
		// The account voice is optional; the system voice keeps the button useful offline.
		try { speakWithSystemVoice(id, text); }
		catch { setPlayback(null); throw error; }
	}
}

export function ReadAloudButton({ id, text }: { id: string; text: string }) {
	const { t } = useTranslation();
	const current = useSyncExternalStore(subscribe, () => playback);
	const mine = current?.id === id ? current.state : null;
	useEffect(() => () => { if (playback?.id === id) stopReadAloud(); }, [id]);
	const label = mine ? t('messageBubble.readAloud.stop') : t('messageBubble.readAloud.start');
	return (
		<Button variant="ghost" size="icon-xs" className={cn('text-muted-foreground', mine && 'text-foreground')} tooltip={label} aria-label={label} aria-pressed={!!mine}
			onClick={() => {
				if (mine) { stopReadAloud(); return; }
				startReadAloud(id, text).catch(() => toast.error(t('messageBubble.readAloud.failed')));
			}}>
			{mine === 'loading' ? <Loader2 className="animate-spin" /> : mine === 'playing' ? <Square className="fill-current" /> : <Volume2 />}
		</Button>
	);
}

// ---------- Feedback ----------

const REASONS = ['unsafe', 'inaccurate', 'unhelpful', 'other'] as const;
type Reason = (typeof REASONS)[number];
type Stored = { rating: 1 | -1; version: string };
const STORE_KEY = 'covey_reply_feedback';

function readStore(): Record<string, Stored> {
	try { return JSON.parse(localStorage.getItem(STORE_KEY) || '{}') as Record<string, Stored>; } catch { return {}; }
}
function writeStore(key: string, value: Stored | null) {
	const all = readStore();
	if (value) all[key] = value; else delete all[key];
	const keys = Object.keys(all);
	// Keep the record bounded; old ratings only matter for their own reply.
	for (const extra of keys.slice(0, Math.max(0, keys.length - 2000))) delete all[extra];
	localStorage.setItem(STORE_KEY, JSON.stringify(all));
}

/** Name-based UUID (SHA-256, version 8 layout) so the same input always maps to the same id. */
async function stableUuid(input: string): Promise<string> {
	const bytes = new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(`covey-desktop:${input}`))).slice(0, 16);
	bytes[6] = (bytes[6] & 0x0f) | 0x80;
	bytes[8] = (bytes[8] & 0x3f) | 0x80;
	const hex = [...bytes].map(byte => byte.toString(16).padStart(2, '0')).join('');
	return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`;
}

async function sendFeedback(input: { sessionId: string; messageId: string; answer: string; question: string; model: string; rating: -1 | 0 | 1; reasons: Reason[]; comment: string }) {
	const [conversation, message, version] = await Promise.all([
		/^[0-9a-f-]{36}$/i.test(input.sessionId) ? Promise.resolve(input.sessionId.toLowerCase()) : stableUuid(`session:${input.sessionId}`),
		stableUuid(`message:${input.sessionId}:${input.messageId}`),
		stableUuid(`version:${input.answer}`),
	]);
	const response = await cloudFetch('/tochat/feedback', {
		method: 'POST',
		body: JSON.stringify({
			conversation_id: conversation, message_id: message, version_id: version, model_id: input.model.slice(0, 256),
			rating: input.rating, reasons: input.rating === -1 ? input.reasons : [], comment: input.rating === -1 ? input.comment : '',
			question: [...input.question].slice(0, 4000).join(''), answer: [...input.answer].slice(0, 20_000).join(''),
		}),
	});
	if (!response.ok) throw new Error(`feedback ${response.status}`);
	return version;
}

export function ReplyFeedbackButtons({ messageId, answer, question, model }: { messageId: string; answer: string; question: string; model: string }) {
	const { t } = useTranslation();
	const { sessionId = '' } = useParams();
	const key = `${sessionId}:${messageId}`;
	const [rating, setRating] = useState<1 | -1 | 0>(() => readStore()[key]?.rating ?? 0);
	const [busy, setBusy] = useState(false);
	const [dialog, setDialog] = useState(false);
	const [reasons, setReasons] = useState<Reason[]>([]);
	const [comment, setComment] = useState('');

	const submit = async (next: 1 | -1 | 0, chosen: Reason[] = [], text = '') => {
		if (!sessionId || busy) return false;
		setBusy(true);
		try {
			const version = await sendFeedback({ sessionId, messageId, answer, question, model, rating: next, reasons: chosen, comment: text.trim() });
			writeStore(key, next ? { rating: next, version } : null);
			setRating(next);
			return true;
		} catch {
			toast.error(t('messageBubble.feedback.failed'));
			return false;
		} finally { setBusy(false); }
	};

	const upLabel = t('messageBubble.feedback.good');
	const downLabel = t('messageBubble.feedback.bad');
	return (
		<>
			<Button variant="ghost" size="icon-xs" className={cn('text-muted-foreground', rating === 1 && 'text-foreground')} tooltip={upLabel} aria-label={upLabel} aria-pressed={rating === 1}
				disabled={busy} onClick={() => void submit(rating === 1 ? 0 : 1)}>
				<ThumbsUp className={cn(rating === 1 && 'fill-current')} />
			</Button>
			<Button variant="ghost" size="icon-xs" className={cn('text-muted-foreground', rating === -1 && 'text-foreground')} tooltip={downLabel} aria-label={downLabel} aria-pressed={rating === -1}
				disabled={busy} onClick={() => { if (rating === -1) void submit(0); else { setReasons([]); setComment(''); setDialog(true); } }}>
				<ThumbsDown className={cn(rating === -1 && 'fill-current')} />
			</Button>
			<Dialog open={dialog} onOpenChange={open => { if (!busy) setDialog(open); }}>
				<DialogContent className="sm:max-w-md" data-testid="reply-feedback-dialog">
					<DialogHeader>
						<DialogTitle>{t('messageBubble.feedback.title')}</DialogTitle>
						<DialogDescription>{t('messageBubble.feedback.description')}</DialogDescription>
					</DialogHeader>
					<form id="reply-feedback" className="space-y-3" onSubmit={async event => {
						event.preventDefault();
						if (await submit(-1, reasons, comment)) { setDialog(false); toast.success(t('messageBubble.feedback.thanks')); }
					}}>
						<div className="flex flex-wrap gap-2" role="group" aria-label={t('messageBubble.feedback.reasons')}>
							{REASONS.map(reason => {
								const on = reasons.includes(reason);
								return (
									<button key={reason} type="button" aria-pressed={on} disabled={busy}
										onClick={() => setReasons(current => on ? current.filter(item => item !== reason) : [...current, reason])}
										className={cn('h-8 rounded-lg border px-3 text-[13px] transition-colors', on ? 'border-foreground/30 bg-accent text-foreground' : 'border-border text-muted-foreground hover:bg-row-hover hover:text-foreground')}>
										{t(`messageBubble.feedback.reason.${reason}`)}
									</button>
								);
							})}
						</div>
						<textarea value={comment} maxLength={2000} disabled={busy} onChange={event => setComment(event.target.value)}
							placeholder={t('messageBubble.feedback.placeholder')} aria-label={t('messageBubble.feedback.placeholder')}
							className="min-h-28 w-full resize-none rounded-xl border border-input bg-background px-3 py-2.5 text-[13px] leading-5 outline-none placeholder:text-muted-foreground focus:border-ring focus:ring-2 focus:ring-ring/20" />
						<p className="text-xs text-muted-foreground">{t('messageBubble.feedback.privacy')}</p>
					</form>
					<DialogFooter>
						<Button type="button" variant="outline" disabled={busy} onClick={() => setDialog(false)}>{t('common.cancel')}</Button>
						<Button type="submit" form="reply-feedback" disabled={busy || (!reasons.length && !comment.trim())}>
							{busy && <Loader2 className="size-4 animate-spin" />}{t('messageBubble.feedback.submit')}
						</Button>
					</DialogFooter>
				</DialogContent>
			</Dialog>
		</>
	);
}
