export interface ProviderPreset {
  key: string;
  label: string;
  labelKey?: string;
  baseURL: string;
  needKey?: boolean;
  /** 基础地址需用户补全（如含账户 ID 占位符 {account_id}） */
  editableBaseURL?: boolean;
  /** false：服务商不提供 OpenAI 风格的 /models，只能手动填写模型 ID */
  modelList?: boolean;
  keyUrl?: string;
  defaultModel: string;
  protocol: 'openai_chat' | 'openai_responses' | 'anthropic_messages' | 'gemini_generate';
}

export declare const PROVIDER_PRESETS: readonly ProviderPreset[];
