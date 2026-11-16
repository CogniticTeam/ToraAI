import { useEffect, type MutableRefObject } from 'react';
import { usePlaybackStore, selectDisplayLyrics, selectDisplayPlayerState } from './src/stores/usePlaybackStore';
import { findLatestActiveLineIndex } from './src/utils/appPlaybackHelpers';
import { lyricSnapshot } from './tora-lyrics-snapshot.mjs';

// Copied into the pinned Folia build. Audio time keeps advancing when the music view is hidden.
export function useToraChatLyrics(audioRef:MutableRefObject<HTMLAudioElement|null>, getDisplayElement?:()=>HTMLAudioElement|null) {
  useEffect(() => {
    const bridge = (window as unknown as {toraMusic?:{publishLyrics:(value:unknown)=>void}}).toraMusic;
    if (!bridge) return;
    let timer:ReturnType<typeof setInterval>|undefined, previous = '';
    const publish = () => {
      const state = usePlaybackStore.getState();
      const audio = getDisplayElement?.() ?? audioRef.current;
      const playing = selectDisplayPlayerState(state) === 'PLAYING' && Boolean(audio && !audio.paused && !audio.ended);
      const time = (audio?.currentTime ?? 0) - state.lyricTimelineOffsetMs / 1000;
      const lines = selectDisplayLyrics(state)?.lines ?? [];
      const value = lyricSnapshot(lines, findLatestActiveLineIndex(lines,time), time, playing);
      const serialized = JSON.stringify(value);
      if (serialized !== previous) { previous = serialized; bridge.publishLyrics(value); }
    };
    const sync = () => {
      const playing = selectDisplayPlayerState(usePlaybackStore.getState()) === 'PLAYING';
      if (playing && !timer) timer = setInterval(publish,200);
      if (!playing && timer) { clearInterval(timer); timer = undefined; }
      publish();
    };
    const unsubscribe = usePlaybackStore.subscribe(sync);
    sync();
    return () => { unsubscribe(); clearInterval(timer); bridge.publishLyrics({playing:false,original:'',translation:''}); };
  },[audioRef,getDisplayElement]);
}
