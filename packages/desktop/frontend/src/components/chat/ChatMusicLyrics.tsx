import { Music2 } from 'lucide-react';

import { useTranslation } from '@/i18n/useI18n';
import { useMusicLyrics } from '@/lib/musicLyrics';

/** A small leaf subscription keeps lyric changes out of the conversation render path. */
export function ChatMusicLyrics() {
  const {t} = useTranslation();
  const {playing,original,translation} = useMusicLyrics();
  if (!playing || !original) return null;
  return <div data-chat-music-lyrics className="pointer-events-none relative flex min-w-0 max-w-full items-center justify-center gap-2 px-3 text-xs text-muted-foreground" aria-label={t('folia.currentLyrics')}>
    <Music2 aria-hidden className="size-3 shrink-0"/>
    <span className="truncate" dir="auto">{original}{translation && <> · {translation}</>}</span>
  </div>;
}
