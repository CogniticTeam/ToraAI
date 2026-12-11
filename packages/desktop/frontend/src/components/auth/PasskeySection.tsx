/** Account settings → Passkeys: list, add (browser hand-off) and remove. */
import {KeyRound,Loader2,Plus,Trash2} from 'lucide-react';
import {useCallback,useEffect,useState} from 'react';

import {PasskeyAddDialog} from './PasskeyPrompt';
import {Button} from '@/components/ui/button';
import {Dialog,DialogContent,DialogDescription,DialogFooter,DialogHeader,DialogTitle} from '@/components/ui/dialog';
import {useTranslation} from '@/i18n/useI18n';
import {AuthFlowError} from '@/lib/authFlow';
import {listPasskeys,removePasskey,type PasskeySummary} from '@/lib/passkeys';

const INPUT='h-10 w-full rounded-lg border border-input bg-muted px-3 text-sm outline-none placeholder:text-muted-foreground focus:ring-2 focus:ring-ring';

export function PasskeySection(){
 const{t,i18n}=useTranslation();const copy=(key:string,values?:Record<string,unknown>)=>t(`authFlow.passkey.${key}`,values);
 const[keys,setKeys]=useState<PasskeySummary[]|null>(null),[loadError,setLoadError]=useState(false);
 const[adding,setAdding]=useState(false),[removing,setRemoving]=useState<PasskeySummary|null>(null);
 const[password,setPassword]=useState(''),[needPassword,setNeedPassword]=useState(false),[busy,setBusy]=useState(false),[removeError,setRemoveError]=useState<string|null>(null);
 const date=(value:string|null)=>value?new Intl.DateTimeFormat(i18n.language,{dateStyle:'medium'}).format(new Date(value)):'';

 const load=useCallback((signal?:AbortSignal)=>{
  setLoadError(false);
  listPasskeys(signal).then(list=>{if(!signal?.aborted)setKeys(list);}).catch(()=>{if(!signal?.aborted)setLoadError(true);});
 },[]);
 useEffect(()=>{const controller=new AbortController();load(controller.signal);return()=>controller.abort();},[load]);

 const closeRemove=()=>{if(busy)return;setRemoving(null);setPassword('');setNeedPassword(false);setRemoveError(null);};
 const confirmRemove=async()=>{
  if(!removing)return;setBusy(true);setRemoveError(null);
  try{await removePasskey(removing.id,needPassword?password:undefined);setBusy(false);setRemoving(null);setPassword('');setNeedPassword(false);load();}
  catch(error){
   const code=error instanceof AuthFlowError?error.code:'request_failed';
   if(code==='wrong_password'){if(needPassword)setRemoveError(copy('errorPassword'));setNeedPassword(true);}
   else setRemoveError(copy('errorFailed'));
   setBusy(false);
  }
 };

 return <section aria-labelledby="account-passkeys-heading" className="mb-8">
  <div className="mb-2 flex items-end justify-between gap-4 px-1">
   <div>
    <h4 id="account-passkeys-heading" className="text-xs font-medium text-muted-foreground">{copy('manageTitle')}</h4>
    <p className="mt-1 text-xs text-muted-foreground">{copy('manageDescription')}</p>
   </div>
   <Button type="button" variant="secondary" size="sm" className="shrink-0 gap-1.5 rounded-lg text-xs" onClick={()=>setAdding(true)} disabled={keys!==null&&keys.length>=10}>
    <Plus className="size-3.5" aria-hidden="true"/>{copy('add')}
   </Button>
  </div>
  <div className="divide-y divide-border overflow-hidden rounded-xl border border-border bg-card" data-testid="passkey-list">
   {keys===null&&!loadError&&<div className="flex items-center gap-2 px-4 py-3.5 text-xs text-muted-foreground sm:px-5"><Loader2 className="size-3.5 animate-spin" aria-hidden="true"/>{t('authFlow.working')}</div>}
   {loadError&&<div className="flex items-center justify-between gap-4 px-4 py-3.5 text-xs sm:px-5"><span className="text-destructive">{copy('errorLoad')}</span><Button type="button" variant="secondary" size="sm" className="rounded-lg text-xs" onClick={()=>load()}>{copy('retry')}</Button></div>}
   {keys?.length===0&&<div className="flex items-center gap-3 px-4 py-3.5 sm:px-5">
    <span className="flex size-8 shrink-0 items-center justify-center rounded-lg bg-muted text-muted-foreground"><KeyRound className="size-4"/></span>
    <span className="text-xs text-muted-foreground">{copy('empty')}</span>
   </div>}
   {keys?.map(key=><div key={key.id} className="flex items-center gap-3 px-4 py-3.5 sm:px-5">
    <span className="flex size-8 shrink-0 items-center justify-center rounded-lg bg-muted text-muted-foreground"><KeyRound className="size-4"/></span>
    <span className="min-w-0 flex-1">
     <span className="block truncate text-sm font-medium">{key.label}</span>
     <span className="mt-0.5 block text-xs text-muted-foreground">{copy('created',{date:date(key.created_at)})}{' · '}{key.last_used_at?copy('lastUsed',{date:date(key.last_used_at)}):copy('neverUsed')}</span>
    </span>
    <Button type="button" variant="ghost" size="icon" className="size-8 shrink-0 text-muted-foreground hover:text-destructive" aria-label={copy('remove')} tooltip={copy('remove')} onClick={()=>setRemoving(key)}>
     <Trash2 className="size-4"/>
    </Button>
   </div>)}
  </div>
  <PasskeyAddDialog open={adding} onClose={()=>setAdding(false)} onAdded={()=>load()}/>
  <Dialog open={!!removing} onOpenChange={open=>{if(!open)closeRemove();}}>
   <DialogContent showCloseButton={false}>
    <DialogHeader>
     <DialogTitle>{copy('removeTitle')}</DialogTitle>
     <DialogDescription>{needPassword?copy('removePassword'):copy('removeDescription',{name:removing?.label??''})}</DialogDescription>
    </DialogHeader>
    {needPassword&&<form id="passkey-remove" onSubmit={event=>{event.preventDefault();if(password)void confirmRemove();}}>
     <input type="password" className={INPUT} value={password} onChange={event=>setPassword(event.target.value)} autoComplete="current-password" placeholder={copy('password')} aria-label={copy('password')} autoFocus/>
    </form>}
    {removeError&&<p role="alert" className="text-xs text-destructive">{removeError}</p>}
    <DialogFooter>
     <Button type="button" variant="outline" disabled={busy} onClick={closeRemove}>{t('common.cancel')}</Button>
     <Button type="button" variant="destructive" disabled={busy||(needPassword&&!password)} onClick={()=>void confirmRemove()}>
      {busy&&<Loader2 className="size-4 animate-spin"/>}{copy('remove')}
     </Button>
    </DialogFooter>
   </DialogContent>
  </Dialog>
 </section>;
}
