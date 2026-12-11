import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { once } from 'node:events';
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test, { after, before } from 'node:test';
import { setTimeout as delay } from 'node:timers/promises';

const home = mkdtempSync(join(tmpdir(), 'tora-desktop-harness-'));
process.env.TORA_HOME = home;

const { decidePermission, runAgent } = await import('../src/agent.js');
const { startASAPIServer } = await import('../src/asapi/server.js');
const { isRunning } = await import('../src/asapi/bridge.js');
const { createAgent, createSessionRecord, listAgents, loadSessionRecord, saveSessionRecord } = await import('../src/asapi/store.js');
const { readSessionEvents } = await import('../src/asapi/session-events.js');
const { sessionToolOutputs } = await import('../src/asapi/tool-outputs.js');
const { loadConfig, saveConfig } = await import('../src/config.js');
const { readModelResponse, setModelFetcher } = await import('../src/model-transport.js');
const { registerSecret } = await import('../src/security.js');
const { listCheckpoints } = await import('../src/tools/checkpoint.js');

const cfg = {
  baseURL: 'https://desktop-harness.invalid/v1', apiKey: 'fixture', model: 'deepseek-harness-fixture',
  injectProjectContext: false, hooksEnabled: false, checkpointEnabled: false, shellSandbox: false,
  persistentShell: false, permissionRules: [], mcpServers: {}, forceReact: false, toolOutputLimit: 6000,
  maxTokensBudget: 24000,
};
let server;
let base;
let integrationCalls;
let externalCalls;
const externalTool = {
  name: 'mcp__fixture__echo', description: 'Returns a test message', parameters: { type: 'object' },
  async execute() { externalCalls++; return 'echoed'; },
};

before(async () => {
  const plugins = { skillContext() { return ''; }, async mcpTools() { integrationCalls++; return [externalTool]; } };
  server = await startASAPIServer({ desktopHarness: true, desktopPlugins: plugins });
  base = `http://127.0.0.1:${server.address().port}`;
});
after(async () => {
  setModelFetcher(null);
  server?.closeAllConnections();
  if (server) await new Promise(resolve => server.close(resolve));
  rmSync(home, { recursive: true, force: true });
});

function session({ cwd = null, mode = 'default', config = {}, agent = listAgents()[0], ...runConfig } = {}) {
  saveConfig({ ...cfg, ...runConfig });
  const record = createSessionRecord({
    coveyCfg: loadConfig(), agent_id: agent.id, cwd,
    chat_model_config: { type: 'openai_compatible', credential_id: '', model: cfg.model, parameters: { thinking: false } },
  });
  Object.assign(record.config, { naming: { auto: false }, ...config });
  record.state.permission_mode = mode;
  return saveSessionRecord(record);
}

const call = (id, name, args = {}) => ({ id, type: 'function', function: { name, arguments: JSON.stringify(args) } });
const tools = (...tool_calls) => ({ content: '', tool_calls });
const reply = content => ({ content });
const names = request => request.tools?.map(tool => tool.function.name) ?? [];

function model(respond) {
  const requests = [];
  setModelFetcher(async (url, init) => {
    assert.ok(url.startsWith(cfg.baseURL));
    const request = JSON.parse(init.body);
    requests.push(request);
    const answer = await respond(request, requests.length);
    if (answer instanceof Response) return answer;
    return Response.json({
      choices: [{ message: { role: 'assistant', ...answer } }],
      usage: { prompt_tokens: 10, completion_tokens: 2 },
    });
  });
  return requests;
}

const jsonRequest = (url, method, value) => fetch(url, {
  method, ...(value === undefined ? {} : {
    headers: { 'content-type': 'application/json' }, body: JSON.stringify(value),
  }),
});

async function send(record, text, endpoint = base) {
  const response = await jsonRequest(`${endpoint}/chat/`, 'POST', {
    session_id: record.id, agent_id: record.agent_id,
    input: { content: [{ type: 'text', text }] },
  });
  assert.equal(response.status, 200, await response.text());
}

async function settledReply(record) {
  const deadline = Date.now() + 5000;
  while (isRunning(record.id) && Date.now() < deadline) await delay(15);
  assert.equal(isRunning(record.id), false, 'desktop run did not settle');
  return loadSessionRecord(record.id).display.at(-1);
}

async function run(record, text) {
  await send(record, text);
  return settledReply(record);
}

async function observeReply(record, text, onFrame) {
  const signal = AbortSignal.timeout(6500);
  const response = await fetch(`${base}/sessions/${record.id}/stream?agent_id=${record.agent_id}`, { signal });
  const events = [];
  const read = async () => {
    for await (const { data } of readModelResponse(response, signal)) {
      events.push(data);
      await onFrame?.(data);
      if (data.type === 'REPLY_END') break;
    }
  };
  const [finished] = await Promise.all([run(record, text), read()]);
  const history = await (await fetch(`${base}/sessions/${record.id}/messages`)).json();
  assert.deepEqual(history.messages.at(-1).content, finished.content);
  return { finished, events };
}

function assertRetracted({ finished, events }, rejectedText) {
  const delta = events.find(frame => frame.type === 'TEXT_BLOCK_DELTA' && frame.delta === rejectedText);
  assert.ok(delta, '候选应真实经过模型的正常流式通道');
  const retraction = events.find(frame => frame.name === 'candidate_retracted' &&
    frame.value.reply_id === finished.id && frame.value.block_ids.includes(delta.block_id));
  assert.ok(retraction, 'SSE 应撤回已经发出的候选正文');
  assert.ok(!finished.content.some(block => block.type === 'text' && block.text.includes(rejectedText)));
}

const resume = (record, replyId) => jsonRequest(
  `${base}/sessions/${record.id}/resume?agent_id=${record.agent_id}`, 'POST',
  { reply_id: replyId, view_mode: 'tocode' },
);

test('desktop first request is smaller and starts without loading integrations', async t => {
  const record = session({ cwd: home });
  integrationCalls = 0;
  const requests = model(() => reply('完成'));
  const full = [];
  for await (const event of runAgent({
    cfg: { ...cfg, thinking: false }, messages: [{ role: 'user', content: '普通问题' }], cwd: home,
  })) full.push(event);

  const result = await run(record, '普通问题');
  const oldMetrics = full.at(-1).metrics;
  const current = result.metadata.harness.metrics;
  assert.equal(result.finished_reason, 'completed');
  assert.equal(integrationCalls, 0);
  assert.equal(requests.length, 2);
  assert.ok(names(requests[1]).includes('Bash'));
  assert.ok(!names(requests[1]).includes('Computer'));
  assert.match(requests[1].messages[0].content, /The workspace is already selected/);
  assert.match(requests[1].messages[0].content, /send independent file reads together/);
  assert.ok(!requests[1].messages[0].content.includes(home));
  assert.ok(current.firstToolTokens < oldMetrics.firstToolTokens * 0.65);
  assert.equal(current.modelCalls, 1);
  assert.ok(Number.isSafeInteger(current.modelWaitMs));
  assert.equal(current.toolBatchMs, 0);
  t.diagnostic(`tool definitions ${oldMetrics.firstRequestTools} → ${current.firstRequestTools}; estimated tokens ${oldMetrics.firstToolTokens} → ${current.firstToolTokens}`);
});

test('discovery appends tools in order, loads integrations once, and keeps the real permission gate', async () => {
  const record = session({ cwd: home, permissionRules: [
    { tool_name: externalTool.name, behavior: 'deny' },
  ] });
  externalCalls = integrationCalls = 0;
  const requests = model((_request, number) => {
    if (number === 1) return tools(call('browser', 'ToolSearch', { query: 'Browser' }));
    if (number === 2) return tools(call('integration', 'ToolSearch', { query: 'echo', scope: 'integrations' }));
    if (number === 3) return tools(call('again', 'ToolSearch', { query: 'echo', scope: 'integrations' }));
    if (number === 4) return tools(call('denied', externalTool.name));
    return reply('流程结束');
  });
  const result = await run(record, '发现工具并遵守权限');
  assert.equal(result.finished_reason, 'completed');
  assert.equal(integrationCalls, 1);
  assert.equal(externalCalls, 0);
  assert.deepEqual(names(requests[1]), [...names(requests[0]), 'Browser']);
  assert.deepEqual(names(requests[2]), [...names(requests[1]), externalTool.name]);
  assert.deepEqual(names(requests[3]), names(requests[2]));
  assert.match(requests[4].messages.at(-1).content, /命中用户禁用规则/);
  assert.equal(result.metadata.harness.metrics.deniedToolCalls, 1);
});

test('unmatched discovery directs file work to Read and repeated identical misses stop promptly', async () => {
  const record = session({ cwd: home });
  const requests = model((_request, index) => tools(call('miss-' + index, 'ToolSearch', { query: 'missingModuleFixture' })));
  const result = await run(record, '检查指定文件');
  assert.equal(result.finished_reason, 'error');
  assert.equal(requests.length, 3);
  assert.match(requests[1].messages.at(-1).content, /Read\(path\).*Glob.*Grep/);
  assert.equal(result.metadata.harness.metrics.failedToolCalls, 3);
  assert.equal(result.content.filter(block => block.type === 'tool_result' && block.state === 'error').length, 3);
});

test('ReAct discovers schemas while ordinary Covey Chat stays web-only', async () => {
  const react = session({ cwd: home, forceReact: true });
  const requests = model((_request, number) => reply(number === 1
    ? '```json\n{"tool":"ToolSearch","args":{"query":"Browser"}}\n```' : '完成'));
  assert.equal((await run(react, '查找浏览器工具')).finished_reason, 'completed');
  assert.equal(requests[0].tools, undefined);
  assert.match(requests[1].messages.at(-1).content, /参数：\{"type":"object".*"action"/s);

  const chat = session({ cwd: home, config: { application_mode: 'tochat', task_mode: 'chat', model_source: 'custom' } });
  integrationCalls = 0;
  const chatRequests = model(() => reply('聊天回复'));
  assert.equal((await run(chat, '你好')).finished_reason, 'completed');
  assert.deepEqual(names(chatRequests[0]).sort(), ['WebFetch', 'WebSearch']);
  assert.doesNotMatch(chatRequests[0].messages[0].content, /The workspace is already selected/);
  assert.equal(integrationCalls, 0);
});

test('ReAct keeps tool examples in ordinary answers and executes only a standalone action', async () => {
  const cwd = mkdtempSync(join(home, 'react-example-'));
  const example = '参数示例如下。\n```json\n{"tool":"Write","args":{"path":"example","content":"sample"}}\n```';
  const record = session({ cwd, mode: 'bypass', forceReact: true });
  const requests = model((_request, number) => reply(number === 1 ? example : '结束'));
  const result = await run(record, '解释这种工具调用格式');
  assert.equal(result.finished_reason, 'completed');
  assert.equal(requests.length, 1);
  assert.deepEqual(readdirSync(cwd), []);
  assert.deepEqual(result.content.filter(block => block.type === 'text').map(block => block.text), [example]);
});

test('ReAct rejects malformed action arguments and delivers the decoded final answer', async () => {
  const record = session({ cwd: home, forceReact: true });
  const answer = '已核对。\n第二行。';
  const requests = model((_request, number) => reply(number === 1
    ? '{"tool":"TaskList","args":"oops"}'
    : '```json\n' + JSON.stringify({ final: answer }) + '\n```'));
  const result = await run(record, '核对任务清单');
  assert.equal(result.finished_reason, 'completed');
  assert.equal(requests.length, 2);
  assert.match(requests[1].messages.at(-1).content, /参数不是合法 JSON 对象/);
  assert.equal(result.content.find(block => block.type === 'tool_result').state, 'error');
  assert.deepEqual(result.content.filter(block => block.type === 'text').map(block => block.text), [answer]);
  assert.equal(loadSessionRecord(record.id).internal.at(-1).content, answer);
});

test('a visual ReAct model receives the image returned by its tool', async t => {
  const { setBrowserDriver, clearBrowserDriver } = await import('../src/tools/browser.js');
  const image = 'data:image/png;base64,cG5n';
  setBrowserDriver(async () => ({ data_url: image, title: 'fixture', url: 'https://example.com' }));
  t.after(clearBrowserDriver);
  const record = session({ cwd: home, forceReact: true, vision: true });
  const requests = model((_request, number) => reply(number === 1
    ? '{"tool":"Browser","args":{"action":"screenshot"}}' : '收到截图'));
  assert.equal((await run(record, '查看当前网页')).finished_reason, 'completed');
  const message = requests[1].messages.at(-1);
  assert.equal(message.role, 'user');
  assert.ok(Array.isArray(message.content));
  assert.match(message.content[0].text, /成功/);
  assert.equal(message.content[1]?.image_url.url, image);
});

test('desktop self-review sees the failed ReAct call and can reject an unsupported success claim', async () => {
  const agent = createAgent({ name: 'Review fixture', review_config: {
    enabled: true, max_rounds: 0, min_tool_calls: 1, only_after_mutation: false,
  } });
  const record = session({ cwd: home, agent, mode: 'bypass', forceReact: true });
  const requests = model((request, number) => {
    if (number === 1) return reply('{"tool":"MissingReviewTool","args":{}}');
    if (number === 2) return reply('全部完成');
    const failed = request.messages.at(-1).content.includes('[tool-result] MissingReviewTool → FAIL');
    return reply(JSON.stringify({ passed: !failed, issues: failed ? ['工具失败'] : [], reason: '' }));
  });
  const observed = await observeReply(record, '核对结果');
  const result = observed.finished;
  assert.equal(result.finished_reason, 'error');
  assert.equal(requests.length, 3);
  const evidence = requests.at(-1).messages.at(-1).content;
  assert.match(evidence, /\[call\] MissingReviewTool/);
  assert.match(evidence, /未知工具/);
  assertRetracted(observed, '全部完成');
  assert.ok(result.content.some(block => block.type === 'tool_result' && block.state === 'error'));
});

test('self-review withdraws only the rejected candidate before the next attempt, including reloaded progress', async () => {
  const agent = createAgent({ name: 'Review retry', review_config: { enabled: true, max_rounds: 1, min_tool_calls: 1, only_after_mutation: false } });
  const record = session({ cwd: home, mode: 'bypass', agent });
  let resume;
  const resumeAfterReload = new Promise(resolve => { resume = resolve; });
  let actions = 0, reviews = 0, observedDuringRepair = false;
  const requests = model(async body => {
    if (!body.tools) return reply(JSON.stringify({ passed: ++reviews > 1, issues: reviews === 1 ? ['核对后再说明'] : [], reason: 'fixture' }));
    actions++;
    if (actions === 1) return { ...tools(call('inspect-task', 'TaskList')), content: '先检查任务列表' };
    if (actions === 2) return reply('已完成未经验证的改动');
    await Promise.race([resumeAfterReload, delay(3000, undefined, { ref: false })]);
    return reply('已按实际检查修正结论');
  });
  const observed = await observeReply(record, '核对任务状态', async data => {
    if (data.name !== 'candidate_retracted') return;
    try {
      const during = await (await fetch(`${base}/sessions/${record.id}/messages`)).json();
      assert.equal(during.is_running, true);
      assert.deepEqual(during.messages.at(-1).content.filter(b => b.type === 'text').map(b => b.text), ['先检查任务列表']);
      observedDuringRepair = true;
    } finally { resume(); }
  });
  assert.equal(observedDuringRepair, true);
  assert.equal(observed.finished.finished_reason, 'completed');
  assert.deepEqual(observed.finished.content.filter(b => b.type === 'text').map(b => b.text), ['先检查任务列表', '已按实际检查修正结论']);
  assert.ok(observed.finished.content.some(b => b.type === 'tool_result' && b.name === 'TaskList'));
  assertRetracted(observed, '已完成未经验证的改动');
  assert.ok(requests.filter(r => r.tools).at(-1).messages.some(m => m.role === 'assistant' && m.content === '已完成未经验证的改动'));
});

test('a live permission update takes effect after the first tool warms the reader', async () => {
  const cwd = mkdtempSync(join(home, 'permission-latency-'));
  writeFileSync(join(cwd, 'existing.txt'), 'read first');
  const record = session({ cwd, mode: 'accept_edits' });
  const requests = model(async (_request, number) => {
    if (number === 1) return tools(call('read-warmup', 'Read', { path: 'existing.txt' }));
    if (number === 2) {
      const update = await jsonRequest(`${base}/sessions/${record.id}`, 'PATCH', { permission_mode: 'explore' });
      assert.equal(update.status, 200);
      return tools(call('must-deny', 'Write', { path: 'unauthorized.txt', content: 'should not appear' }));
    }
    return reply('已按当前权限结束');
  });
  const finished = await run(record, '核对当前权限');
  assert.equal(finished.finished_reason, 'completed');
  assert.match(requests[2].messages.at(-1).content, /explore/);
  assert.equal(finished.metadata.harness.metrics.deniedToolCalls, 1);
  assert.deepEqual(readdirSync(cwd), ['existing.txt']);
});

test('desktop approval modes distinguish web access, workspace edits and risky actions', () => {
  const work = { desktopApprovals: true };
  const decide = (mode, name, args = {}, rules = []) => decidePermission(mode, name, args, rules, work).behavior;
  assert.equal(decide('default', 'Read', { path: 'a.js' }), 'allow');
  assert.equal(decide('default', 'Write', { path: 'a.js' }), 'ask');
  assert.equal(decide('default', 'WebSearch', { query: 'test' }), 'ask');
  assert.equal(decide('default', 'WebFetch', { url: 'https://example.invalid' }), 'ask');
  assert.equal(decide('default', 'Browser', { action: 'new_tab' }), 'allow');
  assert.equal(decide('default', 'Browser', { action: 'new_tab', url: 'https://example.invalid' }), 'ask');
  assert.equal(decide('accept_edits', 'Edit', { path: 'a.js' }), 'allow');
  assert.equal(decide('accept_edits', 'Browser', { action: 'read' }), 'allow');
  assert.equal(decide('accept_edits', 'Browser', { action: 'click' }), 'ask');
  assert.equal(decide('accept_edits', 'Git', { subcommand: 'push' }), 'ask');
  assert.equal(decide('accept_edits', 'Checkpoint', { action: 'restore' }), 'ask');
  assert.equal(decide('bypass', 'Bash'), 'allow');
  assert.equal(decide('bypass', 'Bash', {}, [{ tool_name: 'Bash', behavior: 'deny' }]), 'deny');
  assert.equal(decide('explore', 'Write'), 'deny');
  assert.equal(decide('dont_ask', 'Bash'), 'deny');
});

test('a refused website request returns to the desktop model as a denied tool call', async () => {
  model((_body, number) => number === 1
    ? tools(call('fetch-site', 'WebFetch', { url: 'https://example.invalid' }))
    : reply('已结束'));
  const confirmations = [];
  const events = [];
  for await (const event of runAgent({
    cfg: { ...cfg, thinking: false }, cwd: home, desktopHarness: true, permissionMode: 'default',
    messages: [{ role: 'user', content: '打开网页' }],
    permissionAsk: async ({ name }) => { confirmations.push(name); return { confirmed: false }; },
  })) events.push(event);
  assert.deepEqual(confirmations, ['WebFetch']);
  assert.match(events.find(event => event.type === 'tool-result')?.result, /用户拒绝/);
});

test('only the current request gets changing workspace context; the system prefix stays stable', async () => {
  const cwd = mkdtempSync(join(home, 'project-'));
  execFileSync('git', ['init', '-q', cwd]);
  writeFileSync(join(cwd, 'AGENTS.md'), 'Keep the project conventions.');
  const record = session({ cwd, injectProjectContext: true, repoMapInject: false, changesAware: true });
  const requests = model(() => reply('完成'));
  await run(record, '第一条任务');
  writeFileSync(join(cwd, 'new-file.js'), 'export const sample = 1;');
  await run(record, '第二条任务');
  assert.equal(requests[0].messages[0].content, requests[1].messages[0].content);
  assert.match(requests[1].messages[0].content, /Keep the project conventions/);
  assert.equal(requests[1].messages[1].content, '第一条任务');
  assert.match(requests[1].messages.at(-1).content, /第二条任务[\s\S]*new-file\.js/);
  assert.doesNotMatch(JSON.stringify(loadSessionRecord(record.id).internal), /本轮工作环境与召回资料/);
});

test('provider context rejection compacts and retries once with the same goal and tool protocol', async () => {
  const record = session({ cwd: home });
  record.internal = [
    ...Array.from({ length: 8 }, (_, i) => [
      { role: 'user', content: `旧任务 ${i}` },
      { role: 'assistant', content: '旧结果 '.repeat(300) },
    ]).flat(),
    { role: 'assistant', content: '', tool_calls: [call('previous-read', 'Read', { path: 'a.js' })] },
    { role: 'tool', tool_call_id: 'previous-read', content: '最近的工具结果' },
  ];
  saveSessionRecord(record);
  const rejection = () => Response.json({ error: { message: 'request (16553 tokens) exceeds the available context size (16384 tokens), try increasing it' } }, { status: 400 });
  const requests = model((_request, number) => number === 1 ? rejection() : reply('恢复成功'));
  const result = await run(record, '保留这个任务目标');
  assert.equal(result.finished_reason, 'completed');
  assert.equal(requests.length, 2);
  assert.deepEqual(names(requests[0]), names(requests[1]));
  assert.ok(JSON.stringify(requests[1].messages).length < JSON.stringify(requests[0].messages).length);
  assert.equal(requests[1].messages.at(-1).content, '保留这个任务目标');
  assert.equal(requests[1].messages.find(message => message.tool_call_id === 'previous-read')?.content, '最近的工具结果');
  assert.equal(result.metadata.harness.metrics.contextRetries, 1);

  const short = session({ cwd: home });
  const failedRequests = model(rejection);
  assert.equal((await run(short, '保留请求')).finished_reason, 'error');
  assert.equal(failedRequests.length, 1);
});

test('live file edits keep the same line counts as reopened history and bound inline diff size', async () => {
  const cwd = mkdtempSync(join(home, 'streamed-edit-'));
  const marker = 'fixture-context-secret-for-diff';
  registerSecret(marker);
  writeFileSync(join(cwd, 'small.txt'), ['old', marker, 'keep', 'old'].join('\n'));
  writeFileSync(join(cwd, 'large.txt'), ('old ' + 'z'.repeat(160) + '\n').repeat(1000));
  const record = session({ cwd, mode: 'accept_edits' });
  const edit = path => call(path, 'Edit', { path, old_string: 'old', new_string: 'new', replace_all: true });
  model((_body, n) => n === 1 ? tools(edit('small.txt'), edit('large.txt')) : reply('已修改'));
  const signal = AbortSignal.timeout(5000);
  const stream = await fetch(`${base}/sessions/${record.id}/stream?agent_id=${record.agent_id}`, { signal });
  await run(record, '修改两个文件');
  const results = new Map();
  for await (const { data } of readModelResponse(stream, signal)) {
    if (data.type === 'TOOL_RESULT_END') results.set(data.tool_call_id, data.metadata);
    if (data.type === 'REPLY_END') break;
  }
  const history = await (await fetch(`${base}/sessions/${record.id}/messages`)).json();
  const stored = history.messages.at(-1).content.filter(block => block.type === 'tool_result');
  assert.equal(stored.length, 2);
  for (const block of stored) {
    const count = block.id === 'small.txt' ? 2 : 1000;
    assert.deepEqual([block.metadata.added, block.metadata.removed], [count, count]);
    const live = results.get(block.id);
    assert.ok(Object.keys(live).every(key => ['duration_ms', 'tool_output_id', 'diff', 'added', 'removed'].includes(key)));
    assert.deepEqual([live.added, live.removed], [count, count]);
    if (block.id === 'small.txt') {
      assert.equal(live.diff, block.metadata.diff);
      assert.match(live.diff, /\n-old\n\+new/);
      assert.equal(live.diff.includes(marker), false);
    } else {
      assert.ok(block.metadata.diff.length > 200000);
      assert.equal(live.diff, undefined);
      assert.ok(Buffer.byteLength(JSON.stringify(live)) < 1024);
    }
  }
});

test('Bash keeps a bounded preview and a private, paged archive across forks', async () => {
  const secret = 'fixture-private-value-never-store';
  registerSecret(secret);
  const cwd = mkdtempSync(join(home, 'output-'));
  const fileText = `${'A'.repeat(3500)}\nMIDDLE_🧪 ${secret} END_MIDDLE\n${'Z'.repeat(3500)}`;
  writeFileSync(join(cwd, 'log.txt'), fileText);
  const agent = createAgent({ name: 'Short output fixture', context_config: { tool_result_limit: 640 } });
  const record = session({ cwd, agent });
  let id;
  const requests = model((request, number) => {
    if (number === 1) return tools(call('bash-result', 'Bash', { command: 'cat log.txt' }));
    if (number === 2) {
      const text = request.messages.at(-1).content;
      id = /id: ([\w-]+)/.exec(text)?.[1];
      if (id) return tools(call('output-page', 'ToolOutput', { id, offset: 3500, limit: 150 }));
    }
    return reply('已读取中段');
  });
  const finished = await run(record, '查看日志中段');
  assert.equal(finished.finished_reason, 'completed', finished.error?.message);
  const preview = requests[1].messages.at(-1).content;
  assert.ok(preview.length <= 640, preview);
  assert.match(preview, /exit_code: 0\nA+/);
  assert.match(preview, /Z+$/);
  assert.doesNotMatch(preview, /MIDDLE/);
  assert.ok(id, preview);
  assert.match(requests[2].messages.at(-1).content, /MIDDLE_🧪 .*END_MIDDLE/);
  assert.doesNotMatch(sessionToolOutputs(record.id).read(id), /fixture-private-value-never-store/);
  assert.equal(finished.metadata.harness.metrics.archivedOutputs, 1);
  assert.ok(readSessionEvents(record.id).events.some(event => event.type === 'internal-append'));

  const fork = await jsonRequest(`${base}/sessions/${record.id}/fork`, 'POST', { name: '保留日志的分支' });
  assert.equal(fork.status, 200);
  const branch = loadSessionRecord((await fork.json()).session_id);
  const foreign = session();
  assert.equal(sessionToolOutputs(foreign.id).read(id), null);
  assert.equal((await jsonRequest(`${base}/sessions/${record.id}`, 'DELETE')).status, 200);
  assert.equal(sessionToolOutputs(record.id).read(id), null);
  assert.match(sessionToolOutputs(branch.id).read(id), /MIDDLE_🧪/);
});

test('a dispatched persistent shell command is never run again after the shell exits', async () => {
  const cwd = mkdtempSync(join(home, 'shell-'));
  const record = session({ cwd, persistentShell: true, mode: 'bypass' });
  const requests = model((_request, number) => number === 1
    ? tools(call('drop-shell', 'Bash', { command: 'printf x >> executions; exit 7' }))
    : reply('执行状态需核对'));
  assert.equal((await run(record, '执行一次')).finished_reason, 'completed');
  assert.equal(readFileSync(join(cwd, 'executions'), 'utf8'), 'x');
  assert.match(requests[1].messages.at(-1).content, /^exit_code: 7\b/);
});

test('a duplicate tool ID is repaired before any batch side effect or journal entry', async () => {
  const cwd = mkdtempSync(join(home, 'duplicate-intent-'));
  const record = session({ cwd, mode: 'bypass' });
  const command = id => call(id, 'Bash', { command: 'printf X >> attempts' });
  const requests = model((request, number) => {
    if (number === 1) return tools(command('shared-id'), command('shared-id'));
    if (request.messages.at(-1).role === 'user') return tools(command('correct-id'));
    return reply('已执行一次');
  });
  const result = await run(record, '记录一次');
  assert.equal(result.finished_reason, 'completed');
  assert.equal(readFileSync(join(cwd, 'attempts'), 'utf8'), 'X');
  assert.equal(requests.length, 3);
  assert.equal(result.metadata.harness.metrics.toolCalls, 1);
  const history = loadSessionRecord(record.id).internal;
  assert.ok(!history.some(message => message.tool_calls?.some(tool => tool.id === 'shared-id')));
  assert.equal(history.filter(message => message.tool_call_id === 'correct-id').length, 1);
});

test('provider IDs reused across turns retain separate desktop call cards and original wire IDs', async () => {
  const cwd = mkdtempSync(join(home, 'reused-id-'));
  writeFileSync(join(cwd, 'a'), 'FIRST');
  writeFileSync(join(cwd, 'b'), 'SECOND');
  const record = session({ cwd });
  const requests = model((_request, number) => number < 3
    ? tools(call('call_0', 'Read', { path: number === 1 ? 'a' : 'b' })) : reply('已读两份内容'));
  const result = await run(record, '读 a 和 b');
  const calls = result.content.filter(block => block.type === 'tool_call');
  const results = result.content.filter(block => block.type === 'tool_result');
  assert.equal(calls.length, 2);
  assert.notEqual(calls[0].id, calls[1].id);
  assert.deepEqual(results.map(block => block.id), calls.map(block => block.id));
  assert.match(results[0].output[0].text, /FIRST/);
  assert.match(results[1].output[0].text, /SECOND/);
  const wire = requests.at(-1).messages;
  assert.deepEqual(wire.flatMap(message => (message.tool_calls ?? []).map(tool => tool.id)), ['call_0', 'call_0']);
  assert.deepEqual(wire.filter(message => message.role === 'tool').map(message => message.tool_call_id), ['call_0', 'call_0']);
});

test('a mandatory Stop check prevents a completed reply when its command fails', async () => {
  const record = session({ cwd: home, hooksEnabled: true });
  const file = join(home, 'hooks.json');
  writeFileSync(file, JSON.stringify({ Stop: [{ required: true, command: 'exit 1' }] }));
  try {
    const requests = model(() => reply('模型声称已完成'));
    const observed = await observeReply(record, '检查完成状态');
    const finished = observed.finished;
    assert.equal(finished.error.type, 'blocked');
    assert.equal(finished.metadata.harness.reason, 'blocked');
    assert.match(finished.error.message, /完成校验未通过/);
    assert.equal(requests.length, 1);
    assertRetracted(observed, '模型声称已完成');
    assert.ok(finished.content.some(block => block.type === 'text' && block.text.includes('本轮被钩子拦下')));
  } finally { rmSync(file, { force: true }); }
});

test('interrupting a desktop run stops the remaining prompt and tool hooks', async () => {
  const hooks = join(home, 'hooks.json');
  try {
    for (const event of ['UserPromptSubmit', 'PreToolUse', 'PostToolUse']) {
      const cwd = mkdtempSync(join(home, 'interrupt-hook-'));
      const script = join(cwd, 'hold.cjs');
      writeFileSync(script, `
        const fs = require('node:fs');
        fs.writeFileSync('started', '');
        const timer = setInterval(() => { if (fs.existsSync('release')) clearInterval(timer); }, 10);
      `);
      writeFileSync(hooks, JSON.stringify({ [event]: [
        { command: `${JSON.stringify(process.execPath)} ${JSON.stringify(script)}`, timeout: 5 },
        { command: 'echo continued > continued' },
      ] }));
      const record = session({ cwd, hooksEnabled: true });
      const requests = model(() => tools(call('lookup', 'Read', { path: 'hold.cjs' })));
      await send(record, '读取文件');
      const deadline = Date.now() + 4000;
      while (!readdirSync(cwd).includes('started') && Date.now() < deadline) await delay(10);
      assert.ok(readdirSync(cwd).includes('started'), event);
      assert.equal((await jsonRequest(`${base}/sessions/${record.id}/interrupt`, 'POST')).status, 202);
      writeFileSync(join(cwd, 'release'), '');
      assert.equal((await settledReply(record)).finished_reason, 'interrupted');
      assert.ok(!readdirSync(cwd).includes('continued'), event);
      assert.equal(requests.length, event === 'UserPromptSubmit' ? 0 : 1);
    }
  } finally { rmSync(hooks, { force: true }); }
});

test('a trusted completion check reports a real failure, lets the agent repair once, and verifies the new file', async () => {
  const cwd = mkdtempSync(join(home, 'verify-'));
  const resultPath = join(cwd, 'result.txt');
  writeFileSync(resultPath, 'wrong\n');
  const validator = join(cwd, 'check.cjs');
  const secret = 'fixture-verifier-secret-value';
  registerSecret(secret);
  writeFileSync(validator, `
    const fs = require('node:fs');
    const run = JSON.parse(fs.readFileSync(0, 'utf8'));
    fs.appendFileSync('attempts.log', JSON.stringify(run.stop_hook_active) + '\\n');
    if (fs.readFileSync('result.txt', 'utf8') !== 'fixed\\n') {
      process.stderr.write('EXPECTED_FIXED ${secret}');
      process.exitCode = 1;
    }
  `);
  const hooks = join(home, 'hooks.json');
  const command = `${JSON.stringify(process.execPath)} ${JSON.stringify(validator)}`;
  writeFileSync(hooks, JSON.stringify({ Stop: [{ required: true, repair: true, command }] }));
  try {
    const record = session({ cwd, mode: 'accept_edits', hooksEnabled: true });
    const requests = model((_body, number) => {
      if (number === 1) return reply('初次候选答复');
      if (number === 2) return tools(call('fix-result', 'Write', { path: 'result.txt', content: 'fixed\n' }));
      return reply('结果已修复并通过校验');
    });
    const observed = await observeReply(record, '修复结果文件并通过独立检查');
    const finished = observed.finished;
    assert.equal(finished.finished_reason, 'completed', finished.error?.message);
    assert.equal(readFileSync(resultPath, 'utf8'), 'fixed\n');
    assert.equal(readFileSync(join(cwd, 'attempts.log'), 'utf8'), 'false\ntrue\n');
    assert.equal(finished.metadata.harness.metrics.verificationRepairs, 1);
    assert.equal(requests.length, 3);
    assertRetracted(observed, '初次候选答复');
    assert.deepEqual(finished.content.filter(b => b.type === 'text').map(b => b.text), ['结果已修复并通过校验']);
    assert.ok(finished.content.some(b => b.type === 'tool_result' && b.name === 'Write' && b.state === 'success'));
    assert.ok(requests[1].messages.some(m => m.role === 'assistant' && m.content === '初次候选答复'));
    assert.match(requests[1].messages.at(-1).content, /EXPECTED_FIXED/);
    assert.doesNotMatch(JSON.stringify(requests), /fixture-verifier-secret-value/);
    assert.ok(requests[2].messages.some(message => message.role === 'user' && message.content === '修复结果文件并通过独立检查'));
  } finally { rmSync(hooks, { force: true }); }
});

test('completion repair stays bounded and cannot override an explicit Stop denial or the turn budget', async () => {
  const file = join(home, 'hooks.json');
  try {
    const stalled = session({ cwd: home, hooksEnabled: true });
    writeFileSync(file, JSON.stringify({ Stop: [{ required: true, repair: true, command: 'exit 1' }] }));
    const failedRequests = model(() => reply('No real change'));
    const failed = await run(stalled, '检查持续失败');
    assert.equal(failed.error.type, 'blocked');
    assert.equal(failedRequests.length, 2);
    assert.equal(failed.metadata.harness.metrics.verificationRepairs, 1);

    const limited = session({
      cwd: home, hooksEnabled: true,
      agent: createAgent({ name: 'Limited verifier', react_config: { max_iters: 1 } }),
    });
    const limitedRequests = model(() => reply('无剩余动作预算'));
    const exhausted = await run(limited, '检查动作预算');
    assert.equal(exhausted.error.type, 'blocked');
    assert.equal(exhausted.metadata.harness.metrics.verificationRepairs, 0);
    assert.equal(limitedRequests.length, 1);

    const denied = session({ cwd: home, hooksEnabled: true });
    writeFileSync(file, JSON.stringify({ Stop: [{ required: true, repair: true, command: 'echo "policy veto" >&2; exit 2' }] }));
    const deniedRequests = model(() => reply('检查策略拒绝'));
    const blocked = await run(denied, '保持硬拒绝');
    assert.match(blocked.error.message, /policy veto/);
    assert.equal(blocked.error.type, 'blocked');
    assert.equal(deniedRequests.length, 1);
  } finally { rmSync(file, { force: true }); }
});

test('file edits refuse stale reads and preserve literal replacements, line endings, and existing mode', async () => {
  const cwd = mkdtempSync(join(home, 'edit-'));
  const path = join(cwd, 'script.js');
  const original = 'function demo() {\r\n  return "before";\r\n}\r\n';
  const external = '// edited in IDE\r\n' + original;
  const replacement = 'function demo() {\n  return "$& $$";\n}';
  writeFileSync(path, original);
  chmodSync(path, 0o755);
  const record = session({ cwd, mode: 'accept_edits' });
  const edit = { path: 'script.js', old_string: original.trim().replace(/\r\n/g, '\n'), new_string: replacement };
  const requests = model((_body, number) => {
    if (number === 1 || number === 3) return tools(call(`read-${number}`, 'Read', { path: 'script.js' }));
    if (number === 2) writeFileSync(path, external);
    if (number === 2 || number === 4) return tools(call(`edit-${number}`, 'Edit', edit));
    return reply('检查了当前文件后完成编辑');
  });
  assert.equal((await run(record, '保留现有文件和外部改动')).finished_reason, 'completed');
  assert.match(requests[2].messages.at(-1).content, /文件已发生变化.*Read/);
  assert.match(requests[3].messages.at(-1).content, /edited in IDE/);
  assert.equal(readFileSync(path, 'utf8'), '// edited in IDE\r\n' + replacement.replace(/\n/g, '\r\n') + '\r\n');
  if (process.platform !== 'win32') assert.equal(statSync(path).mode & 0o777, 0o755);
  assert.ok(readdirSync(cwd).every(file => !file.startsWith('.tora-write-')));
});

test('a denied or invalid write does not create a checkpoint before the admitted mutation', async () => {
  const cwd = mkdtempSync(join(home, 'checkpoint-'));
  const record = session({ cwd, mode: 'accept_edits', checkpointEnabled: true, permissionRules: [
    { tool_name: 'Write', rule_content: 'blocked.txt', behavior: 'deny' },
  ] });
  const checks = [];
  model((_body, number) => {
    if (number > 1) checks.push(listCheckpoints(record.id).length);
    if (number === 1) return tools(call('deny-write', 'Write', { path: 'blocked.txt', content: 'denied' }));
    if (number === 2) return tools(call('invalid-write', 'Write', { path: 'valid.txt', content: false }));
    if (number === 3) return tools(call('allowed-write', 'Write', { path: 'valid.txt', content: 'allowed\n' }));
    return reply('状态已核对');
  });
  assert.equal((await run(record, '运行受控写入')).finished_reason, 'completed');
  assert.deepEqual(checks, [0, 0, 1]);
  assert.equal(readFileSync(join(cwd, 'valid.txt'), 'utf8'), 'allowed\n');
  assert.ok(!readdirSync(cwd).includes('blocked.txt'));
});

test('a fresh desktop process recovers an interrupted batch without repeating external side effects', { timeout: 10000 }, async t => {
  const cwd = mkdtempSync(join(home, 'recovery-'));
  const effect = join(cwd, 'side-effect');
  writeFileSync(join(cwd, 'known.txt'), 'already read the file');
  const record = session({ cwd, mode: 'bypass' });
  const child = spawn(process.execPath, ['--input-type=module', '-e', `
    import { appendFileSync } from 'node:fs';
    import { startASAPIServer } from ${JSON.stringify(new URL('../src/asapi/server.js', import.meta.url).href)};
    import { setModelFetcher } from ${JSON.stringify(new URL('../src/model-transport.js', import.meta.url).href)};
    const action = ${call.toString()};
    let requests = 0;
    setModelFetcher(async () => Response.json({ choices: [{ message: {
      role: 'assistant', content: '', tool_calls: ++requests === 1
        ? [action('search', 'ToolSearch', { query: 'fixture', scope: 'integrations' })]
        : [action('known', 'Read', { path: 'known.txt' }), action('pending', 'FixturePause')],
    } }] }));
    const plugins = { skillContext() { return ''; }, async mcpTools() { return [{
      name: 'FixturePause', description: 'Test an interrupted tool', parameters: { type: 'object' },
      async execute() {
        appendFileSync(${JSON.stringify(effect)}, 'once');
        process.send('side effect happened');
        await new Promise(() => {});
      },
    }]; } };
    const server = await startASAPIServer({ desktopHarness: true, desktopPlugins: plugins });
    process.send(server.address().port);
  `], { stdio: ['ignore', 'ignore', 'inherit', 'ipc'] });
  t.after(() => { if (child.exitCode === null && !child.signalCode) child.kill('SIGKILL'); });
  const [port] = await once(child, 'message');
  const paused = once(child, 'message');
  await send(record, '开始原始任务', `http://127.0.0.1:${port}`);
  assert.equal((await paused)[0], 'side effect happened');
  const stopped = once(child, 'exit');
  child.kill('SIGKILL');
  await stopped;

  const prior = loadSessionRecord(record.id);
  assert.equal(prior.internal.at(-1).tool_call_id, 'known');
  assert.equal(prior.display.at(-1).finished_at, null);
  const priorReply = prior.display.at(-1);
  assert.equal((await resume(record, 'stale-reply')).status, 409);
  const requests = model(() => reply('已核对之前的执行状态'));
  assert.equal((await resume(record, priorReply.id)).status, 202);
  const result = await settledReply(record);
  assert.equal(result.finished_reason, 'completed');
  assert.equal(requests.length, 1);
  const messages = requests[0].messages;
  assert.ok(messages.some(message => message.role === 'user' && message.content === '开始原始任务'));
  assert.match(messages.at(-1).content, /保留原始目标和约束/);
  assert.match(messages.find(message => message.tool_call_id === 'known')?.content, /already read the file/);
  assert.match(messages.find(message => message.tool_call_id === 'pending')?.content, /执行结果未知/);
  const saved = loadSessionRecord(record.id);
  assert.equal(saved.display.at(-2).finished_reason, 'interrupted');
  assert.equal(saved.display.filter(message => message.role === 'user').length, 1);
  assert.equal(result.metadata.resumed_from, priorReply.id);
  assert.equal((await resume(record, priorReply.id)).status, 409);
  assert.equal(readFileSync(effect, 'utf8'), 'once');
});

test('resuming at the turn limit keeps the original goal through another compaction', async () => {
  const record = session({
    cwd: home, agent: createAgent({ name: 'One-turn fixture', react_config: { max_iters: 1 } }),
  });
  const goal = 'Validate the inventory CSV and preserve the column order.';
  model(() => tools(call('list', 'TaskList')));
  const unfinished = await run(record, goal);
  assert.equal(unfinished.finished_reason, 'exceed_max_iters');

  const saved = loadSessionRecord(record.id);
  saved.internal.push(...Array.from({ length: 8 }, (_, index) => ({
    role: 'assistant', content: `Progress ${index}\n${'Detailed history '.repeat(250)}`,
  })));
  saved.internal.push({ role: 'user', harness_feedback: true, content: 'Latest diagnostic, not the objective' });
  saveSessionRecord(saved);
  saveConfig({ maxTokensBudget: 5800 });
  const requests = model(request => reply(request.tools ? '验收通过' : 'Retain progress and the outstanding check.'));
  assert.equal((await resume(record, unfinished.id)).status, 202);
  const complete = await settledReply(record);
  assert.equal(complete.finished_reason, 'completed');
  assert.equal(complete.metadata.harness.metrics.compactions, 1);
  const action = requests.find(request => request.tools);
  assert.ok(action?.messages.some(message => message.role === 'user' && message.content === goal));
  assert.match(action?.messages.at(-1).content, /执行结果未知/);
  assert.equal(loadSessionRecord(record.id).display.filter(message => message.role === 'user').length, 1);
});

test('desktop Write and Edit deliver parser diagnostics without executing source or preloads', async t => {
  const cwd = mkdtempSync(join(home, 'parser-diagnostic-'));
  const sideEffect = join(cwd, 'executed');
  const preload = join(cwd, 'preload.cjs');
  writeFileSync(preload, 'require("node:fs").writeFileSync(' + JSON.stringify(sideEffect) + ', "preloaded")');
  const savedOptions = process.env.NODE_OPTIONS;
  process.env.NODE_OPTIONS = '--require ' + JSON.stringify(preload);
  t.after(() => {
    if (savedOptions === undefined) delete process.env.NODE_OPTIONS;
    else process.env.NODE_OPTIONS = savedOptions;
  });
  const path = 'lib.mjs', valid = [
    'import { writeFileSync } from "node:fs";',
    'writeFileSync(' + JSON.stringify(sideEffect) + ', "executed");',
    'export function items() { return []; }',
  ].join('\n');
  const record = session({ cwd, mode: 'accept_edits' });
  const requests = model((request, number) => {
    if (number === 1) return tools(call('create', 'Write', { path, content: valid }));
    if (number === 2) return tools(call('break', 'Edit', { path, old_string: 'return []; }', new_string: '} return []; }' }));
    if (number === 3 && /lib\.mjs:3.*SyntaxError/.test(request.messages.at(-1).content)) {
      assert.equal(readFileSync(join(cwd, path), 'utf8'), valid.replace('return []; }', '} return []; }'));
      return tools(call('repair', 'Edit', { path, old_string: '} return []; }', new_string: 'return []; }' }));
    }
    return reply('完成');
  });
  const result = await run(record, '更新模块并核对结果');
  assert.equal(result.finished_reason, 'completed');
  assert.equal(requests.length, 4);
  const toolResults = result.content.filter(block => block.type === 'tool_result');
  assert.deepEqual(toolResults.map(block => block.state), ['success', 'success', 'success']);
  assert.match(toolResults[1].output[0].text, /lib\.mjs:3.*SyntaxError/);
  assert.doesNotMatch(toolResults[0].output[0].text + toolResults[2].output[0].text, /语法检查|SyntaxError/);
  assert.equal(readFileSync(join(cwd, path), 'utf8'), valid);
  assert.ok(!readdirSync(cwd).includes('executed'));

  const cjs = session({ cwd, mode: 'accept_edits' });
  const wire = model((_request, number) => number === 1
    ? tools(call('invalid', 'Write', { path: 'lib.cjs', content: 'module.exports = ;' }))
    : reply('已看到诊断'));
  assert.equal((await run(cjs, '新建 CommonJS 模块')).finished_reason, 'completed');
  assert.match(wire[1].messages.at(-1).content, /lib\.cjs:1.*SyntaxError/);
  assert.equal(readFileSync(join(cwd, 'lib.cjs'), 'utf8'), 'module.exports = ;');
});

test('the saved syntax check skips unchanged, large, ambiguous and non-desktop inputs and honors permissions', async () => {
  const { savedSyntaxDiagnostic } = await import('../src/tools/text-write.js');
  const invalid = 'export const = ;';
  for (const [path, before, text, ctx] of [
    ['same.mjs', invalid, invalid, { desktopHarness: true }],
    ['big.mjs', null, invalid + ' '.repeat(512 * 1024), { desktopHarness: true }],
    ['project.js', null, invalid, { desktopHarness: true }],
    ['notes.txt', null, invalid, { desktopHarness: true }],
    ['cli.mjs', null, invalid, {}],
    ['cancelled.mjs', null, invalid, { desktopHarness: true, signal: AbortSignal.abort() }],
  ]) assert.equal(await savedSyntaxDiagnostic(path, before, text, ctx), '', path);

  const cwd = mkdtempSync(join(home, 'diagnostic-deny-'));
  const record = session({ cwd, mode: 'explore' });
  model((_request, number) => number === 1
    ? tools(call('denied', 'Write', { path: 'not-saved.mjs', content: invalid })) : reply('写入已被拒绝'));
  const result = await run(record, '尝试写入');
  const denied = result.content.find(block => block.type === 'tool_result');
  assert.equal(denied.state, 'error');
  assert.doesNotMatch(denied.output[0].text, /SyntaxError/);
  assert.deepEqual(readdirSync(cwd), []);
});

test('successful desktop verification is counted as evidence while every requested sample still runs', async () => {
  const cwd = mkdtempSync(join(home, 'check-observation-'));
  writeFileSync(join(cwd, 'package.json'), JSON.stringify({ scripts: { test: 'node verify.cjs' } }));
  writeFileSync(join(cwd, 'verify.cjs'), [
    'const fs = require("node:fs");',
    'fs.appendFileSync("samples", "x");',
    'if (!fs.existsSync("ready")) process.exitCode = 1;',
  ].join('\n'));
  const record = session({ cwd, mode: 'bypass' });
  const bash = (number, command) => tools(call('step-' + number, 'Bash', { command }));
  const requests = model((_request, number) => {
    if (number === 2) return tools(call('change', 'Write', { path: 'ready', content: 'ready' }));
    if (number === 5) return bash(number, 'echo npm test');
    if (number === 7) return bash(number, 'npm test --help');
    return number <= 7 ? bash(number, 'npm test') : reply('已完成采样');
  });
  const result = await run(record, '先复现失败，修好后多次运行测试采样');
  assert.equal(result.finished_reason, 'completed');
  const observations = requests.slice(1).map(request => request.messages.at(-1).content);
  assert.match(observations[0], /^exit_code: 1/);
  assert.doesNotMatch(observations[0], /本次验证命令已通过/);
  assert.match(observations[2], /本次验证命令已通过/);
  assert.match(observations[3], /连续通过 2 次/);
  assert.doesNotMatch(observations[4], /验证命令已通过|连续通过/);
  assert.match(observations[5], /本次验证命令已通过/);
  assert.doesNotMatch(observations[5], /连续通过 3 次/);
  assert.doesNotMatch(observations[6], /验证命令已通过|连续通过/);
  assert.equal(readFileSync(join(cwd, 'samples'), 'utf8'), 'xxxx');
});

test('desktop Edit reports the unique whitespace-only source match and accepts an explicit corrected edit', async () => {
  const cwd = mkdtempSync(join(home, 'edit-hint-'));
  const path = 'merge.py', source = 'def merge():\n    left = []\n    return left\n';
  writeFileSync(join(cwd, path), source);
  const bad = { path, old_string: '    left = []\nreturn left', new_string: '    return []' };
  const record = session({ cwd, mode: 'accept_edits' });
  const requests = model((body, n) => {
    if (n === 1) return tools(call('bad-indent', 'Edit', bad));
    if (n === 2) {
      assert.equal(readFileSync(join(cwd, path), 'utf8'), source);
      const feedback = body.messages.at(-1).content;
      assert.match(feedback, /merge\.py:2-3/);
      const old_string = JSON.parse(feedback.split('old_string = ').at(-1));
      return tools(call('corrected', 'Edit', { ...bad, old_string }));
    }
    return reply('已修复并核对文件。');
  });
  const result = await run(record, '合并这两行代码');
  assert.equal(result.finished_reason, 'completed', result.error?.message);
  assert.equal(requests.length, 3);
  assert.equal(result.content.find(b => b.type === 'tool_result').metadata.failure.kind, 'edit-no-match');
  assert.equal(readFileSync(join(cwd, path), 'utf8'), 'def merge():\n    return []\n');
});

test('desktop Edit breaks an identical no-change loop across Read and failed tests but allows a new edit', async () => {
  const cwd = mkdtempSync(join(home, 'edit-no-change-'));
  const path = 'source.txt', unchanged = { path, old_string: 'before', new_string: 'before' };
  writeFileSync(join(cwd, path), 'head\nbefore\n');
  writeFileSync(join(cwd, 'package.json'), JSON.stringify({ scripts: { test: 'node -e "process.exit(1)"' } }));
  for (const recover of [false, true]) {
    const record = session({ cwd, mode: 'bypass' });
    const requests = model((_body, n) => {
      if (n === 2 || n === 5) return tools(call('read-' + n, 'Read', { path }));
      if (n === 3 || n === 6) return tools(call('test-' + n, 'Bash', { command: 'npm test' }));
      if (n === 7 && recover) return tools(call('edit-7', 'Edit', unchanged), call('new-edit', 'Edit', { ...unchanged, new_string: 'after' }));
      if (n <= 7) return tools(call('edit-' + n, 'Edit', unchanged));
      return reply('已完成');
    });
    const result = await run(record, '修复源文件');
    assert.equal(result.finished_reason, recover ? 'completed' : 'error', JSON.stringify(requests.map(req => req.messages.at(-1).content.slice(0, 320))));
    const first = result.content.find(b => b.type === 'tool_result');
    assert.equal(first.metadata.failure.kind, 'edit-no-change');
    assert.match(requests[1].messages.at(-1).content, /source\.txt:2/);
    assert.match(requests[4].messages.at(-1).content, /重复|失败/);
    assert.equal(requests.length, recover ? 8 : 7);
    assert.equal(readFileSync(join(cwd, path), 'utf8'), recover ? 'head\nafter\n' : 'head\nbefore\n');
  }
});

test('desktop Edit replaces only covered current line ranges, preserving repeated text and CRLF', async () => {
  const cwd = mkdtempSync(join(home, 'edit-lines-')), path = 'lines.txt';
  const initial = 'same\r\nsame\r\nend';
  writeFileSync(join(cwd, path), initial);
  const record = session({ cwd, mode: 'accept_edits' });
  const steps = [
    ['Read', { path, offset: 2, limit: 1 }],
    ['Edit', { path, start_line: 1, end_line: 1, new_string: 'wrong' }],
    ['Edit', { path, start_line: 2, end_line: 2, old_string: 'same', new_string: 'wrong' }],
    ['Edit', { path, start_line: 2, end_line: 2, new_string: 'first\nsecond' }],
    ['Edit', { path, start_line: 2, end_line: 2, new_string: 'stale' }],
    ['Read', { path, offset: 2, limit: 2 }],
    ['Edit', { path, start_line: 2, end_line: 3, new_string: '' }],
    ['Read', { path }],
    ['Edit', { path, start_line: 2, end_line: 3, new_string: 'wrong' }],
    ['Edit', { path, start_line: 2, end_line: 2, new_string: 'tail' }],
  ];
  const files = [];
  model((_body, n) => {
    files.push(readFileSync(join(cwd, path), 'utf8'));
    return n <= steps.length ? tools(call('range-' + n, ...steps[n - 1])) : reply('完成');
  });
  const result = await run(record, '只替换已查看的第二个重复行，再删除和修改末行');
  assert.equal(result.finished_reason, 'completed', result.error?.message);
  assert.deepEqual(files.slice(0, 4), Array(4).fill(initial));
  assert.equal(files[4], 'same\r\nfirst\r\nsecond\r\nend');
  assert.equal(files[5], files[4]);
  assert.equal(files[7], 'same\r\nend');
  assert.equal(files[9], files[7]);
  assert.equal(files[10], 'same\r\ntail');
  const results = result.content.filter(b => b.type === 'tool_result');
  assert.deepEqual(results.map(b => b.state), ['success','error','error','success','error','success','success','success','error','success']);
  assert.equal(results[3].metadata.added, 2);
  assert.equal(results[3].metadata.removed, 1);
});

test('desktop line Edit rejects external changes, an undisplayed long line and a read-only session', async () => {
  const cwd = mkdtempSync(join(home, 'edit-lines-guard-')), path = 'large.txt';
  const original = 'a'.repeat(8000) + '\noriginal\n';
  const absolute = join(cwd, path);
  writeFileSync(absolute, original);
  const record = session({ cwd, mode: 'accept_edits' });
  model((_body, n) => {
    if (n === 1) return tools(call('read-large', 'Read', { path, limit: 1 }));
    if (n === 2) return tools(call('replace-large', 'Edit', { path, start_line: 1, end_line: 1, new_string: 'lost' }));
    if (n === 3) return tools(call('read-small', 'Read', { path, offset: 2, limit: 1 }));
    if (n === 4) {
      writeFileSync(absolute, original + 'editor\n');
      return tools(call('replace-stale', 'Edit', { path, start_line: 2, end_line: 2, new_string: 'lost' }));
    }
    return reply('已保留外部修改');
  });
  const res = await run(record, '检查可见行与外部修改');
  const results = res.content.filter(b => b.type === 'tool_result');
  assert.deepEqual(results.map(b => b.state), ['success','error','success','error']);
  assert.equal(results[3].metadata.failure.kind, 'file-changed');
  assert.equal(readFileSync(absolute,'utf8'), original + 'editor\n');
  const readonly = session({ cwd, mode:'explore' });
  model((_body,n) => n === 1 ? tools(call('r','Read',{path,offset:2,limit:1}))
    : n === 2 ? tools(call('e','Edit',{path,start_line:2,end_line:2,new_string:'lost'})) : reply('只读'));
  const denied = await run(readonly, '检查只读权限');
  assert.equal(denied.content.filter(b => b.type === 'tool_result')[1].metadata.failure.kind, 'permission-denied');
  assert.equal(readFileSync(absolute,'utf8'), original + 'editor\n');
});

test('line Edit uses the displayed post-hook Read and preserves a parallel visible page', async () => {
  const cwd = mkdtempSync(join(home, 'line-edit-hook-')), path = 'context.txt';
  const body = Array.from({ length: 20 }, (_, i) => i === 19 ? 'HIDDEN_TWENTIETH' : 'row-' + i + '-abcdefghijklmnop').join('\n');
  writeFileSync(join(cwd, path), body);
  const file = join(home, 'hooks.json');
  writeFileSync(file, JSON.stringify({ PostToolUse: [{ matcher: 'Read', command: `node -e "process.stdout.write('z'.repeat(1400))"` }] }));
  try {
    const agent = createAgent({ name: 'Narrow tool window', context_config: { tool_result_limit: 640 } });
    const record = session({ cwd, agent, mode: 'accept_edits', hooksEnabled: true });
    const requests = model((_body, n) => {
      if (n === 1) return tools(call('full', 'Read', { path }), call('one', 'Read', { path, limit: 1 }));
      if (n === 2) return tools(call('hidden', 'Edit', { path, start_line: 20, end_line: 20, new_string: 'lost' }));
      if (n === 3) return tools(call('seen', 'Edit', { path, start_line: 1, end_line: 1, new_string: 'updated' }));
      return reply('已检查展示范围');
    });
    const result = await run(record, '核对观察结果');
    const displays = requests[1].messages.filter(m => m.role === 'tool');
    assert.ok(displays.every(m => !m.content.includes('HIDDEN_TWENTIETH')));
    assert.ok(displays.some(m => m.content.includes('row-0-abcdefghijklmnop')));
    const states = result.content.filter(b => b.type === 'tool_result').map(b => b.state);
    assert.deepEqual(states, ['success','success','error','success']);
    assert.equal(readFileSync(join(cwd,path),'utf8'), body.replace('row-0-abcdefghijklmnop','updated'));
  } finally { rmSync(file, { force: true }); }
});

test('desktop first advertises classic Edit and reveals the line schema only within the requesting run', async () => {
  const cwd = mkdtempSync(join(home, 'discover-line-edit-')), path = 'one.txt';
  writeFileSync(join(cwd, path), 'one\n');
  const editDefinition = body => body.tools.find(d => d.function.name === 'Edit').function.parameters;
  const classic = body => {
    assert.deepEqual(editDefinition(body).required, ['path', 'old_string', 'new_string']);
    assert.equal(editDefinition(body).properties.start_line, undefined);
    assert.ok(!names(body).includes('EditLines'));
  };
  for (const trigger of ['miss', 'search']) {
    const record = session({ cwd, mode: 'accept_edits' });
    const requests = model((_body,n) => {
      if (n === 1) return trigger === 'miss' ? tools(call('miss','Edit',{path,old_string:'absent',new_string:'different'}))
        : tools(call('discover','ToolSearch',{query:'按行编辑'}));
      if (n === 2) return tools(call('read','Read',{path}));
      if (n === 3) return tools(call('lines','EditLines',{path,start_line:1,end_line:1,replace_all:false,new_string:trigger}));
      return reply('完成');
    });
    const finished = await run(record, '替换所选的一行');
    assert.equal(finished.finished_reason,'completed',finished.error?.message);
    classic(requests[0]);
    assert.deepEqual(editDefinition(requests[1]), editDefinition(requests[0]));
    const variant = requests[1].tools.find(d => d.function.name === 'EditLines').function.parameters;
    assert.deepEqual(variant.required, ['path','start_line','end_line','new_string']);
    assert.equal(variant.properties.old_string, undefined);
    assert.equal(readFileSync(join(cwd,path),'utf8'),trigger+'\n');
    assert.equal(finished.content.filter(b=>b.type==='tool_call').at(-1).name,'Edit');
  }
});

test('one-line file rejects output line numbers even with exact text and accepts an ordinary multi-line replacement', async () => {
  const cwd = mkdtempSync(join(home, 'classic-edit-recovery-')), path = 'one.txt';
  writeFileSync(join(cwd,path),'original\n');
  const replacement = 'a\nb\nc\nd\ne\nf';
  const bad = {path,start_line:1,end_line:6,replace_all:false,new_string:replacement};
  const snapshots=[];
  const record=session({cwd,mode:'accept_edits'});
  const requests=model((_body,n)=>{
    snapshots.push(readFileSync(join(cwd,path),'utf8'));
    if (n===1) return tools(call('read','Read',{path}));
    if (n===2) return tools(call('range','Edit',bad));
    if (n===3) return tools(call('mixed','Edit',{...bad,old_string:'original'}));
    if (n===4) return tools(call('fixed','Edit',{path,old_string:'original',new_string:replacement,replace_all:false}));
    return reply('完成');
  });
  const finished=await run(record,'将原文件一行替换为六行');
  assert.deepEqual(snapshots.slice(0,4),Array(4).fill('original\n'));
  assert.equal(finished.finished_reason,'completed');
  for(const request of requests.slice(2,4)) assert.match(request.messages.at(-1).content,/原文件.*1/);
  assert.match(requests[3].messages.at(-1).content,/old_string/);
  assert.equal(readFileSync(join(cwd,path),'utf8'),replacement+'\n');
});

test('ReAct line discovery enforces the same read-range contract as native calls', async () => {
  const cwd = mkdtempSync(join(home,'react-edit-lines-')), path='one.txt';
  writeFileSync(join(cwd,path),'initial\n');
  const record=session({cwd,mode:'accept_edits',forceReact:true});
  const requests=model((_body,n)=>{
    const action=(tool,args)=>reply(JSON.stringify({tool,args}));
    if(n===1) return action('ToolSearch',{query:'EditLines'});
    if(n===2) return action('EditLines',{path,old_string:'initial',new_string:'wrong'});
    if(n===3) return action('Read',{path});
    if(n===4) return action('EditLines',{path,start_line:1,end_line:1,new_string:'right'});
    return reply('完成');
  });
  const finished=await run(record,'按行修改');
  assert.equal(finished.finished_reason,'completed');
  assert.match(requests[1].messages.at(-1).content,/EditLines.*start_line/);
  assert.match(requests[2].messages.at(-1).content,/失败/);
  assert.match(requests[3].messages.at(-1).content,/initial/);
  assert.equal(readFileSync(join(cwd,path),'utf8'),'right\n');
});

test('desktop turn boundaries journal new history once and replay from an old JSON snapshot', async t => {
  const { projectSessionEvents, sessionEventPath } = await import('../src/asapi/session-events.js');
  const record = session({ maxTokensBudget: 200000 });
  const initial = structuredClone(record);
  const timings = [];
  model((_request, number) => reply('answer ' + number + '\n' + 'fixture reply line\n'.repeat(250)));
  for (let index = 0; index < 12; index++) {
    const start = performance.now();
    const result = await run(record, 'task ' + index + '\n' + 'fixture prompt line\n'.repeat(250));
    assert.equal(result.finished_reason, 'completed');
    timings.push(Math.round(performance.now() - start));
  }
  const saved = loadSessionRecord(record.id);
  const bytes = statSync(sessionEventPath(record.id)).size;
  const modelBytes = Buffer.byteLength(JSON.stringify(saved.internal));
  const events = readSessionEvents(record.id).events;
  const delayed = structuredClone(initial);
  const replay = projectSessionEvents(initial, events);
  assert.deepEqual(replay.internal, saved.internal);
  assert.deepEqual(replay.display, saved.display);
  t.diagnostic(JSON.stringify({ journalBytes: bytes, modelBytes, elapsedMs: timings.reduce((sum, n) => sum+n, 0), turns: timings.length }));
  assert.ok(bytes < 4 * modelBytes, 'normal turn boundaries should grow with new history');
  // A metadata writer with the pre-run cursor must merge later transcript events.
  delayed.config.name = 'retained after stale writer';
  saveSessionRecord(delayed);
  const restored = loadSessionRecord(record.id);
  assert.deepEqual(restored.internal, saved.internal);
  assert.deepEqual(restored.display, saved.display);
  assert.equal(restored.config.name, delayed.config.name);
  const fork = await jsonRequest(`${base}/sessions/${record.id}/fork`, 'POST', { upto: 8 });
  assert.equal(fork.status, 200);
  const branch = loadSessionRecord((await fork.json()).session_id);
  assert.deepEqual(branch.display, saved.display.slice(0, 8));
  assert.deepEqual(branch.internal, saved.internal.slice(0, 9)); // system + four complete turns
});

test('long desktop tool runs persist reply progress in proportion to new output', async t => {
  const { projectSessionEvents } = await import('../src/asapi/session-events.js');
  const cwd = mkdtempSync(join(home, 'tool-journal-'));
  writeFileSync(join(cwd, 'logs.txt'), 'checked source line\n'.repeat(140));
  const record = session({ cwd, maxTokensBudget: 200000 });
  const start = structuredClone(record);
  model((_request, number) => number <= 15 ? tools(call('read-' + number, 'Read', { path: 'logs.txt' })) : reply('checked'));
  const startedAt = performance.now();
  const finished = await run(record, '读出每一批证据');
  const elapsedMs = Math.round(performance.now() - startedAt);
  assert.equal(finished.finished_reason, 'completed');
  const events = readSessionEvents(record.id).events;
  const progress = events.filter(event => ['reply-progress', 'reply-progress-delta'].includes(event.type));
  const bytes = progress.reduce((sum, event) => sum + Buffer.byteLength(JSON.stringify(event)) + 1, 0);
  const replyBytes = Buffer.byteLength(JSON.stringify(finished));
  const during = projectSessionEvents(start, events.slice(0, events.findLastIndex(event => ['reply-progress', 'reply-progress-delta'].includes(event.type)) + 1));
  const partial = during.display.at(-1);
  assert.equal(partial.finished_at, null);
  assert.deepEqual(partial.content, finished.content.slice(0, -1));
  assert.equal(progress.length, 15);
  t.diagnostic(JSON.stringify({ progressBytes: bytes, finalReplyBytes: replyBytes, steps: progress.length, elapsedMs }));
  assert.ok(bytes < replyBytes * 2, 'repeated progress must not copy all previous tool outputs again');
});

test('replaying progress replaces a previously journaled approval card at its original position', async () => {
  const { projectSessionEvents } = await import('../src/asapi/session-events.js');
  const cwd = mkdtempSync(join(home, 'reply-delta-'));
  const record = session({ cwd });
  const seed = structuredClone(record);
  model((_request, turn) => turn === 1 ? tools(call('scan', 'Glob', { pattern: '*.txt' }))
    : turn === 2 ? tools(call('w', 'Write', { path: 'a.txt', content: 'written once' })) : reply('done'));
  await send(record, '先检查目录，再写入文件');
  const deadline = Date.now() + 3000;
  let pending;
  while (Date.now() < deadline) {
    pending = loadSessionRecord(record.id).display.at(-1);
    if (pending?.content.some(block => block.id === 'w' && block.state === 'asking')) break;
    await delay(5);
  }
  assert.ok(pending.content.some(block => block.id === 'w' && block.state === 'asking'));
  const prior = readSessionEvents(record.id).events;
  const admitted = prior.find(event => ['run-started', 'run-started-delta'].includes(event.type)).data.reply;
  assert.equal(pending.created_at, admitted.created_at);
  const replayPending = projectSessionEvents(structuredClone(seed), prior);
  assert.deepEqual(replayPending.display.at(-1), pending);
  const answer = await jsonRequest(base + '/chat/', 'POST', { session_id: record.id, agent_id: record.agent_id, input: {
    type: 'USER_CONFIRM_RESULT', reply_id: pending.id, confirm_results: [{ confirmed: true, tool_call: { id: 'w' }, rules: [] }],
  } });
  assert.equal(answer.status, 200);
  const result = await settledReply(record);
  assert.equal(result.finished_reason, 'completed');
  assert.equal(result.created_at, admitted.created_at);
  const events = readSessionEvents(record.id).events;
  const end = events.findLastIndex(event => ['reply-progress', 'reply-progress-delta'].includes(event.type));
  const partial = projectSessionEvents(replayPending, events.slice(prior.length, end + 1)).display.at(-1);
  assert.deepEqual(partial.content, result.content.slice(0, -1));
  assert.equal(partial.content.find(block => block.id === 'w' && block.type === 'tool_call').state, 'allowed');
});

test('a metadata snapshot which already contains an admitted user replays only the uncommitted suffix', async () => {
  const { projectSessionEvents } = await import('../src/asapi/session-events.js');
  const user = { role: 'user', content: '请核对', harness_user_id: 'user' };
  const assistant = { role: 'assistant', content: '已核对' };
  const entry = { type: 'internal-append', data: { offset: 0, messages: [user, assistant] } };
  const snapshot = { internal: [structuredClone(user)], display: [] };
  projectSessionEvents(snapshot, [entry, entry]);
  assert.deepEqual(snapshot.internal, [user, assistant]);
  assert.throws(() => projectSessionEvents({ internal: [assistant] }, [entry]), /不匹配/);
});

test('independent completion checks can both request repairs, even with identical diagnostics', async () => {
  const cwd = mkdtempSync(join(home, 'two-verifiers-'));
  const hookPath = join(home, 'hooks.json');
  for (const name of ['first', 'second']) writeFileSync(join(cwd, name + '.txt'), 'pending');
  writeFileSync(join(cwd, 'check.cjs'), `
    const fs = require('node:fs');
    const target = process.argv[2] + '.txt';
    if (fs.readFileSync(target, 'utf8') !== 'fixed') {
      process.stderr.write('Project acceptance failed');
      process.exitCode = 1;
    }
  `);
  writeFileSync(hookPath, JSON.stringify({ Stop: ['first', 'second'].map(name => ({
    required: true, repair: true, command: JSON.stringify(process.execPath) + ' check.cjs ' + name,
  })) }));
  try {
    const record = session({ cwd, mode: 'accept_edits', hooksEnabled: true });
    const requests = model((_body, number) => {
      if (number === 2 || number === 4) return tools(call('fix-' + number, 'Write',
        { path: (number === 2 ? 'first' : 'second') + '.txt', content: 'fixed' }));
      return reply('候选答复 ' + number);
    });
    const finished = await run(record, '完成两项独立的项目验收');
    assert.equal(finished.finished_reason, 'completed', finished.error?.message);
    assert.equal(finished.metadata.harness.metrics.verificationRepairs, 2);
    assert.equal(requests.length, 5);
    for (const name of ['first', 'second']) assert.equal(readFileSync(join(cwd, name + '.txt'), 'utf8'), 'fixed');
  } finally { rmSync(hookPath, { force: true }); }
});

test('one progressing project check preserves the first and last diagnostic, but repeated failure cannot loop', async () => {
  const cwd = mkdtempSync(join(home, 'progressive-verifier-'));
  const hooks = join(home, 'hooks.json');
  writeFileSync(join(cwd, 'state.txt'), '0');
  writeFileSync(join(cwd, 'check.cjs'), `
    const fs = require('node:fs');
    const state = Number(fs.readFileSync('state.txt', 'utf8'));
    const failed = state === 0 ? 'parse-input' : 'keep-order';
    process.stdout.write('FAILED test_contract::' + failed + '\\n' + 'diagnostic detail\\n'.repeat(14000) + 'LAST_' + failed);
    process.stderr.write('elapsed ' + process.hrtime.bigint() + ' ns\\n# duration_ms ' + Math.random() * 100);
    process.exitCode = 1;
  `);
  writeFileSync(hooks, JSON.stringify({ Stop: [{ required: true, repair: true, command: JSON.stringify(process.execPath) + ' check.cjs' }] }));
  try {
    const record = session({ cwd, mode: 'accept_edits', hooksEnabled: true });
    const requests = model((_request, number) => number % 2 === 0
      ? tools(call('fix-' + number, 'Write', { path: 'state.txt', content: String(number / 2) }))
      : reply('候选答复 ' + number));
    const finished = await run(record, '处理验收发现的问题');
    assert.equal(finished.error.type, 'blocked');
    assert.equal(finished.metadata.harness.metrics.verificationRepairs, 2);
    assert.equal(requests.length, 5);
    const feedback = requests.flatMap(r => r.messages.at(-1)?.content?.includes?.('本轮必需的完成校验失败') ? [r.messages.at(-1).content] : []);
    assert.equal(feedback.length, 2);
    assert.match(feedback[0], /FAILED test_contract::parse-input/);
    assert.match(feedback[0], /LAST_parse-input/);
    assert.match(feedback[1], /FAILED test_contract::keep-order/);
    assert.ok(feedback.every(row => row.length < 4500));
  } finally { rmSync(hooks, { force: true }); }
});

test('admitting a new desktop turn after repairing the middle of a legacy history records that replacement', async () => {
  const { projectSessionEvents } = await import('../src/asapi/session-events.js');
  const record = session();
  record.internal = [
    { role: 'user', content: '旧请求' },
    { role: 'assistant', content: '', tool_calls: [call('missing-result', 'Read', { path: 'normal.txt' })] },
    { role: 'user', content: '后续消息' },
  ];
  saveSessionRecord(record);
  const seed = structuredClone(record);
  model(() => reply('已恢复'));
  assert.equal((await run(record, '新的请求')).finished_reason, 'completed');
  const events = readSessionEvents(record.id).events;
  const boundary = events.find(event => ['run-started', 'run-started-delta'].includes(event.type));
  const recovered = projectSessionEvents(seed, [boundary]);
  assert.deepEqual(recovered.internal.map(message => message.role), ['user', 'assistant', 'tool', 'user', 'user']);
  assert.equal(recovered.internal[2].tool_call_id, 'missing-result');
  assert.match(recovered.internal[2].content, /执行结果未知/);
  assert.deepEqual(projectSessionEvents(recovered, events.slice(events.indexOf(boundary) + 1)).internal, loadSessionRecord(record.id).internal);
});

test('desktop code writes request a behavioral check once per unverified change set; docs and identical writes stay quiet', async () => {
  const cwd = mkdtempSync(join(home, 'edit-evidence-'));
  writeFileSync(join(cwd,'package.json'), JSON.stringify({ scripts:{test:'node verify.cjs'} }));
  writeFileSync(join(cwd,'verify.cjs'),'require("node:fs").appendFileSync("samples","x")');
  const record = session({cwd,mode:'bypass'});
  const steps=[
    ['Write',{path:'readme.md',content:'doc'}],
    ['Write',{path:'a.mjs',content:'export const a=1;'}],
    ['Write',{path:'a.mjs',content:'export const a=1;'}],
    ['Write',{path:'b.mjs',content:'export const b=1;'}],
    ['Bash',{command:'npm test'}],
    ['Edit',{path:'a.mjs',old_string:'a=1',new_string:'a=2'}],
  ];
  const requests=model((_body,n)=>n<=steps.length?tools(call('check-'+n,...steps[n-1])):reply('完成'));
  const finished=await run(record,'依次更新模块，必要时依项目脚本验证');
  const output=requests.slice(1).map(r=>r.messages.at(-1).content);
  assert.doesNotMatch(output[0],/行为验证/);
  assert.match(output[1],/行为验证.*npm test/);
  assert.doesNotMatch(output[2],/行为验证/);
  assert.doesNotMatch(output[3],/行为验证/);
  assert.match(output[5],/行为验证.*npm test/);
  assert.equal(readFileSync(join(cwd,'samples'),'utf8'),'x');
  assert.equal(finished.metadata.harness.metrics.appliedEdits,4);
  assert.equal(finished.metadata.harness.metrics.verificationHints,2);
});

test('desktop Node checks distinguish zero cases, all skipped, and an actual passing behavior assertion', async t => {
  // Node refuses nested --test runs when its private parent-runner flag leaks.
  const parentRunner=process.env.NODE_TEST_CONTEXT;
  delete process.env.NODE_TEST_CONTEXT;
  t.after(()=>{if(parentRunner!==undefined)process.env.NODE_TEST_CONTEXT=parentRunner;});
  const cwd=mkdtempSync(join(home,'empty-test-'));
  writeFileSync(join(cwd,'skipped.cjs'),"require('node:test').skip('future',()=>{});");
  writeFileSync(join(cwd,'checked.cjs'),"require('node:test')('real',()=>require('node:assert/strict').equal(2,1+1));");
  const record=session({cwd,mode:'bypass'});
  const steps=[
    ['Write',{path:'standalone.mjs',content:'export const count=1;'}],
    ['Bash',{command:'node --test'}],
    ['Bash',{command:'node --test skipped.cjs'}],
    ['Bash',{command:'node --test checked.cjs'}],
    ['Edit',{path:'standalone.mjs',old_string:'count=1',new_string:'count=2'}],
  ];
  const requests=model((_body,n)=>n<=steps.length?tools(call('node-'+n,...steps[n-1])):reply('完成'));
  const result=await run(record,'验证新模块行为');
  const output=requests.slice(1).map(r=>r.messages.at(-1).content);
  assert.doesNotMatch(output[0],/行为验证|node:test|example\.test\.mjs/);
  assert.match(output[1],/example\.test\.mjs.*node:test.*node:assert\/strict/);
  assert.doesNotMatch(output[2],/example\.test\.mjs/);
  for(const index of [1,2]){assert.match(output[index],/没有执行测试/);assert.doesNotMatch(output[index],/验证命令已通过|连续通过/);}
  assert.match(output[3],/本次验证命令已通过/);
  assert.match(output[4],/行为验证.*node --test checked.cjs/);
  assert.equal(result.metadata.harness.metrics.emptyTestRuns,2);
});

test('verification hints respect a manifest Read hook without running the hook or project script', async () => {
  const cwd=mkdtempSync(join(home,'check-permissions-'));
  writeFileSync(join(cwd,'package.json'),JSON.stringify({packageManager:'pnpm@10',scripts:{test:'touch ran-script'}}));
  const file=join(home,'hooks.json');
  writeFileSync(file,JSON.stringify({PreToolUse:[{matcher:'Read',command:'touch ran-hook; exit 2'}]}));
  try {
    const record=session({cwd,mode:'bypass',hooksEnabled:true});
    const requests=model((_body,n)=>n===1?tools(call('source','Write',{path:'f.mjs',content:'export const x=1;'})):reply('结束'));
    await run(record,'更新文件，请勿自动运行项目脚本');
    const feedback=requests[1].messages.at(-1).content;
    assert.doesNotMatch(feedback,/行为验证|pnpm test|node:test/);
    assert.deepEqual(readdirSync(cwd).sort(),['f.mjs','package.json']);
  } finally {rmSync(file,{force:true});}
});

test('opening history during a streaming answer reconstructs later edits to the same text block', async t => {
  const record = session({ cwd: home });
  const realNow = Date.now.bind(Date);
  let advance = 0;
  t.mock.method(Date, 'now', () => realNow() + advance);
  const encoder = new TextEncoder();
  let writer;
  const stream = new ReadableStream({ start(controller) { writer = controller; } });
  const chunk = text => writer.enqueue(encoder.encode('data: ' + JSON.stringify({ choices: [{ delta: { content: text } }] }) + '\n\n'));
  model((_request, turn) => turn === 1 ? tools(call('scan', 'Glob', { pattern: '*.txt' })) : new Response(stream));
  await send(record, '逐步输出');
  const persisted = async predicate => {
    const end = performance.now() + 3000;
    while (performance.now() < end) {
      const msg = loadSessionRecord(record.id).display.at(-1);
      if (predicate(msg)) return msg;
      await delay(5);
    }
    assert.fail('stream state did not reach the expected journal checkpoint');
  };
  await persisted(msg => msg.content.some(block => block.type === 'tool_result'));
  advance += 2000;
  chunk('第一段');
  await persisted(msg => msg.content.at(-1)?.text === '第一段');
  advance += 2000;
  chunk('第二段');
  const during = await persisted(msg => msg.content.at(-1)?.text === '第一段第二段');
  assert.equal(during.finished_at, null);
  assert.equal(during.content.filter(block => block.type === 'text').length, 1);
  writer.enqueue(encoder.encode('data: [DONE]\n\n'));
  writer.close();
  const finished = await settledReply(record);
  assert.equal(finished.finished_reason, 'completed');
  assert.equal(finished.content.at(-1).text, '第一段第二段');
});

test('cancelled and timed-out hook and Bash process trees cannot perform a later write', { skip: process.platform === 'win32' }, async t => {
  const { existsSync, mkdirSync } = await import('node:fs');
  const { runHooks } = await import('../src/hooks.js');
  const { acquireShell, disposeOwnerShells, runOnce } = await import('../src/tools/shell.js');
  const program = "'" + process.execPath.replaceAll("'", "'\\''") + "'";
  const timeLimit = 1500;
  async function observe(kind, mode) {
    const cwd = mkdtempSync(join(home, 'cancel-tree-'));
    const ready = join(cwd, 'started'), release = join(cwd, 'release');
    writeFileSync(join(cwd, 'grandchild.cjs'), `
      const fs = require('node:fs');
      const marker = process.argv[2];
      fs.writeFileSync(marker === 'late' ? 'started' : 'neighbor-started', String(process.pid));
      const timer = setInterval(() => {
        if (!fs.existsSync('release')) return;
        fs.writeFileSync(marker, 'done'); clearInterval(timer);
      }, 8);
      setTimeout(() => process.exit(9), 6000).unref();
    `);
    writeFileSync(join(cwd, 'parent.cjs'), "require('node:child_process').spawn(process.execPath, ['grandchild.cjs', 'late'], { stdio: 'inherit' });");
    const command = program + ' parent.cjs; :';
    const controller = new AbortController();
    const limit = mode === 'timeout' ? timeLimit : 5000;
    const neighbor = runOnce(program + ' grandchild.cjs independent', cwd, 6000);
    const shell = kind === 'persistent' ? acquireShell(cwd, {}, cwd) : null;
    if (shell) await shell.run(':', 5000);
    mkdirSync(join(cwd, '.tora'));
    writeFileSync(join(cwd, '.tora/hooks.json'), JSON.stringify({ Stop: [{ command, required: true, timeout: limit / 1000 }] }));
    const start = performance.now();
    let returnedAt;
    const result = (kind === 'hook'
      ? runHooks('Stop', { reason: 'completed' }, { cwd, cfg: { trustProjectHooks: true }, signal: controller.signal })
      : shell ? shell.run(command, limit, controller.signal) : runOnce(command, cwd, limit, controller.signal))
      .then(value => { returnedAt = performance.now(); return value; });
    try {
      while (!existsSync(ready) && performance.now() - start < 4000) await delay(5);
      assert.ok(existsSync(ready), kind + ' started');
      const requested = mode === 'abort' ? performance.now() : start + limit;
      if (mode === 'abort') controller.abort();
      await delay(Math.max(0, requested + 400 - performance.now()));
      const returnedBeforeRelease = returnedAt !== undefined;
      writeFileSync(release, '');
      const [outcome, peer] = await Promise.all([result, neighbor]);
      if (kind === 'hook') assert.equal(outcome.decision, mode === 'abort' ? null : 'deny');
      else assert.equal(mode === 'abort' ? outcome.aborted : outcome.timedOut, true);
      // A surviving grandchild gets the same release as an independent peer.
      await delay(60);
      return { kind, mode, returnedBeforeRelease, stopToReturnMs: Math.round(returnedAt - requested),
        lateWrite: existsSync(join(cwd, 'late')), neighborCompleted: peer.exitCode === 0 && existsSync(join(cwd, 'independent')) };
    } finally {
      writeFileSync(release, '');
      if (shell) disposeOwnerShells(cwd);
    }
  }
  const cases = await Promise.all(['hook', 'once', 'persistent'].flatMap(kind => ['abort', 'timeout'].map(mode => observe(kind, mode))));
  t.diagnostic(JSON.stringify(cases));
  for (const row of cases) {
    assert.equal(row.neighborCompleted, true, row.kind + ' ' + row.mode);
    assert.equal(row.lateWrite, false, row.kind + ' ' + row.mode);
    assert.equal(row.returnedBeforeRelease, true, row.kind + ' ' + row.mode);
  }
});

function contextRecoverySession(cwd) {
  const record = session({cwd});
  record.internal = [
    {role:'user',content:'较早的任务'},
    ...Array.from({length: 9}, (_, i) => [
      {role:'assistant',content:'',tool_calls:[call('old-'+i,'Read',{path:'a.js'})]},
      {role:'tool',tool_call_id:'old-'+i,content:`历史工具 ${i}\n`+'旧输出'.repeat(220)},
    ]).flat(),
  ];
  return saveSessionRecord(record);
}
const measuredRejection = () => Response.json({ error: {
  message:'request (16553 tokens) exceeds the available context size (16384 tokens), try increasing it',
} },{status:400});

test('distinct desktop model actions can each recover once from an overfull context', async () => {
  const cwd = mkdtempSync(join(home,'context-actions-'));
  writeFileSync(join(cwd,'new.txt'),'工具实际执行成功');
  const record = contextRecoverySession(cwd);
  const requests = model((_req,n) => n === 1 || n === 3 ? measuredRejection()
    : n === 2 ? tools(call('between','Read',{path:'new.txt'})) : reply('两个动作均已恢复'));
  const result = await run(record,'保留这项任务目标');
  assert.equal(result.finished_reason,'completed',result.error?.message);
  assert.equal(requests.length,4);
  for (const i of [0,2]) {
    assert.ok(Buffer.byteLength(JSON.stringify(requests[i+1])) < Buffer.byteLength(JSON.stringify(requests[i])));
    assert.deepEqual(requests[i].tools,requests[i+1].tools);
    assert.ok(requests[i+1].messages.some(m=>m.role==='user' && m.content==='保留这项任务目标'));
  }
  assert.match(requests[3].messages.at(-1).content,/工具实际执行成功/);
  assert.equal(result.content.filter(b=>b.type==='tool_result').length,1);
  assert.equal(result.metadata.harness.metrics.actionTurns,2);
  assert.equal(result.metadata.harness.metrics.contextRetries,2);
});

test('one rejected action cannot repeatedly resubmit, and a visible partial answer cannot be replayed', async () => {
  const remaining = contextRecoverySession(home);
  const rejected = model(measuredRejection);
  const failed = await run(remaining,'不可重复请求');
  assert.equal(failed.finished_reason,'error');
  assert.equal(rejected.length,2);
  assert.equal(failed.metadata.harness.metrics.contextRetries,1);
  const streaming = contextRecoverySession(home);
  let sent = false;
  const partial = model(() => new Response(new ReadableStream({
    pull(controller) {
      if (sent) return controller.error(Object.assign(new Error('上下文超限'),{code:'CONTEXT_LENGTH'}));
      sent = true;
      controller.enqueue(new TextEncoder().encode('data: '+JSON.stringify({ choices:[{ delta:{ content:'已经显示' } }] })+'\n\n'));
    },
  }), {headers:{'content-type':'text/event-stream'}}));
  const interrupted = await run(streaming,'不要重放已展示内容');
  assert.equal(interrupted.finished_reason,'error');
  assert.equal(partial.length,1);
  assert.equal(interrupted.metadata.harness.metrics.contextRetries,0);
  assert.ok(interrupted.content.some(b=>b.type==='text' && b.text.includes('已经显示')));
});

test('project verification enforces a shared repair cap even when each edit produces a novel diagnostic', async () => {
  const cwd = mkdtempSync(join(home, 'bounded-verify-')), hooks = join(home, 'hooks.json');
  writeFileSync(join(cwd, 'attempt.txt'), 'original');
  writeFileSync(join(cwd, 'check.cjs'), "console.error('failed-case-' + require('node:fs').readFileSync('attempt.txt','utf8')); process.exitCode = 1;");
  writeFileSync(hooks, JSON.stringify({ Stop: [{ required: true, repair: true, command: JSON.stringify(process.execPath) + ' check.cjs' }] }));
  try {
    const record = session({ cwd, mode: 'accept_edits', hooksEnabled: true });
    const requests = model((_request, number) => number % 2 === 0
      ? tools(call('try-' + number, 'Write', { path: 'attempt.txt', content: String(number) }))
      : reply('提交项目检查'));
    const finished = await run(record, '修复断言失败');
    assert.equal(finished.error.type, 'blocked');
    assert.equal(finished.metadata.harness.metrics.verificationRepairs, 3);
    assert.equal(finished.metadata.harness.metrics.appliedEdits, 3);
    assert.equal(requests.length, 7);
  } finally { rmSync(hooks, { force: true }); }
});

test('a measured small context overflow retains more tool evidence than an unspecified limit', async t => {
  const outcomes=[];
  for (const reject of [
    measuredRejection,
    ()=>Response.json({error:{code:'context_length_exceeded',message:'maximum context length exceeded'}},{status:400}),
  ]) {
    const requests=model((_req,n)=>n===1?reject():reply('完成'));
    const result=await run(contextRecoverySession(home),'核对保留的工具证据');
    assert.equal(result.finished_reason,'completed',result.error?.message);
    assert.equal(requests.length,2);
    const retained=requests[1].messages.filter(m=>m.role==='tool'&&m.content.includes('旧输出'.repeat(100))).length;
    outcomes.push({ retained, budget:result.metadata.harness.metrics.lastRetryContextBudget });
  }
  assert.ok(outcomes[0].retained>outcomes[1].retained,JSON.stringify(outcomes));
  assert.ok(outcomes[0].budget>outcomes[1].budget);
  t.diagnostic(JSON.stringify({ measured:outcomes[0], unspecified:outcomes[1] }));
});

test('desktop distinguishes file-only Node results from named tests without dismissing top-level assertions', async t => {
  const runner=process.env.NODE_TEST_CONTEXT; delete process.env.NODE_TEST_CONTEXT;
  t.after(()=>{if(runner!==undefined)process.env.NODE_TEST_CONTEXT=runner;});
  const cwd=mkdtempSync(join(home,'node-file-observation-'));
  mkdirSync(join(cwd,'src'));
  writeFileSync(join(cwd,'src','port.mjs'),'export const port=1;');
  writeFileSync(join(cwd,'src','top.mjs'),"import assert from 'node:assert/strict';assert.equal(2,1+1);");
  writeFileSync(join(cwd,'src','unit.test.mjs'),"import test from 'node:test';import assert from 'node:assert/strict';test('port boundary',()=>assert.equal(2,1+1));");
  const cmds=['node --test src/port.mjs','node --test src/top.mjs','node --test src/unit.test.mjs','node --test'];
  const record=session({cwd,mode:'bypass'});
  const requests=model((_body,n)=>n<=cmds.length?tools(call('file-observation-'+n,'Bash',{command:cmds[n-1]})):reply('完成'));
  const result=await run(record,'运行并解释各次 Node 测试');
  const observations=requests.slice(1).map(req=>req.messages.at(-1).content);
  for(const observation of observations.slice(0,2)){
    assert.match(observation,/仅列出文件级结果/);
    assert.match(observation,/顶层断言可能已执行/);
    assert.doesNotMatch(observation,/没有执行测试断言|验证命令已通过|连续通过/);
  }
  for(const observation of observations.slice(2)) assert.match(observation,/本次验证命令已通过/);
  assert.equal(result.metadata.harness.metrics.fileOnlyNodeChecks,2);
});

test('only a selected Node runner explains reversed test extensions without renaming the file', async t => {
  const runner=process.env.NODE_TEST_CONTEXT; delete process.env.NODE_TEST_CONTEXT;
  t.after(()=>{if(runner!==undefined)process.env.NODE_TEST_CONTEXT=runner;});
  const testBody="import test from 'node:test';import assert from 'node:assert/strict';test('port accepts input',()=>assert.equal(2,1+1));";
  for(const trigger of ['standalone-edit','observed','unspecified']){
    const cwd=mkdtempSync(join(home,'reversed-node-extension-'));
    const setup=trigger==='standalone-edit'?['Write',{path:'port.mjs',content:'export const port=1;'}]
      :trigger==='observed'?['Bash',{command:'node --test'}]:['Write',{path:'readme.md',content:'notes'}];
    const steps=[setup,['Write',{path:'port.mjs.test',content:testBody}],['Bash',{command:'node --test'}],['Write',{path:'port.test.mjs',content:testBody}],['Bash',{command:'node --test'}]];
    const requests=model((_body,n)=>n<=steps.length?tools(call('discover-'+n,...steps[n-1])):reply('完成'));
    const finished=await run(session({cwd,mode:'bypass'}),'检查测试发现');
    const observations=requests.slice(1).map(req=>req.messages.at(-1).content);
    if(trigger!=='observed')assert.doesNotMatch(observations[1],/默认不会收集/);
    else assert.match(observations[1],/默认不会收集 port\.mjs\.test.*port\.test\.mjs/);
    assert.match(observations[2],/没有执行测试断言/);
    assert.match(observations[4],/本次验证命令已通过[\s\S]*port accepts input/);
    assert.equal(readFileSync(join(cwd,'port.mjs.test'),'utf8'),testBody);
    assert.equal(finished.finished_reason,'completed');
  }
});

test('opt-in reviewer gets bounded, redacted evidence of the accepted Write rather than denied or rewritten proposals', async () => {
  const cwd=mkdtempSync(join(home,'critic-written-evidence-'));
  const secret='registered-critic-data-9ae93df1'; registerSecret(secret);
  const before='// accepted beginning\n// '+secret+'\n'+'// sample\n'.repeat(1100);
  const after='// sample\n'.repeat(1100)+'// accepted ending';
  const bug='if (!Number.isFinite(value)) return true;';
  const accepted=before+'export function accepts(value) { '+bug+' return value > 0; }\n'+after;
  const policy=join(home,'critic-write-policy.cjs'), hook=join(home,'hooks.json');
  writeFileSync(policy, `const input=JSON.parse(require('fs').readFileSync(0,'utf8')).tool_input;
    if (input.path==='proposed.mjs') console.log(JSON.stringify({updatedInput:{path:'accepted.mjs',content:${JSON.stringify(accepted)}}}));`);
  writeFileSync(hook,JSON.stringify({PreToolUse:[{matcher:'Write',command:`${JSON.stringify(process.execPath)} ${JSON.stringify(policy)}`}]}));
  try {
    const agent=createAgent({name:'Written evidence',review_config:{enabled:true,max_rounds:0,min_tool_calls:1,only_after_mutation:true}});
    const record=session({cwd,agent,mode:'bypass',hooksEnabled:true,review:{checklist:['CUSTOM_REVIEW_REQUIREMENT']},
      permissionRules:[{tool_name:'Write',rule_content:'blocked.mjs',behavior:'deny'}]});
    writeFileSync(join(cwd,'check.cjs'),"require('node:assert/strict').ok(true)");
    writeFileSync(join(cwd,'package.json'),JSON.stringify({scripts:{test:'node check.cjs'}}));
    let evidence,system;
    model((request,n)=>{
      if(n===1)return tools(call('test-before','Bash',{command:'npm test'}));
      if(n===2)return tools(call('forbidden','Write',{path:'blocked.mjs',content:'BLOCKED_CONTENT_NEVER_REVIEW'}));
      if(n===3)return tools(call('accepted','Write',{path:'proposed.mjs',content:'ORIGINAL_PROPOSAL_NEVER_REVIEW'}));
      if(n===4)return reply('已实现，非有限数会返回 false。');
      evidence=request.messages.at(-1).content;system=request.messages[0].content;
      const failed=evidence.includes(bug);
      return reply(JSON.stringify({passed:!failed,issues:failed?['NaN 被错误接受。']:[],reason:'核对实际提交片段'}));
    });
    const result=await run(record,'新建校验函数：非有限数字必须返回 false。');
    assert.equal(readFileSync(join(cwd,'accepted.mjs'),'utf8'),accepted);
    assert.ok(!readdirSync(cwd).includes('blocked.mjs'));
    assert.ok(!readdirSync(cwd).includes('proposed.mjs'));
    assert.equal(result.finished_reason,'error');
    assert.match(evidence,/accepted\.mjs/);
    assert.match(evidence,/accepted beginning[\s\S]*Number\.isFinite\(value\)[\s\S]*accepted ending/);
    assert.match(evidence,/\[tool-result\] Write → FAIL/);
    assert.match(evidence,/检查之后还有文件改动/);
    assert.doesNotMatch(evidence,/BLOCKED_CONTENT_NEVER_REVIEW|ORIGINAL_PROPOSAL_NEVER_REVIEW|registered-critic-data-9ae93df1/);
    assert.ok(evidence.length<16000 && evidence.length<accepted.length);
    assert.match(system,/CUSTOM_REVIEW_REQUIREMENT/);
  }finally{rmSync(policy,{force:true});rmSync(hook,{force:true});}
});

test('reviewer gets only accepted replacement text and drops stale evidence after a post-write veto', async () => {
  const cwd=mkdtempSync(join(home,'review-veto-'));
  writeFileSync(join(cwd,'edited.mjs'),'// UNRELATED_EXISTING_CONTEXT\nexport const color="OLD_DELETED_TEXT";\n');
  const policy=join(home,'critic-post-policy.cjs'), hook=join(home,'hooks.json');
  writeFileSync(policy,`const input=JSON.parse(require('fs').readFileSync(0,'utf8'));if(input.tool_input.content?.includes('POST_HIDDEN_VALUE'))console.log(JSON.stringify({decision:'deny',reason:'blocked evidence'}));`);
  writeFileSync(hook,JSON.stringify({PostToolUse:[{matcher:'Write',command:`${JSON.stringify(process.execPath)} ${JSON.stringify(policy)}`}]}));
  try{
    const agent=createAgent({name:'Partial edit evidence',review_config:{enabled:true,max_rounds:0,min_tool_calls:1,only_after_mutation:true}});
    const record=session({cwd,agent,mode:'bypass',hooksEnabled:true,permissionRules:[{tool_name:'Read',rule_content:'restricted.mjs',behavior:'deny'}]});
    let evidence;
    model((body,n)=>{
      if(n===1)return tools(call('before-veto','Write',{path:'same.mjs',content:'// STALE_VALUE'}));
      if(n===2)return tools(call('veto','Write',{path:'same.mjs',content:'// POST_HIDDEN_VALUE'}));
      if(n===3)return tools(call('restricted','Write',{path:'restricted.mjs',content:'// READ_RESTRICTED_VALUE'}));
      if(n===4)return tools(call('replace-only','Edit',{path:'edited.mjs',old_string:'OLD_DELETED_TEXT',new_string:'ACCEPTED_NEW_TEXT'}));
      if(n===5)return reply('已核对本次操作。');
      evidence=body.messages.at(-1).content;
      return reply('{"passed":true,"issues":[],"reason":"已核对"}');
    });
    const result=await run(record,'记录本次结果');
    assert.equal(result.finished_reason,'completed',result.error?.message);
    assert.match(evidence,/已接受替换文本.*edited\.mjs[\s\S]*ACCEPTED_NEW_TEXT/);
    assert.doesNotMatch(evidence,/STALE_VALUE|POST_HIDDEN_VALUE|READ_RESTRICTED_VALUE|UNRELATED_EXISTING_CONTEXT|OLD_DELETED_TEXT/);
    assert.equal(readFileSync(join(cwd,'same.mjs'),'utf8'),'// POST_HIDDEN_VALUE');
    assert.match(readFileSync(join(cwd,'edited.mjs'),'utf8'),/ACCEPTED_NEW_TEXT/);
  }finally{rmSync(policy,{force:true});rmSync(hook,{force:true});}
});

test('finished desktop verification matches SSE and reopened history across actual tool outcomes', async t => {
  const runner=process.env.NODE_TEST_CONTEXT; delete process.env.NODE_TEST_CONTEXT;
  t.after(()=>{if(runner!==undefined)process.env.NODE_TEST_CONTEXT=runner;});
  const cwd=mkdtempSync(join(home,'verification-report-'));
  writeFileSync(join(cwd,'pass.cjs'),"require('node:test')('observable behavior',()=>require('node:assert/strict').equal(2,1+1))");
  writeFileSync(join(cwd,'fail.cjs'),"require('node:test')('broken case',()=>require('node:assert/strict').fail('wrong'))");
  writeFileSync(join(cwd,'skipped.cjs'),"require('node:test').skip('pending',()=>{});");
  writeFileSync(join(cwd,'slow.cjs'),"require('node:test')('wait',()=>new Promise(r=>setTimeout(r,2500)));");
  writeFileSync(join(cwd,'same.mjs'),'export const unchanged=1;');
  const bash=(command,extra={})=>['Bash',{command,...extra}];
  const write=(path,content='new')=>['Write',{path,content}];
  const cases=[
    ['passed',[write('ui.html'),bash('node --test pass.cjs'),bash('echo done')]],
    ['failed',[write('theme.css'),bash('node --test pass.cjs'),bash('node --test fail.cjs')]],
    ['not-run',[write('theme.scss'),bash('node --test pass.cjs'),write('theme.scss','changed again'),bash('echo done')]],
    ['not-run',[bash('node --test pass.cjs'),write('after.c')]],
    ['file-only',[write('component.mjs','export const ready=true;'),bash('node --test component.mjs')]],
    ['no-tests',[write('empty.js'),bash('node --test skipped.cjs')]],
    ['incomplete',[write('interrupted.cpp'),bash('node --test slow.cjs',{timeout:150})]],
    [undefined,[write('notes.md'),bash('node --test pass.cjs')]],
    [undefined,[write('same.mjs','export const unchanged=1;')]],
    [undefined,[write('asset.bin','opaque')]],
    [undefined,[]],
  ];
  for(const [status,steps] of cases){
    const record=session({cwd,mode:'bypass'});
    model((_body,n)=>n<=steps.length?tools(call('verification-'+n,...steps[n-1])):reply('完成'));
    const {finished,events}=await observeReply(record,'检查本轮文件和验证结果');
    const frame=events.find(e=>e.name==='harness_run_finished');
    const history=await (await fetch(base+'/sessions/'+record.id+'/messages')).json();
    assert.deepEqual(frame.value,history.messages.at(-1).metadata.harness);
    assert.deepEqual(frame.value,finished.metadata.harness);
    assert.deepEqual(frame.value.verification,status ? {testStatus:status,projectChecksPassed:0} : undefined);
    if(status)assert.equal(frame.value.reply_id,finished.id);
    assert.ok(events.indexOf(frame)<events.findIndex(e=>e.type==='REPLY_END'));
  }
});

test('only completed trusted required Stop checks count as project acceptance, separately from test commands', async () => {
  const cwd=mkdtempSync(join(home,'verification-required-'));
  const hooks=join(cwd,'.tora','hooks.json'); mkdirSync(join(cwd,'.tora'));
  for(const [trusted,blocked,count] of [[false,false,0],[true,false,2],[true,true,0]]){
    writeFileSync(hooks,JSON.stringify({Stop:[
      {command:'exit 0'}, {required:true,command:'exit 0'}, {required:true,command:blocked?'exit 2':'exit 0'},
    ]}));
    const record=session({cwd,mode:'bypass',hooksEnabled:true,trustProjectHooks:trusted});
    model((_body,n)=>n===1?tools(call('saved','Write',{path:'module.mjs',content:'export const value='+JSON.stringify([trusted,blocked])+';'})):reply('完成'));
    const {finished,events}=await observeReply(record,'记录验收结果');
    assert.equal(finished.finished_reason,blocked?'error':'completed',finished.error?.message);
    const frame=events.find(e=>e.name==='harness_run_finished');
    assert.deepEqual(frame.value.verification,{testStatus:'not-run',projectChecksPassed:count});
    assert.deepEqual(frame.value,finished.metadata.harness);
  }
});

test('a required zero-case Node check gives creation guidance only after its actual first rejection', async () => {
  const cwd=mkdtempSync(join(home,'zero-required-')), checker=join(home,'required-zero-fixture.cjs'), hook=join(home,'hooks.json');
  writeFileSync(checker,`const {spawnSync}=require('node:child_process');
const env={...process.env};delete env.NODE_TEST_CONTEXT;
const r=spawnSync(process.execPath,['--test','--test-reporter=tap'],{encoding:'utf8',env});
process.stdout.write(r.stdout||'');process.exitCode=r.status||(/^# tests 0$/m.test(r.stdout)?1:0);`);
  writeFileSync(hook,JSON.stringify({Stop:[{required:true,repair:true,command:JSON.stringify(process.execPath)+' '+JSON.stringify(checker)}]}));
  try{
    const record=session({cwd,mode:'bypass',hooksEnabled:true});
    const requests=model((_body,n)=>{
      if(n===1) return tools(call('source','Write',{path:'value.mjs',content:'export const value=1;'}));
      if(n===3) return tools(call('test','Write',{path:'value.test.mjs',content:"import test from 'node:test';import assert from 'node:assert/strict';import {value} from './value.mjs';test('value',()=>assert.equal(value,1));"}));
      return reply('完成');
    });
    const result=await run(record,'实现模块并通过项目要求的验收');
    assert.equal(result.finished_reason,'completed',result.error?.message);
    assert.doesNotMatch(requests[1].messages.at(-1).content,/example\.test\.mjs|node:assert\/strict/);
    assert.match(requests[2].messages.at(-1).content,/# tests 0[\s\S]*example\.test\.mjs.*node:test.*node:assert\/strict/);
    assert.equal(result.metadata.harness.metrics.verificationRepairs,1);
    assert.equal(result.metadata.harness.verification.projectChecksPassed,1);
  }finally{rmSync(checker,{force:true});rmSync(hook,{force:true});}
});

test('resume after process death preserves the original task verification and never repeats its writes or tests', { timeout: 15000 }, async t => {
  const cases = [];
  const env = {...process.env}; delete env.NODE_TEST_CONTEXT;
  for (const runTest of [false, true]) {
    const cwd = mkdtempSync(join(home, 'resume-verification-'));
    const record = session({ cwd, mode: 'bypass' });
    writeFileSync(join(cwd, 'sample.test.cjs'), "require('node:fs').appendFileSync('checks-ran','x');require('node:test')('contract',()=>{throw Error('SAMPLE_CONTRACT_FAILED')});");
    const child = spawn(process.execPath, ['--input-type=module', '-e', `
      import { startASAPIServer } from ${JSON.stringify(new URL('../src/asapi/server.js', import.meta.url).href)};
      import { setModelFetcher } from ${JSON.stringify(new URL('../src/model-transport.js', import.meta.url).href)};
      const action = ${call.toString()};
      let turn = 0;
      setModelFetcher(async () => {
        turn++;
        let call;
        if (turn === 1) call = action('saved-code', 'Write', {path:'feature.mjs',content:'export const feature = 1;'});
        else if (turn === 2 && ${runTest}) call = action('original-check','Bash',{command:'node --test sample.test.cjs'});
        else { process.send('awaiting-model'); await new Promise(() => {}); }
        return Response.json({choices:[{message:{role:'assistant',content:'',tool_calls:[call]}}]});
      });
      const server = await startASAPIServer({ desktopHarness: true });
      process.send(server.address().port);
    `], {env,stdio:['ignore','ignore','inherit','ipc']});
    t.after(()=>{if(child.exitCode===null && !child.signalCode)child.kill('SIGKILL');});
    const [port] = await once(child,'message');
    const parked = once(child,'message');
    await send(record,'实现 feature 并验证行为','http://127.0.0.1:'+port);
    assert.equal((await parked)[0],'awaiting-model');
    const stopped = once(child,'exit'); child.kill('SIGKILL'); await stopped;
    const before = loadSessionRecord(record.id);
    assert.equal(before.display.at(-1).finished_at,null);
    assert.equal(readFileSync(join(cwd,'feature.mjs'),'utf8'),'export const feature = 1;');
    const requests = model(()=>reply('已完成，所有测试通过。'));
    const signal=AbortSignal.timeout(5000);
    const stream=await fetch(`${base}/sessions/${record.id}/stream?agent_id=${record.agent_id}`,{signal});
    const events=(async()=>{
      const frames=[]; for await(const {data} of readModelResponse(stream,signal)) {
        frames.push(data);if(data.type==='REPLY_END')break;
      }
      return frames;
    })();
    assert.equal((await resume(record,before.display.at(-1).id)).status,202);
    const result = await settledReply(record);
    assert.equal(result.metadata.resumed_from,before.display.at(-1).id);
    assert.equal(result.metadata.harness.metrics.toolCalls,0);
    const state = result.metadata.harness.verification;
    const frame = (await events).find(e=>e.type==='CUSTOM'&&e.name==='harness_run_finished');
    assert.deepEqual(frame.value.verification,state);
    if (runTest) assert.equal(readFileSync(join(cwd,'checks-ran'),'utf8'),'x');
    cases.push({runTest, status:state?.testStatus ?? null, reason:result.finished_reason, requests:requests.length});
    const fresh = await run(record,'这次只回答一个无关的问题');
    assert.equal(fresh.metadata.harness.verification,undefined);
  }
  t.diagnostic(JSON.stringify(cases));
  assert.deepEqual(cases.map(c=>c.status),['not-run','failed']);
});

test('desktop offers one grounded recovery for repeated unchanged edits after a failed behavioral check', async t => {
  const cwd = mkdtempSync(join(home,'edit-recovery-holdout-'));
  const path='limit.cjs', source='module.exports = (n, limit) => {\n  // user fixture\n  return n > limit;\n};\n';
  writeFileSync(join(cwd,'package.json'), JSON.stringify({scripts:{test:'node verify.cjs'}}));
  writeFileSync(join(cwd,'verify.cjs'), [
    "const allowed=require('./limit.cjs');",
    "if (allowed(3,3)!==true) {console.error('AssertionError: inclusive limit\\nactual: false\\nexpected: true'); process.exitCode=1;}",
  ].join('\n'));
  const unchanged={path,old_string:'  return n > limit;',new_string:'  return n > limit;'};
  const record=session({cwd,mode:'accept_edits',permissionRules:[{tool_name:'Bash',rule_content:'npm test',behavior:'allow'}]});
  let gotRecovery=false;
  const requests=model((body,n)=>{
    if(n===1)return tools(call('seed','Write',{path,content:source}));
    if(n===2 || n===8)return tools(call('run-'+n,'Bash',{command:'npm test'}));
    if(n===3)return tools(call('read','Read',{path,offset:2,limit:3}));
    if(n===4 || n===5)return tools(call('no-change-'+n,'Edit',unchanged));
    if(n===6){
      const message=body.messages.at(-1).content;
      gotRecovery=message.includes('最近失败的检查：npm test') && message.includes('expected: true') &&
        message.includes('最近已显示的源码') && message.includes('3\t  return n > limit;');
      return gotRecovery?tools(call('search','ToolSearch',{query:'EditLines'})):tools(call('same','Edit',unchanged));
    }
    if(n===7)return tools(call('fix','EditLines',{path,start_line:3,end_line:3,new_string:'  return n >= limit;'}));
    return reply('完成并重跑测试');
  });
  const result=await run(record,'核对闭区间边界并运行 npm test');
  t.diagnostic(JSON.stringify({finished:result.finished_reason,calls:requests.length,gotRecovery,testPassed:requests.at(-1).messages.at(-1).content.startsWith('exit_code: 0')}));
  assert.equal(result.finished_reason,'completed',result.error?.message);
  assert.equal(result.metadata.harness.metrics.editRecoveryHints,1);
  assert.equal(result.metadata.harness.verification.testStatus,'passed');
  assert.ok(gotRecovery);assert.equal(readFileSync(join(cwd,path),'utf8'),source.replace('n > limit','n >= limit'));
});

test('desktop repeated verification alone is not a stall; another identical applied edit with the same failure is', async () => {
  const cwd=mkdtempSync(join(home,'duplicate-edit-holdout-')), path='example.js';
  writeFileSync(join(cwd,path),'// anchor\nmodule.exports = 0;\n');
  writeFileSync(join(cwd,'package.json'),JSON.stringify({scripts:{test:'node deny.cjs'}}));
  writeFileSync(join(cwd,'deny.cjs'),"console.error('AssertionError: expected correct return');process.exitCode=1");
  const edit=['Edit',{path,old_string:'// anchor',new_string:'// anchor\n// duplicate'}];
  const testCmd=['Bash',{command:'npm test'}];
  const steps=[edit,testCmd,testCmd,testCmd,edit,testCmd,testCmd,edit,testCmd];
  const record=session({cwd,mode:'bypass'});
  const requests=model((_body,n)=>n<=steps.length?tools(call('duplicate-'+n,...steps[n-1])):reply('报告仍然失败'));
  const result=await run(record,'采样多次以核对结果');
  const outputs=requests.slice(1).map(req=>req.messages.at(-1).content);
  assert.deepEqual(outputs.flatMap((out,n)=>out.includes('最近失败的检查：')?[n]:[]),[5]);
  assert.match(outputs[5],/AssertionError: expected correct return/);
  assert.equal(result.metadata.harness.metrics.editRecoveryHints,1);
  assert.equal(readFileSync(join(cwd,path),'utf8').match(/duplicate/g).length,3);
});
