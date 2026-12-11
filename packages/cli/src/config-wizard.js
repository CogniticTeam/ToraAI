// covey config：交互式模型接入向导 + 连通性测试
import readline from 'node:readline';
import { stdin, stdout } from 'node:process';
import { CONFIG_PATH, loadConfig, saveConfig } from '../../core/src/config.js';
import { discoverLocalModels } from '../../core/src/discover.js';
import { createClient, chatCompletion } from '../../core/src/model.js';
import { PROVIDER_PRESETS } from '../../core/src/provider-presets.js';
import { normalizeProtocol, protocolsForProvider } from '../../core/src/api-protocols.js';
import { C } from './render.js';

export const CONFIG_PROVIDERS = [
  ...PROVIDER_PRESETS.map((provider) => ({ ...provider, id: provider.key, model: provider.defaultModel })),
  { id: 'local-discovery', label: '自动发现本地模型', detail: '扫描 LM Studio / vLLM / llama.cpp 等' }
];

function line(output, text = '') {
  output.write(`${text}\n`);
}

// 可编辑地址的预设（如 Cloudflare 的 {account_id}）：占位符位置匹配任意一段路径。
function presetMatchesURL(provider, baseURL) {
  const url = String(baseURL || '');
  if (!provider.editableBaseURL) return provider.baseURL === url;
  const pattern = String(provider.baseURL).split(/\{[^}]*\}/).map((part) => part.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')).join('[^/{}]+');
  return new RegExp(`^${pattern}/?$`, 'i').test(url);
}

function isLocalURL(baseURL) {
  return /^https?:\/\/(?:localhost|127\.0\.0\.1)(?::|\/|$)/i.test(String(baseURL || ''));
}

function question(rl, prompt) {
  return new Promise((resolve) => rl.question(prompt, resolve));
}

async function ask(rl, prompt, fallback = '') {
  const suffix = fallback ? ` (${fallback})` : '';
  const answer = (await question(rl, `${prompt}${suffix}: `)).trim();
  return answer || fallback;
}

async function askSecret(rl, output, prompt, preserve) {
  output.write(`${prompt}${preserve ? '（直接回车保留原值）' : ''}: `);
  const original = rl._writeToOutput;
  if (typeof original === 'function') {
    rl._writeToOutput = (text) => {
      if (/[\r\n]/.test(text)) original.call(rl, text);
      else original.call(rl, '*');
    };
  }
  try {
    return (await question(rl, '')).trim();
  } finally {
    rl._writeToOutput = original;
  }
}

async function confirm(rl, prompt, fallback) {
  const answer = (await question(rl, `${prompt} [${fallback ? 'Y/n' : 'y/N'}] `)).trim().toLowerCase();
  if (!answer) return fallback;
  return ['y', 'yes', '是'].includes(answer);
}

async function choose(rl, output, title, items, defaultIndex = 0) {
  line(output, `\n${C.bold}${title}${C.reset}`);
  items.forEach((item, index) => {
    line(output, `  ${index + 1}) ${item.label}${item.detail ? `  ${C.dim}${item.detail}${C.reset}` : ''}`);
  });
  while (true) {
    const answer = (await question(rl, `请选择 [${defaultIndex + 1}]（0 取消）: `)).trim();
    if (answer === '0') return null;
    const index = answer ? Number(answer) - 1 : defaultIndex;
    if (Number.isInteger(index) && index >= 0 && index < items.length) return items[index];
    line(output, C.yellow + `请输入 0–${items.length} 之间的序号。` + C.reset);
  }
}

async function testConnection(candidate) {
  const client = createClient({ ...candidate, thinking: false });
  const started = Date.now();
  const { message } = await chatCompletion(client, {
    messages: [{ role: 'user', content: '请只回复：pong' }],
    signal: AbortSignal.timeout(20_000)
  });
  const content = typeof message.content === 'string' ? message.content.slice(0, 30) : '连接成功';
  return { elapsed: Date.now() - started, content };
}

function saveCandidate(candidate) {
  return saveConfig({
    baseURL: candidate.baseURL,
    apiKey: candidate.apiKey,
    model: candidate.model,
    provider: null,
    protocol: normalizeProtocol(candidate.protocol)
  });
}

export async function runConfigWizard({ input = stdin, output = stdout, discover = discoverLocalModels } = {}) {
  const cfg = loadConfig();
  const rl = readline.createInterface({ input, output });
  line(output, C.bold + '\nCovey 模型快速配置' + C.reset + C.dim + '  选择服务商后按提示操作，测试通过才保存。' + C.reset);
  try {
    while (true) {
      const matched = CONFIG_PROVIDERS.findIndex((provider) => presetMatchesURL(provider, cfg.baseURL));
      const fallbackKey = isLocalURL(cfg.baseURL) ? 'ollama' : 'custom';
      const defaultIndex = matched >= 0 ? matched : CONFIG_PROVIDERS.findIndex((provider) => provider.id === fallbackKey);
      const provider = await choose(rl, output, '选择模型来源', CONFIG_PROVIDERS, defaultIndex);
      if (!provider) {
        line(output, C.dim + '已取消，未修改配置。' + C.reset);
        return null;
      }

      let candidate;
      if (provider.id === 'local-discovery') {
        line(output, C.dim + '\n正在扫描本机模型服务…' + C.reset);
        const found = await discover({ timeout: 700 });
        const localModels = found.flatMap((service) => service.models.map((model) => ({
          label: `${service.label} · ${model}`,
          detail: service.baseURL,
          baseURL: service.baseURL,
          model
        })));
        if (localModels.length) {
          const selected = await choose(rl, output, `发现 ${localModels.length} 个本地模型`, localModels);
          if (!selected) continue;
          candidate = { baseURL: selected.baseURL, model: selected.model, apiKey: '', protocol: 'openai_chat' };
        } else {
          line(output, C.yellow + '未发现运行中的本地服务。可以先启动 Ollama / LM Studio，或手动填写接口。' + C.reset);
          const baseURL = await ask(rl, '本地接口地址', 'http://127.0.0.1:11434/v1');
          const model = await ask(rl, '模型名', isLocalURL(cfg.baseURL) ? cfg.model : '');
          if (!model) continue;
          candidate = { baseURL, model, apiKey: '', protocol: 'openai_chat' };
        }
      } else {
        const custom = provider.id === 'custom';
        const supportedProtocols = protocolsForProvider(provider.id);
        const protocol = supportedProtocols.length === 1 ? supportedProtocols[0]
          : await choose(rl, output, '选择 API 协议', supportedProtocols,
            Math.max(0, supportedProtocols.findIndex((item) => item.id === normalizeProtocol(cfg.protocol))));
        if (!protocol) continue;
        const sameProtocol = normalizeProtocol(cfg.protocol) === protocol.id;
        const fallbackBaseURL = custom && !sameProtocol ? protocol.defaultBaseURL : cfg.baseURL;
        const baseURL = custom ? await ask(rl, '接口地址 baseURL', fallbackBaseURL)
          : provider.editableBaseURL ? await ask(rl, '接口地址 baseURL（替换 {…} 占位符）', presetMatchesURL(provider, cfg.baseURL) ? cfg.baseURL : provider.baseURL)
          : provider.baseURL;
        if (!/^https?:\/\//i.test(baseURL)) {
          line(output, C.yellow + '接口地址需要以 http:// 或 https:// 开头。' + C.reset);
          continue;
        }
        if (/\{[^}]*\}/.test(baseURL)) {
          line(output, C.yellow + '接口地址里还有未替换的占位符（如 {account_id}）。' + C.reset);
          continue;
        }
        const sameAccount = baseURL === cfg.baseURL;
        const defaultModel = custom
          ? sameProtocol && sameAccount ? cfg.model : protocol.defaultModel
          : sameProtocol && sameAccount ? cfg.model : provider.model;
        if (provider.keyUrl) line(output, C.dim + `获取 API Key：${provider.keyUrl}` + C.reset);
        let apiKey = '';
        while (true) {
          apiKey = await askSecret(rl, output, `API Key${isLocalURL(baseURL) ? '（可留空）' : ''}`, sameAccount && Boolean(cfg.apiKey));
          if (!apiKey && sameAccount) apiKey = cfg.apiKey;
          if (apiKey || isLocalURL(baseURL)) break;
          line(output, C.yellow + '该接口需要 API Key；输入内容会被隐藏。' + C.reset);
        }
        const model = await ask(rl, '模型名', defaultModel);
        if (!model) continue;
        candidate = { baseURL, apiKey, model, protocol: protocol.id };
      }

      line(output, C.dim + `\n正在测试 ${candidate.model} @ ${candidate.baseURL} …` + C.reset);
      try {
        const result = await testConnection(candidate);
        const next = saveCandidate(candidate);
        line(output, C.green + `✓ 连接成功（${result.elapsed}ms）：${result.content}` + C.reset);
        line(output, C.green + `✓ 已保存到 ${CONFIG_PATH}` + C.reset);
        line(output, C.dim + '现在可以运行 `covey` 开始对话。' + C.reset);
        return next;
      } catch (error) {
        line(output, C.red + `✗ 连接失败：${error.message}` + C.reset);
        line(output, C.dim + '原配置尚未被修改。' + C.reset);
        if (await confirm(rl, '重新选择或修改配置？', true)) continue;
        if (!(await confirm(rl, '仍然保存这份未通过测试的配置？', false))) {
          line(output, C.dim + '未保存，保留原配置。' + C.reset);
          return null;
        }
        const next = saveCandidate(candidate);
        line(output, C.yellow + `⚠ 已按你的要求保存到 ${CONFIG_PATH}` + C.reset);
        return next;
      }
    }
  } finally {
    rl.close();
  }
}

export function listConfig() {
  const cfg = loadConfig();
  const apiKey = cfg.apiKey
    ? cfg.apiKey.length <= 8 ? '••••' : `${cfg.apiKey.slice(0, 4)}…${cfg.apiKey.slice(-4)}`
    : '（未设置）';
  console.log(`baseURL:  ${cfg.baseURL}
protocol: ${normalizeProtocol(cfg.protocol)}
model:    ${cfg.model}
apiKey:   ${apiKey}
budget:   ${cfg.maxTokensBudget} tokens（上下文治理阈值）`);
}
