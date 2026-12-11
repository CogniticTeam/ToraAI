import {motion} from 'framer-motion';
import {ArrowLeft,Camera,Eye,EyeOff,KeyRound,Languages,LoaderCircle,QrCode} from 'lucide-react';
import {lazy,Suspense,useEffect,useRef,useState} from 'react';

import {DesktopProviderButtons,DesktopQRLogin,type QRProvider} from './DesktopQRLogin';
import {Turnstile,type TurnstileHandle} from './Turnstile';
import {useMotionSettings} from '@/hooks/useMotionSettings';
import {useTranslation} from '@/i18n/useI18n';
import {AuthFlowError,authRequest,type AuthProfile} from '@/lib/authFlow';
import {fileToAvatar} from '@/lib/avatarImage';
import {formatReturnCode,nativePasskeysAvailable,RETURN_CODE,reopenPasskeyPage,runPasskeyFlow,suggestPasskeyAfterSignIn,type PasskeyFlowHandle} from '@/lib/passkeys';
import {getToken,type AuthCommitOperation} from '@/utils/authStore';
import './login-surface.css';

const LanguageDialog=lazy(async()=>({default:(await import('@/components/dialog/LanguageDialog')).LanguageDialog}));
type Stage='entry'|'methods'|'qr'|'passkey'|'email'|'password'|'signupPassword'|'challenge'|'code'|'resetPassword';
type Intent='login'|'signup'|'reset';
const validEmail=(value:string)=>/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(value);

function AuthField({label,value,onChange,password=false,...props}:{label:string;value:string;onChange:(value:string)=>void;password?:boolean}&Omit<React.InputHTMLAttributes<HTMLInputElement>,'onChange'|'value'>){
 const [show,setShow]=useState(false);const{t}=useTranslation();
 return <label className="tora-auth-field"><span>{label}</span><input {...props} aria-label={label} placeholder={label} value={value} onChange={event=>onChange(event.target.value)} type={password&&!show?'password':props.type??'text'} spellCheck={false}/>{password&&<button type="button" className="tora-auth-eye" aria-label={t(show?'settings.account.hidePassword':'settings.account.showPassword')} onClick={()=>setShow(value=>!value)}>{show?<EyeOff/>:<Eye/>}</button>}</label>;
}

function AuthAction({label,onClick,disabled,secondary=false,icon,loading=false}:{label:string;onClick:()=>void;disabled:boolean;secondary?:boolean;icon?:React.ReactNode;loading?:boolean}) {
 return <button type="button" className={secondary?'tora-auth-secondary':'tora-auth-primary'} disabled={disabled} aria-busy={loading || undefined} onClick={onClick}>{loading?<LoaderCircle className="tora-auth-submit-spinner" aria-hidden="true"/>:icon}<span>{label}</span></button>;
}

const TERMS_ACCEPTANCE_KEY='tora:first-use-consent:v1';
function recordTermsAcceptance(){
 try{localStorage.setItem(TERMS_ACCEPTANCE_KEY,JSON.stringify({terms:true,privacy:true,crossBorder:true,acceptedAt:new Date().toISOString(),via:'sign-in'}));}catch{/* Storage can be unavailable; signing in still counts. */}
}

export function AuthFlow({onAuthenticated}:{onAuthenticated:(profile:AuthProfile,operation:AuthCommitOperation)=>Promise<void>|void}){
 const motionSettings=useMotionSettings();
 const{t,i18n}=useTranslation();const copy=(key:string,values?:Record<string,unknown>)=>t(`authFlow.${key}`,values);
 const[stage,setStage]=useState<Stage>('entry'),[intent,setIntent]=useState<Intent>('login');
 const[qrProvider,setQRProvider]=useState<QRProvider>();
 const[loginMethod,setLoginMethod]=useState<'password'|'code'>('password');
 const[account,setAccount]=useState(''),[password,setPassword]=useState(''),[code,setCode]=useState(''),[resetToken,setResetToken]=useState('');
 const[username,setUsername]=useState(''),[avatar,setAvatar]=useState('');
 const avatarInput=useRef<HTMLInputElement>(null);
 const[busy,setBusy]=useState(false),[error,setError]=useState<string|null>(null),[notice,setNotice]=useState<string|null>(null),[languageOpen,setLanguageOpen]=useState(false);
 const[proof,setProof]=useState(''),[cooldown,setCooldown]=useState(0);
 const[passkeyFlow,setPasskeyFlow]=useState<PasskeyFlowHandle|null>(null);
 const[passkeyAwaiting,setPasskeyAwaiting]=useState(false),[returnCode,setReturnCode]=useState(''),[codeRejected,setCodeRejected]=useState(false);
 const cleanUsername=username.trim();
 const usernameValid=/^[\p{L}\p{N}_-]{2,32}$/u.test(cleanUsername);
 const canVerifyCode=code.length===6&&(intent!=='signup'||(usernameValid&&!!avatar));
 const pickAvatar=async(file:File|undefined)=>{
  if(!file)return;
  try{setAvatar(await fileToAvatar(file));setError(null);}catch{setError(copy('errors.invalid_avatar'));}
 };
 const turnstile=useRef<TurnstileHandle>(null),pending=useRef<AbortController|null>(null);
 useEffect(()=>()=>{pending.current?.abort();pending.current=null;},[]);
 useEffect(()=>{if(cooldown<=0)return;const timer=window.setInterval(()=>setCooldown(value=>Math.max(0,value-1)),1000);return()=>window.clearInterval(timer);},[cooldown]);
 const move=(next:Stage)=>{setStage(next);setError(null);setProof('');};
 const fail=(cause:unknown)=>{const key=cause instanceof AuthFlowError?cause.code:'network';setError(copy(`errors.${key}`,{defaultValue:copy('errors.request_failed')}));};
 const action=async(run:(signal:AbortSignal)=>Promise<void>)=>{
  if(pending.current)return;const controller=new AbortController();pending.current=controller;setBusy(true);setError(null);
  try{await run(controller.signal);}catch(cause){if(!controller.signal.aborted)fail(cause);}finally{if(pending.current===controller){pending.current=null;setBusy(false);}}
 };
 const cancel=()=>{pending.current?.abort();pending.current=null;setBusy(false);setPassword('');setUsername('');setAvatar('');setCode('');setResetToken('');move('entry');};
 const finish=async(profile:AuthProfile,signal:AbortSignal,initialToken:string|null,viaPasskey=false)=>{
  if(signal.aborted||getToken()!==initialToken)throw new DOMException('Canceled','AbortError');
  if(typeof profile.token!=='string'||!profile.token||typeof profile.email!=='string')throw new AuthFlowError('request_failed');
  // Anyone who just signed in another way is offered a passkey once the app opens.
  if(!viaPasskey)suggestPasskeyAfterSignIn(profile.email);
  // Signing in is the agreement shown in the footer; keep a local record of when it happened.
  recordTermsAcceptance();
  try{
   await onAuthenticated(profile,{id:crypto.randomUUID(),signal,initialToken});
  }catch(cause){
   if(signal.aborted)throw cause;
   throw new AuthFlowError('request_failed');
  }
 };
 const lookup=()=>action(async signal=>{
  const value=account.trim();if(!value)throw new AuthFlowError('invalid_email');
  const result=await authRequest<{registered:boolean}>('/auth/check',{account:value},{signal});
  if(!result.registered&&!validEmail(value))throw new AuthFlowError('invalid_email');
  setIntent(result.registered?'login':'signup');setPassword('');setUsername('');if(result.registered&&loginMethod==='code'){await sendCode('login',signal);}else move(result.registered?'password':'signupPassword');
 });
 const sendCode=async(purpose:Intent,signal:AbortSignal)=>{
  if(!validEmail(account.trim()))throw new AuthFlowError('invalid_email');
  await authRequest('/auth/email-code',{email:account.trim(),purpose,...(purpose==='reset'?{'cf-turnstile-response':proof}:{})},{signal});setCooldown(60);setCode('');move('code');
 };
 const requestCode=(purpose:Intent)=>{
  if(!validEmail(account.trim())){setError(copy('errors.invalid_email'));return;}
  setIntent(purpose);if(purpose==='reset'){move('challenge');return;}
  return action(signal=>sendCode(purpose,signal));
 };
 const signInPassword=()=>action(async signal=>{
  const initialToken=getToken();const result=await authRequest<AuthProfile>('/auth/login',{account:account.trim(),password},{signal});await finish(result,signal,initialToken);
 });
 const challenge=()=>action(signal=>sendCode('reset',signal)).finally(()=>turnstile.current?.reset());
 const verifyCode=()=>action(async signal=>{
  const initialToken=getToken();
  if(intent==='reset'){const result=await authRequest<{resetToken:string}>('/auth/reset-verify',{email:account.trim(),code},{signal});setResetToken(result.resetToken);setPassword('');move('resetPassword');return;}
  if(intent==='signup'&&!usernameValid)throw new AuthFlowError('invalid_username');
  if(intent==='signup'&&!avatar)throw new AuthFlowError('avatar_required');
  const result=await authRequest<AuthProfile>(
   intent==='signup'?'/auth/signup':'/auth/email-login',
   {email:account.trim(),code,...(intent==='signup'?{password,username:cleanUsername,avatar}:{})},
   {signal},
  );
  await finish(result,signal,initialToken);
 });
 const signInPasskey=()=>{setPasskeyFlow(null);setPasskeyAwaiting(false);setReturnCode('');setCodeRejected(false);move('passkey');return action(async signal=>{
  const initialToken=getToken();
  const result=await runPasskeyFlow({purpose:'login',language:i18n.language,signal,onStarted:flow=>setPasskeyFlow(flow),
   onAwaitingCode:()=>setPasskeyAwaiting(true),onCodeRejected:()=>{setCodeRejected(true);setReturnCode('');}});
  if(typeof result.token!=='string')throw new AuthFlowError('passkey_failed');
  const profile=await authRequest<Omit<AuthProfile,'token'>&{banned?:boolean}>('/auth/me',undefined,{signal,token:result.token});
  await finish({...profile,token:result.token},signal,initialToken,true);
 });};
 const resetPassword=()=>action(async signal=>{await authRequest('/auth/reset-password',{email:account.trim(),password,resetToken},{signal});setPassword('');setCode('');setResetToken('');setNotice(copy('passwordReset'));move('entry');});
 const identity=<div className="tora-auth-identity"><span className="tora-auth-identity-label">{copy('email')}</span><span dir="auto">{account}</span><button type="button" disabled={busy} onClick={()=>move('email')}>{copy('edit')}</button></div>;
 const footer=<p className="tora-auth-legal">{copy('legal')} <a href="https://cogniticteam.com/terms/" target="_blank" rel="noopener noreferrer">{copy('terms')}</a>{copy('listSeparator')}<a href="https://cogniticteam.com/privacy/" target="_blank" rel="noopener noreferrer">{copy('privacy')}</a> {copy('and')} <a href="https://cogniticteam.com/#cross-border" target="_blank" rel="noopener noreferrer">{copy('crossBorder')}</a></p>;
 return <main className="app-drag tora-auth-flow" data-entry={stage==='entry'} data-motion={motionSettings.effective} data-page-motion={motionSettings.pageEnabled} data-click-motion={motionSettings.clickEnabled} dir={i18n.language==='ar'?'rtl':undefined}>
  <button type="button" className="app-no-drag tora-auth-language" aria-label={t('settings.general.language.title')} onClick={()=>setLanguageOpen(true)}><Languages/><span>{t('settings.general.language.title')}</span></button>
  {stage!=='entry'&&<button type="button" className="app-no-drag tora-auth-back" aria-label={copy('back')} disabled={busy} onClick={()=>move(stage==='email'||stage==='methods'||stage==='qr'||stage==='passkey'?'entry':stage==='password'||stage==='signupPassword'?'email':stage==='challenge'?'password':stage==='resetPassword'?'code':'email')}><ArrowLeft/></button>}
  <motion.section className="app-no-drag tora-auth-form" initial={false} layout={motionSettings.effective!=='off'&&motionSettings.pageEnabled?'position':false} layoutDependency={stage} transition={{layout:{duration:motionSettings.effective==='fast'?.24:.38,ease:[.22,1,.36,1]}}}><fieldset key={stage} data-auth-step={stage} disabled={busy&&stage!=='passkey'} className="m-0 min-w-0 border-0 p-0">
   {stage==='entry'?<><img className="tora-auth-mark" src="/icon.png" alt="Covey" width={44} height={44}/><h1>{copy('loginTitle')}</h1><AuthAction loading={busy} label={busy?copy('working'):copy('continueLogin')} onClick={()=>{setIntent('login');setLoginMethod('password');move('email');}} disabled={busy}/><div className="tora-auth-or">{copy('or')}</div><AuthAction secondary icon={<QrCode aria-hidden="true"/>} label={copy('qrLogin')} onClick={()=>{setQRProvider(undefined);move('qr');}} disabled={busy}/><AuthAction secondary icon={<KeyRound aria-hidden="true"/>} label={copy('passkey.login')} onClick={()=>void signInPasskey()} disabled={busy}/><AuthAction secondary label={copy('otherMethods')} onClick={()=>move('methods')} disabled={busy}/><p className="tora-auth-switch tora-auth-entry-register">{copy('newAccount')} <button type="button" className="tora-auth-link" onClick={()=>{setIntent('signup');move('email');}}>{copy('signUp')}</button></p>{notice&&<p role="status" className="tora-auth-notice">{notice}</p>}{footer}</>
   :stage==='qr'?<DesktopQRLogin finish={finish} provider={qrProvider}/>
   :stage==='passkey'?<><h1>{copy('passkey.loginTitle')}</h1>
    <p className="tora-auth-description">{copy(passkeyAwaiting?'passkey.codeDescription':(passkeyFlow?passkeyFlow.mode==='native':nativePasskeysAvailable())?'passkey.nativeDescription':'passkey.loginDescription')}</p>
    {busy&&passkeyAwaiting&&passkeyFlow&&<form className="tora-auth-passkey-code" onSubmit={event=>{event.preventDefault();if(RETURN_CODE.test(returnCode)){setCodeRejected(false);passkeyFlow.submitCode(returnCode);}}}>
     <AuthField label={copy('passkey.code')} value={returnCode} onChange={value=>{setCodeRejected(false);setReturnCode(formatReturnCode(value));}} autoComplete="one-time-code" autoCapitalize="characters" maxLength={9} autoFocus dir="ltr"/>
     {codeRejected&&<p className="tora-auth-error" role="alert">{copy('passkey.codeWrong')}</p>}
     <AuthAction label={copy('continue')} onClick={()=>{if(RETURN_CODE.test(returnCode)){setCodeRejected(false);passkeyFlow.submitCode(returnCode);}}} disabled={!RETURN_CODE.test(returnCode)}/>
    </form>}
    {busy&&!passkeyAwaiting&&<p className="tora-auth-description tora-auth-waiting" role="status"><LoaderCircle className="tora-auth-submit-spinner" aria-hidden="true"/>{copy(passkeyFlow?.mode==='browser'||!nativePasskeysAvailable()?'passkey.waiting':'passkey.nativeWaiting')}</p>}
    {busy?passkeyFlow?.mode==='native'?null:<AuthAction secondary label={copy('passkey.reopen')} onClick={()=>{if(passkeyFlow)reopenPasskeyPage(passkeyFlow.url);}} disabled={!passkeyFlow}/>:<AuthAction label={copy('passkey.retry')} icon={<KeyRound aria-hidden="true"/>} onClick={()=>void signInPasskey()} disabled={busy}/>}{footer}</>
   :stage==='methods'?<><h1>{copy('loginTitle')}</h1><DesktopProviderButtons onChoose={provider=>{setQRProvider(provider);move('qr');}}/><AuthAction secondary label={copy('codeLogin')} onClick={()=>{setIntent('login');setLoginMethod('code');move('email');}} disabled={busy}/>{footer}</>
   :stage==='email'?<><h1>{copy(intent==='signup'?'signupTitle':'emailTitle')}</h1><p className="tora-auth-description">{copy('emailDescription')}</p><AuthField label={copy('email')} value={account} onChange={setAccount} autoComplete="username" autoCapitalize="off" autoCorrect="off" onKeyDown={event=>{if(event.key==='Enter'&&!event.nativeEvent.isComposing)void lookup();}}/><AuthAction loading={busy} label={busy?copy('working'):copy('continue')} onClick={()=>void lookup()} disabled={busy||(!account.trim())}/><p className="tora-auth-switch">{copy(intent==='signup'?'haveAccount':'newAccount')} <button type="button" className="tora-auth-link" onClick={()=>setIntent(intent==='signup'?'login':'signup')}>{copy(intent==='signup'?'logIn':'signUp')}</button></p>{footer}</>
   :stage==='password'||stage==='signupPassword'||stage==='resetPassword'?<><h1>{copy(stage==='password'?'passwordTitle':stage==='resetPassword'?'resetTitle':'createPasswordTitle')}</h1>{stage!=='password'&&<p className="tora-auth-description">{copy('passwordDescription')}</p>}{identity}<AuthField label={copy('password')} value={password} onChange={setPassword} password autoComplete={stage==='password'?'current-password':'new-password'} maxLength={128}/>{stage==='password'?<button type="button" className="tora-auth-link tora-auth-forgot" onClick={()=>void requestCode('reset')}>{copy('forgotPassword')}</button>:<div className="tora-auth-password-rule" data-valid={password.length>=8}>{copy('minimumPassword',{count:8})}</div>}<AuthAction loading={busy} label={busy?copy('working'):copy('continue')} onClick={()=>stage==='resetPassword'?void resetPassword():stage==='signupPassword'?void requestCode('signup'):void signInPassword()} disabled={busy||(stage==='password'?!password:password.length<8)}/>{stage==='password'&&<><div className="tora-auth-or">{copy('or')}</div><AuthAction secondary label={copy('codeLogin')} onClick={()=>void requestCode('login')} disabled={busy}/></>}{footer}</>
   :stage==='challenge'?<><h1>{copy('verifyIdentity')}</h1><p className="tora-auth-description">{copy('verifyDescription')}</p><Turnstile ref={turnstile} action="login" onToken={setProof}/><AuthAction loading={busy} label={busy?copy('working'):copy('continue')} onClick={()=>void challenge()} disabled={busy||(!proof)}/>{footer}</>
   :stage==='code'?<>
    <h1>{copy('codeTitle')}</h1>
    <p className="tora-auth-description">{copy('codeDescription',{email:account})}</p>
    <AuthField label={copy('code')} value={code} onChange={value=>setCode(value.replace(/\D/g,'').slice(0,6))}
     inputMode="numeric" autoComplete="one-time-code" maxLength={6}
     onKeyDown={event=>{if(event.key==='Enter'&&canVerifyCode&&!event.nativeEvent.isComposing)void verifyCode();}}/>
    {intent==='signup'&&<>
     <div className="tora-auth-avatar">
      <button type="button" className="tora-auth-avatar-pick" data-testid="signup-avatar" aria-label={copy(avatar?'avatarChange':'avatarChoose')} onClick={()=>avatarInput.current?.click()}>
       {avatar?<img src={avatar} alt="" width={56} height={56}/>:<Camera aria-hidden="true"/>}
      </button>
      <div className="tora-auth-avatar-text">
       <span>{copy('avatar')}</span>
       <button type="button" className="tora-auth-link" onClick={()=>avatarInput.current?.click()}>{copy(avatar?'avatarChange':'avatarChoose')}</button>
      </div>
      <input ref={avatarInput} type="file" accept="image/png,image/jpeg,image/webp" hidden
       onChange={event=>{const file=event.currentTarget.files?.[0];event.currentTarget.value='';void pickAvatar(file);}}/>
     </div>
     {!avatar&&<p className="tora-auth-password-rule">{copy('avatarRequired')}</p>}
     <AuthField label={copy('username')} value={username} onChange={setUsername} autoComplete="username"
      autoCapitalize="off" autoCorrect="off" aria-describedby="registration-username-rule"
      onKeyDown={event=>{if(event.key==='Enter'&&canVerifyCode&&!event.nativeEvent.isComposing)void verifyCode();}}/>
     <p id="registration-username-rule" className="tora-auth-password-rule">{copy('errors.invalid_username')}</p>
    </>}
    <AuthAction loading={busy} label={busy?copy('working'):copy('continue')} onClick={()=>void verifyCode()} disabled={busy||!canVerifyCode}/>
    <button type="button" className="tora-auth-link tora-auth-resend" disabled={busy||cooldown>0} onClick={()=>void requestCode(intent)}>{cooldown>0?copy('resendIn',{seconds:cooldown}):copy('resend')}</button>
    {footer}
   </>:null}
   {error&&<p className="tora-auth-error" role="alert">{error}</p>}
  </fieldset>{busy&&<button type="button" className="tora-auth-link" onClick={cancel}>{copy('cancel')}</button>}</motion.section>
  {languageOpen&&<Suspense fallback={null}><LanguageDialog onClose={()=>setLanguageOpen(false)}/></Suspense>}
 </main>;
}
