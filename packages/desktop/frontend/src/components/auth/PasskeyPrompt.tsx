/**
 * Adding a passkey from Desktop.
 *
 * PasskeyAddDialog runs the browser hand-off and is shared by:
 *  - PasskeyPrompt: once after a sign-in or sign-up that did not use a passkey, if the account
 *    has none yet ("Don't ask again" is remembered per account);
 *  - PasskeySection in account settings.
 * A session older than 30 minutes must confirm the account password first.
 */
import {CheckCircle2,ExternalLink,KeyRound,Loader2} from 'lucide-react';
import {useEffect,useRef,useState} from 'react';

import {Button} from '@/components/ui/button';
import {Dialog,DialogContent,DialogDescription,DialogFooter,DialogHeader,DialogTitle} from '@/components/ui/dialog';
import {useTranslation} from '@/i18n/useI18n';
import {AuthFlowError} from '@/lib/authFlow';
import {dismissPasskeySuggestion,listPasskeys,reopenPasskeyPage,runPasskeyFlow,takePasskeySuggestion} from '@/lib/passkeys';

type Step={name:'offer'}|{name:'password'}|{name:'waiting';url:string;native:boolean}|{name:'done'}|{name:'error';code:string};
const INPUT='h-10 w-full rounded-lg border border-input bg-muted px-3 text-sm outline-none placeholder:text-muted-foreground focus:ring-2 focus:ring-ring';

export function PasskeyAddDialog({open,onClose,onAdded,suggestion}:{open:boolean;onClose:()=>void;onAdded?:()=>void;suggestion?:{email:string}}){
 const{t,i18n}=useTranslation();const copy=(key:string)=>t(`authFlow.passkey.${key}`);
 const[step,setStep]=useState<Step>({name:'offer'}),[password,setPassword]=useState('');
 const pending=useRef<AbortController|null>(null),primary=useRef<HTMLButtonElement>(null);
 useEffect(()=>{if(open){setStep({name:'offer'});setPassword('');}},[open]);
 useEffect(()=>()=>pending.current?.abort(),[]);

 const close=()=>{pending.current?.abort();pending.current=null;onClose();};
 const add=async(withPassword?:string)=>{
  pending.current?.abort();const controller=new AbortController();pending.current=controller;
  try{
   await runPasskeyFlow({purpose:'register',password:withPassword,language:i18n.language,signal:controller.signal,
    onStarted:flow=>setStep({name:'waiting',url:flow.url,native:flow.mode==='native'})});
   if(controller.signal.aborted)return;
   setStep({name:'done'});onAdded?.();
  }catch(error){
   if(controller.signal.aborted)return;
   const code=error instanceof AuthFlowError?error.code:'request_failed';
   if(code==='password_required'||code==='wrong_password'){setStep({name:'password'});if(withPassword)setStep({name:'error',code:'wrong_password'});return;}
   setStep({name:'error',code});
  }finally{if(pending.current===controller)pending.current=null;}
 };
 const errorText=(code:string)=>({
  wrong_password:copy('errorPassword'),session_expired:copy('errorSession'),passkey_canceled:copy('errorCanceled'),
  passkey_expired:copy('errorExpired'),passkey_limit:copy('errorLimit'),
 } as Record<string,string>)[code]??copy('errorFailed');
 const title=step.name==='done'?copy('addedTitle'):suggestion?copy('promptTitle'):copy('addTitle');
 const description=step.name==='done'?copy('addedDescription'):step.name==='waiting'?copy(step.native?'nativeWaitingDescription':'waitingDescription'):step.name==='password'?copy('passwordDescription'):step.name==='error'?errorText(step.code):copy('promptDescription');

 return <Dialog open={open} onOpenChange={value=>{if(!value)close();}}>
  <DialogContent showCloseButton={false} data-testid="passkey-dialog" onOpenAutoFocus={event=>{event.preventDefault();primary.current?.focus();}}>
   <DialogHeader>
    <div className="mb-1 flex size-10 items-center justify-center rounded-full bg-muted">
     {step.name==='done'?<CheckCircle2 className="size-5 text-primary" aria-hidden="true"/>:<KeyRound className="size-5" aria-hidden="true"/>}
    </div>
    <DialogTitle>{title}</DialogTitle>
    <DialogDescription role={step.name==='error'?'alert':undefined} className={step.name==='error'?'text-destructive':undefined}>{description}</DialogDescription>
   </DialogHeader>
   {step.name==='waiting'&&<p className="flex items-center gap-2 py-1 text-xs text-muted-foreground" role="status"><Loader2 className="size-3.5 animate-spin" aria-hidden="true"/>{copy(step.native?'nativeWaiting':'waiting')}</p>}
   {(step.name==='password'||(step.name==='error'&&step.code==='wrong_password'))&&<form id="passkey-password" onSubmit={event=>{event.preventDefault();if(password)void add(password);}}>
    <input type="password" className={INPUT} value={password} onChange={event=>setPassword(event.target.value)} autoComplete="current-password"
     placeholder={copy('password')} aria-label={copy('password')} autoFocus/>
   </form>}
   <DialogFooter className="sm:justify-between">
    {step.name==='done'?<Button ref={primary} type="button" className="sm:ms-auto" onClick={close}>{copy('done')}</Button>:<>
     {step.name==='offer'&&suggestion?<Button type="button" variant="ghost" className="text-muted-foreground" onClick={()=>{dismissPasskeySuggestion(suggestion.email);close();}}>{copy('dontAsk')}</Button>:<span/>}
     <div className="flex flex-col-reverse gap-2 sm:flex-row">
      <Button type="button" variant="outline" onClick={close}>{step.name==='offer'&&suggestion?copy('later'):t('common.cancel')}</Button>
      {step.name==='waiting'
       ?step.native?null:<Button ref={primary} type="button" onClick={()=>reopenPasskeyPage(step.url)}><ExternalLink className="size-4" aria-hidden="true"/>{copy('reopen')}</Button>
       :step.name==='password'||(step.name==='error'&&step.code==='wrong_password')
        ?<Button ref={primary} type="submit" form="passkey-password" disabled={!password}>{copy('continue')}</Button>
        :<Button ref={primary} type="button" onClick={()=>void add()}><KeyRound className="size-4" aria-hidden="true"/>{step.name==='error'?copy('retry'):copy('add')}</Button>}
     </div>
    </>}
   </DialogFooter>
  </DialogContent>
 </Dialog>;
}

/** Suggests a passkey once after a sign-in that did not use one. */
export function PasskeyPrompt(){
 const[email,setEmail]=useState<string|null>(null),[open,setOpen]=useState(false);
 useEffect(()=>{
  const account=takePasskeySuggestion();if(!account)return;
  const controller=new AbortController();
  // Give the workspace a moment to settle before asking.
  const timer=window.setTimeout(()=>void listPasskeys(controller.signal).then(keys=>{if(!controller.signal.aborted&&keys.length===0){setEmail(account);setOpen(true);}}).catch(()=>{}),600);
  return()=>{window.clearTimeout(timer);controller.abort();};
 },[]);
 if(!email)return null;
 return <PasskeyAddDialog open={open} onClose={()=>setOpen(false)} suggestion={{email}}/>;
}
