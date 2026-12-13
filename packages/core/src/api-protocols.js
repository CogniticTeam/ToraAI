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

/** The provider's own protocol (Anthropic, Gemini…), or the default for OpenAI-compatible providers. */
export function providerProtocol(key) {
  return normalizeProtocol(PROVIDER_PRESETS.find((preset) => preset.key === key)?.protocol);
}

/**
 * The protocol a saved model should use. The account's cloud model list does not store a
 * protocol, so a model without one keeps the protocol chosen earlier on this device, and
 * otherwise uses its provider's protocol instead of falling back to OpenAI Chat.
 */
export function resolveModelProtocol(model, previous) {
  // Only a protocol the provider supports counts, so a model saved before this fix with the
  // OpenAI Chat fallback (e.g. an Anthropic model) is corrected instead of kept.
  const allowed = protocolsForProvider(model?.provider ?? 'custom').map((protocol) => protocol.id);
  if (allowed.includes(model?.protocol)) return model.protocol;
  if (allowed.includes(previous?.protocol)) return previous.protocol;
  return providerProtocol(model?.provider);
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
