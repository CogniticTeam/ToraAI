import test, { after } from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { existsSync, mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { createServer } from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { PassThrough, Writable } from 'node:stream';
import { fileURLToPath } from 'node:url';

const root = mkdtempSync(join(tmpdir(), 'tora-config-wizard-test-'));
const dataHome = join(root, 'data');
const configPath = join(dataHome, 'config.json');
process.env.TORA_HOME = dataHome;
for (const name of ['TORA_BASE_URL', 'TORA_API_KEY', 'TORA_MODEL', 'OPENAI_BASE_URL', 'OPENAI_API_KEY']) delete process.env[name];
const cliPath = fileURLToPath(new URL('../src/index.js', import.meta.url));

const { loadConfig, saveConfig } = await import('../../core/src/config.js');
const { setModelFetcher } = await import('../../core/src/model-transport.js');
const { PROVIDER_PRESETS } = await import('../../core/src/provider-presets.js');
const { CONFIG_PROVIDERS, runConfigWizard } = await import('../src/config-wizard.js');
const CUSTOM_CHOICE = String(CONFIG_PROVIDERS.findIndex(provider => provider.id === 'custom') + 1);
const DISCOVERY_CHOICE = String(CONFIG_PROVIDERS.findIndex(provider => provider.id === 'local-discovery') + 1);
const GOOGLE_CHOICE = String(CONFIG_PROVIDERS.findIndex(provider => provider.id === 'google') + 1);

after(() => rmSync(root, { recursive: true, force: true }));

function runCli(steps, { firstRun = false, home = dataHome } = {}) {
  return new Promise((resolve, reject) => {
    const bootstrap = `Object.defineProperty(process.stdin,'isTTY',{value:true});Object.defineProperty(process.stdout,'isTTY',{value:true});process.argv=[process.argv[0],${JSON.stringify(cliPath)}];await import(${JSON.stringify(cliPath)});`;
    const args = firstRun ? ['--input-type=module', '--eval', bootstrap] : [cliPath, 'config'];
    const child = spawn(process.execPath, args, {
      cwd: root,
      stdio: ['pipe', 'pipe', 'pipe'],
      env: {
        PATH: process.env.PATH,
        HOME: root,
        TERM: 'dumb',
        NO_COLOR: '1',
        TORA_HOME: home,
        TORA_BASE_URL: '',
        TORA_API_KEY: '',
        TORA_MODEL: ''
      }
    });
    let stdout = '', stderr = '', timedOut = false, index = 0;
    const advance = () => {
      const step = steps[index];
      if (!step || !stdout.includes(step[0])) return;
      index++;
      if (index === steps.length) child.stdin.end(step[1]);
      else child.stdin.write(step[1]);
    };
    child.stdout.setEncoding('utf8');
    child.stderr.setEncoding('utf8');
    child.stdout.on('data', chunk => { stdout += chunk; advance(); });
    child.stderr.on('data', chunk => { stderr += chunk; });
    child.on('error', reject);
    const timer = setTimeout(() => { timedOut = true; child.kill('SIGKILL'); }, 12_000);
    child.on('close', code => {
      clearTimeout(timer);
      if (timedOut) reject(new Error(`Config wizard timed out\n${stdout}\n${stderr}`));
      else resolve({ code, stdout, stderr });
    });
  });
}

async function startServer(t, status = 200) {
  const state = { requests: [], configExistedDuringRequest: null };
  const server = createServer(async (req, res) => {
    let raw = '';
    for await (const chunk of req) raw += chunk;
    state.requests.push({ body: JSON.parse(raw), authorization: req.headers.authorization });
    state.configExistedDuringRequest = existsSync(configPath);
    res.writeHead(status, { 'content-type': 'application/json' });
    if (status === 200) {
      res.end(JSON.stringify({ choices: [{ message: { role: 'assistant', content: 'pong' } }] }));
    } else {
      res.end(JSON.stringify({ error: { message: 'invalid fixture key' } }));
    }
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => {
    server.closeAllConnections();
    server.close();
  });
  return { state, baseURL: `http://127.0.0.1:${server.address().port}/v1` };
}

function terminal(steps) {
  let text = '', index = 0;
  const input = new PassThrough();
  const advance = () => {
    const step = steps[index];
    if (!step || !text.includes(step[0])) return;
    index++;
    const finished = index === steps.length;
    setImmediate(() => {
      if (finished) input.end(step[1]);
      else input.write(step[1]);
    });
  };
  const output = new Writable({
    write(chunk, _encoding, callback) {
      text += chunk.toString();
      advance();
      callback();
    }
  });
  advance();
  return { input, output, read: () => text };
}

function completionResponse(content = 'pong') {
  return Response.json({ choices: [{ message: { role: 'assistant', content } }] });
}

test('自定义接口在连接成功前不落盘，成功后保存完整配置', async t => {
  const server = await startServer(t);
  const secret = 'fixture-secret-key';
  const result = await runCli([
    ['选择模型来源', `${CUSTOM_CHOICE}\n`],
    ['选择 API 协议', '1\n'],
    ['接口地址 baseURL', `${server.baseURL}\n`],
    ['API Key', `${secret}\n`],
    ['模型名', 'fixture-model\n']
  ]);
  assert.equal(result.code, 0, result.stderr);
  assert.equal(server.state.configExistedDuringRequest, false);
  assert.equal(server.state.requests.length, 1);
  assert.equal(server.state.requests[0].authorization, `Bearer ${secret}`);
  assert.equal(server.state.requests[0].body.model, 'fixture-model');
  assert.doesNotMatch(result.stdout, /fixture-secret-key/);
  assert.match(result.stdout, /连接成功/);
  const saved = JSON.parse(readFileSync(configPath, 'utf8'));
  assert.equal(saved.baseURL, server.baseURL);
  assert.equal(saved.apiKey, secret);
  assert.equal(saved.model, 'fixture-model');
});

test('连接失败且用户不强制保存时保留原配置', async t => {
  saveConfig({ baseURL: 'https://old.invalid/v1', apiKey: 'old-key', model: 'old-model' });
  const before = readFileSync(configPath, 'utf8');
  const server = await startServer(t, 401);
  const result = await runCli([
    ['选择模型来源', `${CUSTOM_CHOICE}\n`],
    ['选择 API 协议', '1\n'],
    ['接口地址 baseURL', `${server.baseURL}\n`],
    ['API Key', 'new-key\n'],
    ['模型名', 'new-model\n'],
    ['重新选择或修改配置？', 'n\n'],
    ['仍然保存这份未通过测试的配置？', '\n']
  ]);
  assert.equal(result.code, 0, result.stderr);
  assert.match(result.stdout, /连接失败/);
  assert.match(result.stdout, /未保存，保留原配置/);
  assert.equal(readFileSync(configPath, 'utf8'), before);
  assert.deepEqual(
    (({ baseURL, apiKey, model }) => ({ baseURL, apiKey, model }))(loadConfig()),
    { baseURL: 'https://old.invalid/v1', apiKey: 'old-key', model: 'old-model' }
  );
});

test('云端服务商预置地址和默认模型，无需手动填写 baseURL', { timeout: 5000 }, async t => {
  const term = terminal([
    ['选择模型来源', '2\n'],
    ['API Key:', 'cloud-key\n'],
    ['模型名', '\n']
  ]);
  let request;
  setModelFetcher(async (url, init) => {
    request = { url, body: JSON.parse(init.body), authorization: init.headers.authorization ?? init.headers.Authorization };
    return completionResponse();
  });
  t.after(() => setModelFetcher(null));
  const configured = await runConfigWizard({ input: term.input, output: term.output });
  assert.equal(configured.baseURL, 'https://api.deepseek.com/v1');
  assert.equal(configured.model, 'deepseek-chat');
  assert.equal(configured.apiKey, 'cloud-key');
  assert.equal(request.url, 'https://api.deepseek.com/v1/chat/completions');
  assert.equal(request.body.model, 'deepseek-chat');
  assert.equal(request.authorization, 'Bearer cloud-key');
});

test('本地模型自动发现后可直接按序号选择', { timeout: 5000 }, async t => {
  const term = terminal([
    ['选择模型来源', `${DISCOVERY_CHOICE}\n`],
    ['发现 2 个本地模型', '2\n']
  ]);
  let request;
  setModelFetcher(async (url, init) => {
    request = { url, body: JSON.parse(init.body), headers: init.headers };
    return completionResponse();
  });
  t.after(() => setModelFetcher(null));
  const configured = await runConfigWizard({
    input: term.input,
    output: term.output,
    discover: async () => [{
      label: 'Ollama', baseURL: 'http://127.0.0.1:11434/v1', models: ['local-one', 'local-two']
    }]
  });
  assert.equal(configured.baseURL, 'http://127.0.0.1:11434/v1');
  assert.equal(configured.model, 'local-two');
  assert.equal(configured.apiKey, '');
  assert.equal(request.url, 'http://127.0.0.1:11434/v1/chat/completions');
  assert.equal(request.body.model, 'local-two');
  assert.ok(!JSON.stringify(request.headers).includes('old-key'));
  assert.match(term.read(), /发现 2 个本地模型/);
});

test('取消向导不会创建或修改配置', async () => {
  const before = readFileSync(configPath, 'utf8');
  const result = await runCli([['选择模型来源', '0\n']]);
  assert.equal(result.code, 0, result.stderr);
  assert.match(result.stdout, /已取消，未修改配置/);
  assert.equal(readFileSync(configPath, 'utf8'), before);
});

test('首次交互启动自动进入向导，保存后进入 REPL 且不回显 Key', { timeout: 8000 }, async t => {
  const server = await startServer(t);
  const home = join(root, 'first-run-home');
  const secret = 'first-run-secret';
  const result = await runCli([
    ['选择模型来源', `${CUSTOM_CHOICE}\n`],
    ['选择 API 协议', '1\n'],
    ['接口地址 baseURL', `${server.baseURL}\n`],
    ['API Key', `${secret}\n`],
    ['模型名', 'first-model\n']
  ], { firstRun: true, home });
  assert.equal(result.code, 0, result.stderr);
  assert.match(result.stdout, /Covey 模型快速配置/);
  assert.match(result.stdout, /连接成功/);
  assert.match(result.stdout, /Agent CLI/);
  assert.doesNotMatch(result.stdout, /first-run-secret/);
  const saved = JSON.parse(readFileSync(join(home, 'config.json'), 'utf8'));
  assert.equal(saved.baseURL, server.baseURL);
  assert.equal(saved.apiKey, secret);
  assert.equal(saved.model, 'first-model');
});

test('CLI 与 Desktop 使用同一服务商目录和默认模型', () => {
  const cliProviders = CONFIG_PROVIDERS.filter(provider => provider.id !== 'local-discovery');
  assert.deepEqual(cliProviders.map(provider => provider.id), PROVIDER_PRESETS.map(provider => provider.key));
  assert.equal(new Set(cliProviders.map(provider => provider.id)).size, cliProviders.length);
  for (const preset of PROVIDER_PRESETS) {
    const cli = cliProviders.find(provider => provider.id === preset.key);
    assert.equal(cli.label, preset.label);
    assert.equal(cli.baseURL, preset.baseURL);
    assert.equal(cli.keyUrl, preset.keyUrl);
    assert.equal(cli.needKey, preset.needKey);
    assert.equal(cli.model, preset.defaultModel);
    assert.equal(cli.protocol, preset.protocol);
    assert.equal(typeof preset.defaultModel, 'string');
  }
  const desktop = readFileSync(new URL('../../desktop/frontend/src/components/dialog/SettingsDialog.tsx', import.meta.url), 'utf8');
  assert.match(desktop, /PROVIDER_PRESETS\.map/);
  assert.match(desktop, /setFModel\(def\?\.defaultModel/);
  assert.doesNotMatch(desktop, /const PROVIDER_DEFS/);
});

test('自定义 OpenAI Responses 协议会保存并调用 Responses 端点', { timeout: 5000 }, async t => {
  const term = terminal([
    ['选择模型来源', `${CUSTOM_CHOICE}\n`],
    ['选择 API 协议', '2\n'],
    ['接口地址 baseURL', 'https://api.openai.com/v1\n'],
    ['API Key', 'responses-key\n'],
    ['模型名', 'gpt-4o-mini\n']
  ]);
  let request;
  setModelFetcher(async (url, init) => {
    request = { url, body: JSON.parse(init.body) };
    return Response.json({ status: 'completed', output: [{ type: 'message', content: [{ type: 'output_text', text: 'pong' }] }] });
  });
  t.after(() => setModelFetcher(null));
  const configured = await runConfigWizard({ input: term.input, output: term.output });
  assert.equal(configured.protocol, 'openai_responses');
  assert.equal(request.url, 'https://api.openai.com/v1/responses');
  assert.equal(request.body.model, 'gpt-4o-mini');
});

test('Google 原生协议从共享服务商目录进入 GenerateContent', { timeout: 5000 }, async t => {
  const term = terminal([
    ['选择模型来源', `${GOOGLE_CHOICE}\n`],
    ['API Key', 'google-key\n'],
    ['模型名', '\n']
  ]);
  let request;
  setModelFetcher(async (url, init) => {
    request = { url, body: JSON.parse(init.body) };
    return Response.json({ candidates: [{ content: { parts: [{ text: 'pong' }] } }] });
  });
  t.after(() => setModelFetcher(null));
  const configured = await runConfigWizard({ input: term.input, output: term.output });
  assert.equal(configured.protocol, 'gemini_generate');
  assert.equal(configured.model, 'gemini-2.5-flash');
  assert.equal(request.url, 'https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:streamGenerateContent?alt=sse');
  assert.equal(request.body.model, undefined);
});
