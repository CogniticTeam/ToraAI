import test, { after } from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { existsSync, mkdtempSync, mkdirSync, readFileSync, readdirSync, rmSync } from 'node:fs';
import { createServer } from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = mkdtempSync(join(tmpdir(), 'tora-cli-test-'));
const dataHome = join(root, 'data');
process.env.TORA_HOME = dataHome;
const cliPath = fileURLToPath(new URL('../src/index.js', import.meta.url));

const { listSessions, loadSession, saveSession } = await import('../../core/src/session.js');
const { setModelFetcher } = await import('../../core/src/model-transport.js');
const { disposeAllShells } = await import('../../core/src/tools/shell.js');
const { runOneShot } = await import('../src/repl.js');
const { formatSessionExport, resolveSession } = await import('../src/sessions.js');

after(() => {
  disposeAllShells();
  rmSync(root, { recursive: true, force: true });
});

function workspace(name) {
  const dir = join(root, name);
  mkdirSync(dir, { recursive: true });
  return dir;
}

function putSession(id, title, messages = []) {
  const now = new Date().toISOString();
  return saveSession({ id, title, created: now, updated: now, messages });
}

async function startModelServer(t, respond = () => ({ content: 'fixture-complete' }), format = 'chat') {
  const requests = [], paths = [];
  const server = createServer(async (req, res) => {
    try {
      let raw = '';
      for await (const chunk of req) raw += chunk;
      const request = JSON.parse(raw);
      requests.push(request);
      paths.push(req.url);
      const message = await respond(request, requests.length);
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify(format === 'responses' ? {
        status: 'completed', output: [{ type: 'message', content: [{ type: 'output_text', text: message.content }] }],
        usage: { input_tokens: 8, output_tokens: 3 }
      } : {
        choices: [{ message: { role: 'assistant', ...message } }],
        usage: { prompt_tokens: 8, completion_tokens: 3 }
      }));
    } catch (error) {
      res.writeHead(500, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ error: { message: error.message } }));
    }
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => {
    server.closeAllConnections();
    server.close();
  });
  return { requests, paths, baseURL: `http://127.0.0.1:${server.address().port}/v1` };
}

function runCli(args, { input = '', cwd = root, baseURL = 'http://127.0.0.1:1/v1' } = {}) {
  return new Promise((resolve, reject) => {
    const child = spawn(process.execPath, [cliPath, ...args], {
      cwd,
      stdio: ['pipe', 'pipe', 'pipe'],
      env: {
        PATH: process.env.PATH,
        HOME: root,
        SHELL: '/bin/bash',
        TERM: 'dumb',
        NO_COLOR: '1',
        TORA_HOME: dataHome,
        TORA_BASE_URL: baseURL,
        TORA_API_KEY: 'fixture',
        TORA_MODEL: 'fixture'
      }
    });
    let stdout = '', stderr = '', timedOut = false;
    child.stdout.setEncoding('utf8');
    child.stderr.setEncoding('utf8');
    child.stdout.on('data', chunk => { stdout += chunk; });
    child.stderr.on('data', chunk => { stderr += chunk; });
    child.on('error', reject);
    const timer = setTimeout(() => { timedOut = true; child.kill('SIGKILL'); }, 12_000);
    child.on('close', (code, signal) => {
      clearTimeout(timer);
      if (timedOut) reject(new Error(`CLI timed out\n${stdout}\n${stderr}`));
      else resolve({ code, signal, stdout, stderr });
    });
    child.stdin.end(input);
  });
}

test('CLI 会话导出使用自身消息并支持 Markdown 与 JSON', () => {
  const session = {
    id: 'export-fixture', title: '导出测试', created: '2026-01-01T00:00:00Z', updated: '2026-01-01T00:00:00Z',
    messages: [
      { role: 'system', content: 'INTERNAL_SYSTEM_PROMPT' },
      { role: 'user', content: '检查项目' },
      { role: 'assistant', content: '', tool_calls: [{ id: 'call-1', function: { name: 'Read', arguments: '{"path":"a.js"}' } }] },
      { role: 'tool', tool_call_id: 'call-1', content: '文件内容' },
      { role: 'assistant', content: '检查完成' }
    ]
  };
  assert.deepEqual(JSON.parse(formatSessionExport(session, 'json')), session);
  const markdown = formatSessionExport(session);
  assert.match(markdown, /# 导出测试/);
  assert.match(markdown, /检查项目/);
  assert.match(markdown, /Read \{"path":"a\.js"\}/);
  assert.match(markdown, /文件内容/);
  assert.doesNotMatch(markdown, /INTERNAL_SYSTEM_PROMPT/);
  assert.throws(() => formatSessionExport(session, 'yaml'), /不支持的导出格式/);
});

test('会话恢复支持唯一前缀并拒绝模糊或缺失 ID', () => {
  putSession('prefix-fixture-a', 'A');
  putSession('prefix-fixture-b', 'B');
  assert.equal(resolveSession('prefix-fixture-a').title, 'A');
  assert.throws(() => resolveSession('prefix-fixture-'), /不唯一/);
  assert.throws(() => resolveSession('missing-fixture'), /未找到会话/);
});

test('一次性续聊保留原会话并发送完整历史', async t => {
  putSession('resume-fixture', '已有会话', [
    { role: 'user', content: 'OLD_TASK' },
    { role: 'assistant', content: 'OLD_ANSWER' }
  ]);
  const cwd = workspace('resume');
  const output = t.mock.method(process.stdout, 'write', () => true);
  const currentCwd = t.mock.method(process, 'cwd', () => cwd);
  const previousExit = process.exitCode;
  let request;
  setModelFetcher(async (_url, init) => {
    request = JSON.parse(init.body);
    return Response.json({
      choices: [{ message: { role: 'assistant', content: 'NEW_ANSWER' } }],
      usage: { prompt_tokens: 8, completion_tokens: 3 }
    });
  });
  try {
    process.exitCode = 0;
    await runOneShot({
      baseURL: 'https://cli-fixture.invalid/v1', apiKey: 'fixture', model: 'fixture', thinking: false,
      hooksEnabled: false, injectProjectContext: false, repoMapInject: false, checkpointEnabled: false,
      permissionMode: 'bypass', mcpServers: {}
    }, 'NEW_TASK', { sessionId: 'resume-fixture' });
    assert.equal(process.exitCode, 0);
    assert.deepEqual(request.messages.filter(m => m.role === 'user').map(m => m.content), ['OLD_TASK', 'NEW_TASK']);
    const saved = loadSession('resume-fixture');
    assert.equal(saved.messages.filter(m => m.role === 'user').map(m => m.content).includes('NEW_TASK'), true);
    assert.equal(saved.messages.at(-1).content, 'NEW_ANSWER');
    assert.equal(saved.lastRun.reason, 'completed');
  } finally {
    process.exitCode = previousExit;
    setModelFetcher(null);
    output.mock.restore();
    currentCwd.mock.restore();
  }
});

test('非法选项和权限模式只显示简短错误，不打印堆栈', async () => {
  for (const [args, expected] of [
    [['--definitely-invalid'], /Unknown option/],
    [['--permission', 'unsafe', 'task'], /未知权限模式/],
    [['--protocol', 'invalid', 'task'], /未知 API 协议/]
  ]) {
    const result = await runCli(args);
    assert.equal(result.code, 1);
    assert.match(result.stderr, expected);
    assert.match(result.stderr, /covey --help/);
    assert.doesNotMatch(result.stderr, /\n\s+at\s/);
  }
});

test('covey - 从标准输入执行任务并生成可读会话标题', async t => {
  const server = await startModelServer(t);
  const cwd = workspace('stdin');
  const before = listSessions().length;
  const result = await runCli(['-'], { input: '第一行\n第二行\n', cwd, baseURL: server.baseURL });
  assert.equal(result.code, 0, result.stderr);
  assert.equal(result.stdout.includes('Agent CLI'), false);
  assert.equal(server.requests.length, 1);
  assert.equal(server.requests[0].messages.find(m => m.role === 'user').content, '第一行\n第二行');
  const sessions = listSessions();
  assert.equal(sessions.length, before + 1);
  assert.equal(sessions[0].title, '第一行 第二行');
});

test('单次权限覆盖在无人值守任务中仍然生效', async t => {
  const server = await startModelServer(t, (_request, index) => index === 1 ? {
    content: '',
    tool_calls: [{ id: 'write-1', type: 'function', function: { name: 'Write', arguments: JSON.stringify({ path: 'forbidden.txt', content: 'not allowed' }) } }]
  } : { content: '已说明无法写入' });
  const cwd = workspace('permission');
  const result = await runCli(['--permission', 'explore', '尝试写入'], { cwd, baseURL: server.baseURL });
  assert.equal(result.code, 0, result.stderr);
  assert.equal(server.requests.length, 2);
  assert.equal(existsSync(join(cwd, 'forbidden.txt')), false);
});

test('交互模式恢复会话、导出 JSON 并通过 /exit 正常退出', async () => {
  putSession('interactive-fixture', '交互会话', [{ role: 'user', content: '保留这条消息' }]);
  const cwd = workspace('interactive');
  const result = await runCli(['--session', 'interactive-fixture'], { input: '/export json\n/exit\n', cwd });
  assert.equal(result.code, 0, result.stderr);
  assert.match(result.stdout, /已恢复会话: interactive-fixture/);
  assert.match(result.stdout, /已导出到 tora-session-interactive-fixture\.json/);
  assert.doesNotMatch(result.stdout, /导出失败/);
  const exported = JSON.parse(readFileSync(join(cwd, 'tora-session-interactive-fixture.json'), 'utf8'));
  assert.equal(exported.id, 'interactive-fixture');
  assert.equal(exported.messages[0].content, '保留这条消息');
});

test('空标准输入和缺失会话返回失败且不创建新会话', async () => {
  const before = listSessions().length;
  const empty = await runCli(['-'], { input: ' \n' });
  assert.equal(empty.code, 1);
  assert.match(empty.stderr, /任务内容不能为空/);
  const missing = await runCli(['--session', 'does-not-exist'], { input: '' });
  assert.equal(missing.code, 1);
  assert.match(missing.stderr, /未找到会话/);
  assert.equal(listSessions().length, before);
  assert.equal(readdirSync(root).some(name => name.startsWith('tora-session-')), false);
});

test('CLI --protocol 在一次性任务中选择 OpenAI Responses', async t => {
  const server = await startModelServer(t, () => ({ content: 'responses-complete' }), 'responses');
  const cwd = workspace('protocol-option');
  const result = await runCli(['--protocol', 'openai_responses', '执行任务'], { cwd, baseURL: server.baseURL });
  assert.equal(result.code, 0, result.stderr);
  assert.equal(server.paths[0], '/v1/responses');
  assert.match(result.stdout, /responses-complete/);
});
