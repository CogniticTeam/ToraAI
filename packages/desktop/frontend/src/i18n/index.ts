import i18n from 'i18next';
import { initReactI18next } from 'react-i18next';

import { normalizeLanguage, SUPPORTED_LANGUAGES, type AppLanguage } from './languages';
import enTranslations from './locales/en.json';
import zhTwTranslations from './locales/zh-TW.json';
import zhTranslations from './locales/zh.json';

export { LANGUAGE_OPTIONS, normalizeLanguage, SUPPORTED_LANGUAGES } from './languages';
export type { AppLanguage } from './languages';

/** 只有用户主动切换后才写入；系统自动检测结果不会持久化。 */
export const LANGUAGE_PREFERENCE_KEY = 'tora_language_preference';
const CATGIRL_PREVIOUS_LANGUAGE_KEY = 'tora_catgirl_previous_language';

export function getSystemLocale(): string | null {
	const desktopLocale = typeof window === 'undefined'
		? null
		: (window as unknown as {
			toraWindow?: { getSystemLocale?: () => string };
		}).toraWindow?.getSystemLocale?.();
	if (desktopLocale) return desktopLocale;
	if (typeof navigator === 'undefined') return null;
	return navigator.languages?.[0] ?? navigator.language ?? null;
}

export function getSystemLanguage(): AppLanguage {
	const preferred = [getSystemLocale(), ...(typeof navigator === 'undefined' ? [] : navigator.languages ?? [])];
	for (const language of preferred) {
		const supported = normalizeLanguage(language);
		if (supported) return supported;
	}
	return 'en-US';
}

export function getInitialLanguage(): AppLanguage {
	if (typeof localStorage !== 'undefined') {
		const saved = localStorage.getItem(LANGUAGE_PREFERENCE_KEY);
		const formerLanguage = /^(?:zh|ja)[-_]neko$/i.test(saved ?? '')
			? normalizeLanguage(localStorage.getItem(CATGIRL_PREVIOUS_LANGUAGE_KEY))
			: null;
		const preferred = formerLanguage ?? normalizeLanguage(saved);
		if (preferred) return preferred;
	}
	return getSystemLanguage();
}

const localeLoaders: Partial<Record<AppLanguage, () => Promise<{ default: Record<string, unknown> }>>> = {
	'en-GB': () => import('./locales/en-GB.json'),
	'zh-HK': () => import('./locales/zh-HK.json'),
};

const initPromise = i18n.use(initReactI18next)
	.init({
		resources: {
			en: { translation: enTranslations },
			'en-US': { translation: enTranslations },
			zh: { translation: zhTranslations },
			'zh-TW': { translation: zhTwTranslations },
		},
		lng: getInitialLanguage(),
		fallbackLng: { 'zh-HK': ['zh-TW', 'zh', 'en'], 'zh-TW': ['zh', 'en'], default: ['en'] },
		// Generic English is an internal fallback, not a picker option.
		supportedLngs: [...SUPPORTED_LANGUAGES, 'en'],
		load: 'currentOnly',
		interpolation: {
			escapeValue: false,
		},
	});

async function ensureLanguageResources(language: AppLanguage): Promise<void> {
	if (i18n.hasResourceBundle(language, 'translation')) return;
	const load = localeLoaders[language];
	if (!load) throw new Error(`Missing translation loader for ${language}`);
	const { default: translations } = await load();
	i18n.addResourceBundle(language, 'translation', translations, true, true);
}

/** Finish loading the initial system/preferred locale before mounting React. */
export async function initializeI18n(): Promise<void> {
	await initPromise;
	const initial = getInitialLanguage();
	if (typeof localStorage !== 'undefined') {
		const saved = localStorage.getItem(LANGUAGE_PREFERENCE_KEY);
		if (saved && normalizeLanguage(saved) === null && !/[-_]neko$/i.test(saved)) {
			localStorage.removeItem(LANGUAGE_PREFERENCE_KEY);
		} else if (saved && saved !== initial) {
			localStorage.setItem(LANGUAGE_PREFERENCE_KEY, initial);
		}
		localStorage.removeItem(CATGIRL_PREVIOUS_LANGUAGE_KEY);
	}
	try {
		await ensureLanguageResources(initial);
		if (i18n.language !== initial) await i18n.changeLanguage(initial);
	} catch (error) {
		console.warn('[i18n] Could not load initial locale:', error);
		await i18n.changeLanguage('en-US');
	}
	syncDocumentLanguage(i18n.language);
}

function syncDocumentLanguage(language: string) {
	if (typeof document === 'undefined') return;
	document.documentElement.lang = normalizeLanguage(language) ?? 'en-US';
	document.documentElement.dir = 'ltr';
	(window as unknown as { toraWindow?: { reportLanguage?: (language: string) => void } })
		.toraWindow?.reportLanguage?.(normalizeLanguage(language) ?? 'en-US');
}

syncDocumentLanguage(i18n.language);
i18n.on('languageChanged', syncDocumentLanguage);

/** 应用内所有手动语言入口都必须走这里，明确覆盖系统语言。 */
export async function setAppLanguage(language: string): Promise<void> {
	const next = normalizeLanguage(language) ?? 'en-US';
	await ensureLanguageResources(next);
	await i18n.changeLanguage(next);
	if (typeof localStorage !== 'undefined') {
		localStorage.setItem(LANGUAGE_PREFERENCE_KEY, next);
		// 清理旧版检测器自动写入的键，避免形成两套互相冲突的偏好。
		localStorage.removeItem('i18nextLng');
	}
}

/** True when no manual choice is saved, so the interface follows the system language. */
export function isFollowingSystemLanguage(): boolean {
	return typeof localStorage === 'undefined' || !normalizeLanguage(localStorage.getItem(LANGUAGE_PREFERENCE_KEY));
}

/** "Auto-detect": forget the manual choice and switch back to the system language. */
export async function followSystemLanguage(): Promise<void> {
	const next = getSystemLanguage();
	await ensureLanguageResources(next);
	await i18n.changeLanguage(next);
	if (typeof localStorage !== 'undefined') {
		localStorage.removeItem(LANGUAGE_PREFERENCE_KEY);
		localStorage.removeItem('i18nextLng');
	}
}

export default i18n;
