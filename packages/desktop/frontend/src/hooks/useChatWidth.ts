/** How wide a conversation is: messages and the composer share this width. */
import { useSyncExternalStore } from 'react';

export const CHAT_WIDTH_KEY = 'tora.chat.width';
const EVENT = 'tora:chat-width-changed';

export const CHAT_WIDTHS = ['narrow', 'medium', 'wide'] as const;
export type ChatWidth = typeof CHAT_WIDTHS[number];

/** Max width for each choice; `wide` fills the pane. */
export const CHAT_WIDTH_MAX: Record<ChatWidth, string> = { narrow: '42rem', medium: '54rem', wide: 'none' };

function read(): ChatWidth {
	try {
		const value = localStorage.getItem(CHAT_WIDTH_KEY);
		return (CHAT_WIDTHS as readonly string[]).includes(value ?? '') ? value as ChatWidth : 'wide';
	} catch {
		return 'wide';
	}
}

function subscribe(changed: () => void) {
	const storage = (event: StorageEvent) => { if (event.key === CHAT_WIDTH_KEY) changed(); };
	window.addEventListener(EVENT, changed);
	window.addEventListener('storage', storage);
	return () => {
		window.removeEventListener(EVENT, changed);
		window.removeEventListener('storage', storage);
	};
}

export function useChatWidth() {
	const width = useSyncExternalStore(subscribe, read, () => 'wide' as ChatWidth);
	return {
		width,
		setWidth: (next: ChatWidth) => {
			localStorage.setItem(CHAT_WIDTH_KEY, next);
			window.dispatchEvent(new Event(EVENT));
		},
	};
}
