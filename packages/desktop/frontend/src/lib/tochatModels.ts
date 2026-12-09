import {isRetiredDoubao} from '../../../../core/src/retired-doubao.js';
/** Public model metadata only; credentials and upstream routing live in the Worker. */
export const TOCHAT_MODELS = [
	{ id: 'deepseek-flash', name: 'DeepSeek Flash', efforts: ['low', 'high', 'max'] as const },
] as const;
export type ToChatModelId = string;
export const modelAllowedInMode = (id: string, mode: string, models?: ToChatModelAvailability[]) =>
 id === 'deepseek-flash' && (!models || models.some(model => model.id === id && !isRetiredDoubao(model.provider) && (model.modes?.includes(mode) ?? true)));
export const BUILTIN_CREDENTIAL_ID = 'tora-official';
export const isBuiltinCredential = (id?: string) => id === BUILTIN_CREDENTIAL_ID || id === 'tora-tochat-official';
export type AgentQuota = { remainingPercent: number; canUseAgent: boolean; chatUnlimited?: boolean; subscription: { planId: string; name: string; expiresAt: string } | null; windows: { key: 'fiveHour' | 'week' | 'month'; remainingPercent: number; resetAt: string | null }[] };
export type ModelTrial = {model:string;total:number;used:number;remaining:number};
export type BuiltinQuota = AgentQuota & { catalogRevision?: number; enabled: boolean; models?: ToChatModelAvailability[]; trial?: ModelTrial; humanVerification?: {required:boolean;verified:boolean;expiresAt:string|null} };
export const newerBuiltinQuota=(previous:BuiltinQuota|null,next:BuiltinQuota):BuiltinQuota=>previous?.catalogRevision!==undefined&&next.catalogRevision!==undefined&&next.catalogRevision<previous.catalogRevision?previous:next;
export type ToChatModelAvailability = { id: string; enabled: boolean; allowed?: boolean; workAllowed?: boolean; minimumWorkPlan?: string; minimumPlan?: string | null; name?: string; provider?: string; context?: number; maxOutput?: number; efforts?: readonly string[]; input_modalities?: string[]; modes?: string[]; rates?: Record<string,number> };
export function officialModels(models?: ToChatModelAvailability[]) {
 return models ? models.filter(model=>model.id==='deepseek-flash'&&!isRetiredDoubao(model.id,model.name,model.provider)).map(model=>({...toChatModel(model.id),...model,name:model.name||toChatModel(model.id).name,efforts:model.efforts||toChatModel(model.id).efforts})).filter(model=>model.enabled) : TOCHAT_MODELS;
}
export function toChatModel(id?: string, models?: ToChatModelAvailability[]) {
 const fallback=TOCHAT_MODELS.find(model=>model.id===id);
 const model=models?.find(model=>model.id===id);
 return {id:id||'deepseek-flash',name:model?.name||fallback?.name||id||'DeepSeek Flash',efforts:model?.efforts||fallback?.efforts||['low','medium','high'],context:model?.context,provider:model?.provider};
}
export const modelAvailable = (id: string, models?: ToChatModelAvailability[], mode = 'chat') => id==='deepseek-flash' && (models ? models.some(model => model.id === id && model.enabled && model.allowed !== false && modelAllowedInMode(id,mode,models) && (mode === 'chat' || model.workAllowed !== false)) : id === 'deepseek-flash');
export type ToChatEffort = 'low' | 'medium' | 'high' | 'xhigh' | 'max';
export const toChatEffort = (id: string, effort: string, models?: ToChatModelAvailability[]): ToChatEffort => {
 const levels: readonly string[] = toChatModel(id,models).efforts;
 return (levels.includes(effort) ? effort : levels.includes('high')?'high':levels[0]) as ToChatEffort;
};

export const canUseWorkModel = (id: string, quota?: BuiltinQuota | null, mode='work') => !!quota && modelAvailable(id,quota.models,mode) &&
 quota.canUseAgent;
export function modelRequirementLabel(id: string, models: ToChatModelAvailability[] | undefined, t: (key:string,params?:Record<string,unknown>)=>string, mode = 'tocode'){
 const info=models?.find(model=>model.id===id);
 const minimum=mode!=='chat'&&info?.workAllowed===false?info.minimumWorkPlan:info?.allowed===false?info.minimumPlan:null;
 if(!minimum)return '';
 const plan=({plus:'Chat+',pro:'Pro',max5:'Max'} as Record<string,string>)[minimum]||minimum;
 return t('llm-select.requiresPlan',{plan});
}

export const humanVerificationNeeded=(model:string,quota?:BuiltinQuota|null)=>!quota?.subscription&&model==='deepseek-flash'&&(quota?.trial?.remaining||0)>0&&!!quota?.humanVerification?.required&&!quota.humanVerification.verified;
