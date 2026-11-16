import { LoaderCircle } from 'lucide-react';
import { useEffect, useRef, useState } from 'react';

import { Button } from '@/components/ui/button';
import { useTranslation } from '@/i18n/useI18n';
import { clearMusicLyrics, updateMusicLyrics } from '@/lib/musicLyrics';

type Result = {status:'ready'|'error';url?:string;code?:string};
type MusicBridge = {startMusic?:()=>Promise<Result>;musicSurface?:'webview'};

function MusicWebview({url}:{url:string}) {
  const host=useRef<HTMLDivElement>(null);
  useEffect(()=>{
    if(!host.current)return;
    const view=document.createElement('webview');
    view.setAttribute('partition','persist:tora-folia');
    view.setAttribute('src',url);
    view.setAttribute('aria-label','Folia');
    const onLyrics=(event:Event)=>{
      const {channel,args} = event as Event & {channel:string;args:unknown[]};
      if(channel==='tora:music-lyrics' && args?.length===1) updateMusicLyrics(args[0]);
    };
    view.addEventListener('ipc-message',onLyrics);
    view.addEventListener('did-start-loading',clearMusicLyrics);
    view.addEventListener('render-process-gone',clearMusicLyrics);
    view.addEventListener('destroyed',clearMusicLyrics);
    Object.assign(view.style,{width:'100%',height:'100%',display:'flex'});
    host.current.append(view);
    return()=>{
      view.removeEventListener('ipc-message',onLyrics);
      view.removeEventListener('did-start-loading',clearMusicLyrics);
      view.removeEventListener('render-process-gone',clearMusicLyrics);
      view.removeEventListener('destroyed',clearMusicLyrics);
      view.remove();clearMusicLyrics();
    };
  },[url]);
  return <div ref={host} className="min-h-0 w-full flex-1"/>;
}

/** The frame stays mounted after the first visit, so music continues while chatting. */
export default function MusicPlayer({active}:{active:boolean}) {
  const {t}=useTranslation();
  const nativeSurface=(window as unknown as {toraWindow?:MusicBridge}).toraWindow?.musicSurface==='webview';
  const [result,setResult]=useState<Result|null>(null),[attempt,setAttempt]=useState(0);
  useEffect(()=>{
    let alive=true;
    const bridge=(window as unknown as {toraWindow?:MusicBridge}).toraWindow;
    if(!bridge?.startMusic){setResult({status:'error',code:bridge?'not-built':'desktop-only'});return;}
    setResult(null);
    void bridge.startMusic().then(value=>{
      if(!alive)return;
      setResult(value.status==='ready'&&value.url==='http://127.0.0.1:43127/'?value:{status:'error',code:value.code});
    }).catch(()=>{if(alive)setResult({status:'error',code:'start-failed'});});
    return()=>{alive=false;};
  },[attempt]);
  const errorKey=result?.code==='desktop-only'?'desktopOnly':result?.code==='not-built'?'notBuilt':result?.code==='port-in-use'?'portBusy':'error';
  return <section hidden={!active} aria-label={t('common.music')} className="absolute inset-0 z-10 flex min-h-0 flex-col bg-background" style={!active?{display:'none'}:undefined}>
    {result?.status==='ready'?(nativeSurface?<MusicWebview url={result.url!}/>:<iframe title={t('common.music')} src={result.url} className="min-h-0 w-full flex-1 border-0" sandbox="allow-scripts allow-same-origin allow-forms allow-downloads" allow="autoplay; fullscreen" allowFullScreen referrerPolicy="no-referrer"/>):
      <div className="grid min-h-0 flex-1 place-items-center p-8"><div className="max-w-sm space-y-4 text-center text-sm text-muted-foreground">
        {!result?<><LoaderCircle className="mx-auto size-6 animate-spin motion-reduce:animate-none"/><p role="status">{t('folia.loading')}</p></>:<><p role="alert">{t('folia.'+errorKey)}</p><Button variant="outline" onClick={()=>setAttempt(value=>value+1)}>{t('folia.retry')}</Button></>}
      </div></div>}
  </section>;
}
