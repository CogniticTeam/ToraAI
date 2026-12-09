/** One catalog for the picker, Settings, system-locale detection and tests. */
export const LANGUAGE_OPTIONS = [
	{ value: 'en-GB', key: 'enGB', nativeName: 'English (UK)', englishName: 'English (United Kingdom)', chineseName: '英语（英国）', aliases: 'en-gb en-uk british uk 英國' },
	{ value: 'en-US', key: 'enUS', nativeName: 'English (US)', englishName: 'English (United States)', chineseName: '英语（美国）', aliases: 'en en-us american usa 美國' },
	{ value: 'zh', key: 'zh', nativeName: '简体中文', englishName: 'Simplified Chinese', chineseName: '简体中文', aliases: 'zh-cn zh-hans' },
	{ value: 'zh-HK', key: 'zhHK', nativeName: '繁體中文（中國香港）', englishName: 'Traditional Chinese (Hong Kong, China)', chineseName: '繁体中文（中国香港）', aliases: 'zh-hk zh-mo zh-hant-hk 香港 hong kong' },
	{ value: 'zh-TW', key: 'zhTW', nativeName: '繁體中文（中國台灣）', englishName: 'Traditional Chinese (Taiwan, China)', chineseName: '繁体中文（中国台湾）', aliases: 'zh-tw zh-hant zh-hant-tw 台湾 台灣 taiwan' },
] as const;

export type AppLanguage = (typeof LANGUAGE_OPTIONS)[number]['value'];
export const SUPPORTED_LANGUAGES: AppLanguage[] = LANGUAGE_OPTIONS.map((option) => option.value);

/** Display flags, independent of locale normalization and translation selection. */
export const LANGUAGE_FLAG_COUNTRIES = {
	'en-GB': 'gb', 'en-US': 'us', zh: 'cn', 'zh-HK': 'hk', 'zh-TW': 'cn',
} as const satisfies Record<AppLanguage, string>;


export function normalizeLanguage(value: string | null | undefined): AppLanguage | null {
	if (!value) return null;
	const normalized = value.trim().replaceAll('_', '-').toLowerCase();
	if (/^en-(?:gb|uk)(?:-|$)/.test(normalized)) return 'en-GB';
	// Keep old unqualified English preferences on the existing US copy.
	if (/^en(?:-|$)/.test(normalized)) return 'en-US';
	if (/^(?:lzh|zh-(?:classical|wenyan))(?:-|$)/.test(normalized)) return 'zh';
	if (/^zh(?:-(?:hans|hant))?-(?:hk|mo)(?:-|$)/.test(normalized)) return 'zh-HK';
	// Legacy unqualified Traditional Chinese used the Taiwan vocabulary.
	if (/^zh(?:-hant|-tw)(?:-|$)/.test(normalized)) return 'zh-TW';
	if (/^zh(?:-|$)/.test(normalized)) return 'zh';
	return null;
}

/** Account messages use the older API's language codes, independently of UI regions. */
export function messageTranslationLanguage(value: string | null | undefined): string | null {
	const language = normalizeLanguage(value);
	if (!language) return null;
	if (language.startsWith('en-')) return 'en';
	if (language === 'zh-HK' || language === 'zh-TW') return 'zh-Hant';
	return language;
}
