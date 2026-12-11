/**
 * Passkeys: the macOS system sheet inside Covey when available, the system browser otherwise.
 *
 * Signed macOS builds show Apple's passkey sheet over the window (native/passkeys.mm): Covey
 * asks the API for options, the main process runs the ceremony for cogniticteam.com, Covey sends
 * the result to the API and collects the session with the return code the API hands back.
 * If the sheet is unavailable or fails for a reason other than the user canceling, the same flow
 * continues in the browser as below.
 *
 * Browser hand-off:
 *
 * Electron 44 cannot show the synced-passkey sheet for cogniticteam.com from a 127.0.0.1 page, so
 * Desktop starts a flow on the API, opens https://api.cogniticteam.com/auth/passkeys in the
 * default browser (window.open goes to the system browser), and waits.
 *
 * When the browser finishes it opens covey://passkey?flow=…&code=…, which brings Covey back and
 * delivers a one-time return code. A passkey login is released only with that code, so a link
 * forwarded to someone else cannot sign their account in here. If the covey:// link does not
 * open, the user types the code the page shows.
 */
import {AuthFlowError,authRequest,type AuthProfile} from './authFlow';

export type PasskeyPurpose='login'|'register';
type Start={id:string;pollSecret:string;url:string;expiresAt:number};
type Poll={status:'pending'|'awaiting_code'|'consumed'|'failed'|'canceled'}|({status:'complete'}&Partial<AuthProfile>&{registered?:boolean});
type PasskeyLink={flow:string;code:string|null};
type NativeResult={ok:true;response:unknown}|{ok:false;error:{code:string;message?:string;nativeCode?:number}};
type Bridge={platform?:string;onPasskeyReturn?:(cb:(link:PasskeyLink)=>void)=>()=>void;passkeyNative?:{run:(purpose:PasskeyPurpose,options:unknown)=>Promise<NativeResult>}|null};
type Verified={verified:boolean;purpose:PasskeyPurpose;code?:string};
/** `mode` is 'native' while the system sheet is up and 'browser' once the browser page is in use. */
export type PasskeyFlowHandle={url:string;expiresAt:number;mode:'native'|'browser';submitCode:(code:string)=>void};

const bridge=()=>(window as unknown as {toraWindow?:Bridge}).toraWindow;
const PROMPT_KEY='covey-passkey-prompt';
const DISMISS_KEY='covey-passkey-prompt-dismissed';
export const RETURN_CODE=/^[A-HJ-NP-Z2-9]{4}-?[A-HJ-NP-Z2-9]{4}$/;
export const formatReturnCode=(value:string)=>{const raw=value.toUpperCase().replace(/[^A-Z0-9]/g,'').slice(0,8);return raw.length>4?`${raw.slice(0,4)}-${raw.slice(4)}`:raw;};

/** True when this build can show the system passkey sheet itself. */
export const nativePasskeysAvailable=()=>!!bridge()?.passkeyNative;

// The system sheet. Returns the return code (login), true (register) or null to use the browser.
async function nativeCeremony(flowId:string,purpose:PasskeyPurpose,signal:AbortSignal):Promise<string|true|null>{
 const native=bridge()?.passkeyNative;if(!native)return null;
 let challenge:{id:string;options:unknown};
 try{challenge=await authRequest('/auth/passkeys/options',{flow:flowId},{signal});}
 catch(error){if(signal.aborted)throw error;return null;}
 const result=await native.run(purpose,challenge.options);
 if(signal.aborted)throw new DOMException('Canceled','AbortError');
 if(!result.ok){
  if(result.error.code==='canceled')throw new AuthFlowError('passkey_canceled');
  return null;
 }
 const verified=await authRequest<Verified>('/auth/passkeys/verify',{flow:flowId,id:challenge.id,response:result.response},{signal});
 if(!verified.verified)throw new AuthFlowError('passkey_failed');
 return purpose==='login'?(verified.code??null):true;
}

function deviceLabel(){
 const platform=bridge()?.platform;
 return platform==='darwin'?'Covey for Mac':platform==='win32'?'Covey for Windows':'Covey Desktop';
}

/**
 * Starts a flow, opens the browser page and resolves with the completed result.
 * `onAwaitingCode` fires when the browser finished but no return code reached Covey yet;
 * `onCodeRejected` fires when a typed code was wrong (the flow keeps waiting).
 */
export async function runPasskeyFlow({purpose,password,language,signal,onStarted,onAwaitingCode,onCodeRejected}:{
 purpose:PasskeyPurpose;password?:string;language:string;signal:AbortSignal;
 onStarted:(flow:PasskeyFlowHandle)=>void;onAwaitingCode?:()=>void;onCodeRejected?:()=>void;
}):Promise<Poll&{status:'complete'}>{
 const native=nativePasskeysAvailable();
 const flow=await authRequest<Start>('/auth/passkeys/start',{purpose,label:deviceLabel(),language,...(password?{password}:{})},{signal,authenticated:purpose==='register'});
 let code:string|null=null,wake:(()=>void)|null=null,awaiting=false;
 const provide=(value:string)=>{const next=formatReturnCode(value);if(!RETURN_CODE.test(next))return;code=next;wake?.();};
 const unsubscribe=bridge()?.onPasskeyReturn?.(link=>{if(link.flow!==flow.id)return;if(link.code)provide(link.code);else wake?.();});
 const cancel=()=>{void authRequest('/auth/passkeys/cancel',{id:flow.id,pollSecret:flow.pollSecret}).catch(()=>{});};
 signal.addEventListener('abort',cancel,{once:true});

 try{
  let viaNative:string|true|null=null;
  if(native){
   onStarted({url:flow.url,expiresAt:flow.expiresAt,mode:'native',submitCode:provide});
   viaNative=await nativeCeremony(flow.id,purpose,signal);
   if(typeof viaNative==='string')code=viaNative;
  }
  if(viaNative===null){
   onStarted({url:flow.url,expiresAt:flow.expiresAt,mode:'browser',submitCode:provide});
   window.open(flow.url,'_blank','noopener');
  }
  for(let first=true;;first=false){
   if(!first||(!code&&viaNative===null))await new Promise<void>((resolve,reject)=>{
    const timer=window.setTimeout(()=>{wake=null;resolve();},2000);
    wake=()=>{window.clearTimeout(timer);wake=null;resolve();};
    signal.addEventListener('abort',()=>{window.clearTimeout(timer);reject(new DOMException('Canceled','AbortError'));},{once:true});
   });
   if(Date.now()>=flow.expiresAt)throw new AuthFlowError('passkey_expired');
   let result:Poll;
   const sent:string|null=code;
   try{result=await authRequest<Poll>('/auth/passkeys/poll',{id:flow.id,pollSecret:flow.pollSecret,...(sent?{code:sent}:{})},{signal});}
   catch(error){
    if(error instanceof AuthFlowError&&error.code==='network')continue;
    if(error instanceof AuthFlowError&&error.code==='wrong_code'){if(code===sent)code=null;onCodeRejected?.();continue;}
    throw error;
   }
   if(result.status==='complete')return result;
   if(result.status==='awaiting_code'){if(!awaiting){awaiting=true;onAwaitingCode?.();}continue;}
   if(result.status!=='pending')throw new AuthFlowError(result.status==='canceled'?'passkey_canceled':'passkey_failed');
  }
 }catch(error){
  if(!signal.aborted)cancel();
  throw error;
 }finally{
  unsubscribe?.();
  signal.removeEventListener('abort',cancel);
 }
}

/** Opens the browser page again for a flow that is still waiting. */
export const reopenPasskeyPage=(url:string)=>{window.open(url,'_blank','noopener');};

export type PasskeySummary={id:string;label:string;created_at:string;last_used_at:string|null};
export const listPasskeys=(signal?:AbortSignal)=>authRequest<{passkeys:PasskeySummary[]}>('/account/passkeys',undefined,{authenticated:true,signal}).then(result=>result.passkeys);
export const removePasskey=(id:string,password?:string)=>authRequest<{ok:true}>(`/account/passkeys/${encodeURIComponent(id)}`,{...(password?{password}:{})},{authenticated:true,method:'DELETE'});

/** Marks that the app should suggest adding a passkey once it opens. */
export function suggestPasskeyAfterSignIn(email:string){
 try{sessionStorage.setItem(PROMPT_KEY,email.toLowerCase());}catch{/* storage unavailable */}
}
export function takePasskeySuggestion():string|null{
 try{
  const email=sessionStorage.getItem(PROMPT_KEY);sessionStorage.removeItem(PROMPT_KEY);
  if(!email)return null;
  const dismissed=JSON.parse(localStorage.getItem(DISMISS_KEY)||'[]') as unknown;
  return Array.isArray(dismissed)&&dismissed.includes(email)?null:email;
 }catch{return null;}
}
export function dismissPasskeySuggestion(email:string){
 try{
  const dismissed=JSON.parse(localStorage.getItem(DISMISS_KEY)||'[]') as unknown;
  const list=Array.isArray(dismissed)?dismissed.filter((item):item is string=>typeof item==='string'):[];
  if(!list.includes(email))localStorage.setItem(DISMISS_KEY,JSON.stringify([...list,email].slice(-20)));
 }catch{/* storage unavailable */}
}
