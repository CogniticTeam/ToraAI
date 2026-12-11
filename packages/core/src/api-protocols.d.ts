export type ApiProtocol = 'openai_chat' | 'openai_responses' | 'anthropic_messages' | 'gemini_generate';
export interface ApiProtocolDefinition {
  id: ApiProtocol;
  label: string;
  defaultBaseURL: string;
  defaultModel: string;
}
export declare const DEFAULT_PROTOCOL: 'openai_chat';
export declare const API_PROTOCOLS: readonly ApiProtocolDefinition[];
export declare function normalizeProtocol(value: unknown): ApiProtocol;
export declare function protocolDefinition(id: unknown): ApiProtocolDefinition;
export declare function protocolsForProvider(key: string): readonly ApiProtocolDefinition[];
