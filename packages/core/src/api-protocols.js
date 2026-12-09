import { PROVIDER_PRESETS } from './provider-presets.js';

export const DEFAULT_PROTOCOL = 'openai_chat';
export const API_PROTOCOLS = [
  { id: 'openai_chat', label: 'OpenAI Chat Completions', defaultBaseURL: 'https://api.openai.com/v1', defaultModel: 'gpt-4o-mini' },
  { id: 'openai_responses', label: 'OpenAI Responses', defaultBaseURL: 'https://api.openai.com/v1', defaultModel: 'gpt-4o-mini' },
  { id: 'anthropic_messages', label: 'Anthropic Messages', defaultBaseURL: 'https://api.anthropic.com/v1', defaultModel: 'claude-sonnet-4-5' },
  { id: 'gemini_generate', label: 'Gemini GenerateContent', defaultBaseURL: 'https://generativelanguage.googleapis.com/v1beta', defaultModel: 'gemini-2.5-flash' }
];

export function normalizeProtocol(value) {
  return API_PROTOCOLS.some((protocol) => protocol.id === value) ? value : DEFAULT_PROTOCOL;
}

export function protocolDefinition(id) {
  return API_PROTOCOLS.find((protocol) => protocol.id === normalizeProtocol(id));
}

export function protocolsForProvider(key) {
  if (key === 'custom') return API_PROTOCOLS;
  if (key === 'openai') return API_PROTOCOLS.filter((protocol) => ['openai_chat', 'openai_responses'].includes(protocol.id));
  const provider = PROVIDER_PRESETS.find((preset) => preset.key === key);
  return API_PROTOCOLS.filter((protocol) => protocol.id === (provider?.protocol || DEFAULT_PROTOCOL));
}
