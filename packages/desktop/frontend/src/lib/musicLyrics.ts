import { useSyncExternalStore } from 'react';

export type MusicLyrics = { playing:boolean; original:string; translation:string };
const EMPTY:MusicLyrics = {playing:false,original:'',translation:''};
const SETTING = 'tora.music.chatLyrics';
const SETTING_EVENT = 'tora:music-lyrics-setting';
let current = EMPTY;
const listeners = new Set<()=>void>();

export function updateMusicLyrics(value:unknown) {
  if (!value || typeof value !== 'object') return;
  const entry = value as Record<string,unknown>;
  if (typeof entry.playing !== 'boolean' || typeof entry.original !== 'string' || typeof entry.translation !== 'string') return;
  const clean = (text:string) => text.replace(/\s+/g,' ').trim().slice(0,2048);
  const original = entry.playing ? clean(entry.original) : '';
  const translation = original ? clean(entry.translation) : '';
  const next = {playing:entry.playing,original,translation:translation === original || /^[\s/\\|·….\-–—]*$/.test(translation) ? '' : translation};
  if (current.playing === next.playing && current.original === next.original && current.translation === next.translation) return;
  current = next;
  listeners.forEach(listener=>listener());
}

export function clearMusicLyrics() { updateMusicLyrics(EMPTY); }
function subscribe(listener:()=>void) {listeners.add(listener);return ()=>{listeners.delete(listener);};}
function enabled() {try{return localStorage.getItem(SETTING)!=='0';}catch{return true;}}
function subscribeSetting(listener:()=>void) {
  const storage=(event:StorageEvent)=>{if(event.key===SETTING || event.key===null)listener();};
  window.addEventListener('storage',storage);window.addEventListener(SETTING_EVENT,listener);
  return ()=>{window.removeEventListener('storage',storage);window.removeEventListener(SETTING_EVENT,listener);};
}
export function setChatLyricsEnabled(value:boolean) {
  try {localStorage.setItem(SETTING,value?'1':'0');}catch{/* Storage may be unavailable. */}
  window.dispatchEvent(new Event(SETTING_EVENT));
}
export function useChatLyricsEnabled() {return useSyncExternalStore(subscribeSetting,enabled,()=>true);}
const noSubscription = () => () => {};
const emptySnapshot = () => EMPTY;
const snapshot = () => current;
export function useMusicLyrics() {
  const show = useChatLyricsEnabled();
  return useSyncExternalStore(show?subscribe:noSubscription,show?snapshot:emptySnapshot,emptySnapshot);
}
