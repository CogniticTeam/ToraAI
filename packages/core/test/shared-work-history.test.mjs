import {test,after} from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync,mkdirSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {sessionHistoryKind,sessionForView,sessionModelSource} from '../src/session-mode.js';

test('legacy/code and Covey Chat work share a kind while ordinary chat stays separate',()=>{
 assert.equal(sessionHistoryKind({}),'work');assert.equal(sessionHistoryKind({application_mode:'tocode',task_mode:'chat'}),'work');assert.equal(sessionHistoryKind({application_mode:'tochat',task_mode:'work'}),'work');assert.equal(sessionHistoryKind({application_mode:'tochat'}),'chat');
 const session={id:'same-id',config:{application_mode:'tocode',cwd:'/project',chat_model_config:{credential_id:'personal'},model_source:'official'}};
 const view=sessionForView(session,'tochat');assert.equal(view.id,session.id);assert.equal(view.config.cwd,'/project');assert.equal(view.config.task_mode,'work');assert.equal(view.config.model_source,'custom');assert.equal(session.config.application_mode,'tocode');
 assert.equal(sessionModelSource({application_mode:'tochat',chat_model_config:{credential_id:'tora-official'}}),'official');assert.throws(()=>sessionForView({config:{application_mode:'tochat',task_mode:'chat'}},'tocode'),/聊天对话/);
 const legacyCode={config:{application_mode:'tocode',model_source:'official',chat_model_config:{credential_id:'',model:'custom-model'}}};
 assert.equal(sessionModelSource(legacyCode.config),'custom');assert.equal(sessionForView(legacyCode,'tochat').config.model_source,'custom');
 const legacyWork={config:{application_mode:'tochat',task_mode:'work',model_source:'official',chat_model_config:{model:'deepseek-flash'}}};
 const codeView=sessionForView(legacyWork,'tocode');assert.equal(codeView.config.chat_model_config.credential_id,'tora-official');assert.equal(sessionModelSource(codeView.config),'official');assert.equal(legacyWork.config.chat_model_config.credential_id,undefined);
});

const home=mkdtempSync(join(tmpdir(),'tora-shared-work-'));process.env.TORA_HOME=home;
const{startASAPIServer}=await import('../src/asapi/server.js');const{loadSessionRecord,saveSessionRecord}=await import('../src/asapi/store.js');const{isRunning}=await import('../src/asapi/bridge.js');
const { setModelFetcher } = await import('../src/model-transport.js');
const { estimateMessagesTokens, evictToolOutputs } = await import('../src/context.js');
const server = await startASAPIServer({ port: 0, desktopHarness: true });
const base = 'http://127.0.0.1:' + server.address().port;
after(async () => {
  server.closeAllConnections?.();
  await new Promise(resolve => server.close(resolve));
  rmSync(home, { recursive: true, force: true });
});
const post = (path, body) => fetch(base + path, {
  method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(body),
});

test('chat eviction preserves complete numbered web hits and skips oversized URLs intact', () => {
  const huge = 'https://docs.example/' + 'z'.repeat(2000);
  const wanted = 'https://docs.example/release-2';
  const search = { role: 'tool', tool_name: 'WebSearch', tool_call_id: 'lookup',
    content: '搜索「更新」共 3 条：\n\n1. 首页\n   https://docs.example/\n   ' + 'a'.repeat(300) +
      '\n\n2. 发行说明\n   ' + wanted + '\n   ' + 'b'.repeat(300) +
      '\n\n3. 历史\n   ' + huge + '\n   ' + 'c'.repeat(300) };
  const history = [search, ...Array.from({ length: 4 }, () => ({ role: 'tool', tool_name: 'WebFetch', content: '随后的查阅' }))];
  const budget = estimateMessagesTokens(history) - 100;
  const result = evictToolOutputs(history, budget, 4, { conversation: true });
  assert.equal(result.evicted, 1);
  assert.ok(estimateMessagesTokens(result.messages) <= budget);
  assert.ok(result.messages[0].content.includes('2. 发行说明\n   ' + wanted));
  assert.ok(!result.messages[0].content.includes('https://docs.example/zzz'));
  assert.equal(evictToolOutputs(history, budget).messages[0].context_search_sources, undefined);
});

test('ordinary Covey Chat retains the latest user correction and numbered sources through repeated offline compaction', async t => {
  const agent = (await (await fetch(base + '/agent/')).json()).agents[0];
  assert.equal((await post('/admin/tochat-config', { baseURL: base, authToken: 'chat-fixture' })).status, 200);
  const made = await post('/sessions/', { agent_id: agent.id, application_mode: 'tochat', task_mode: 'chat',
    chat_model_config: { credential_id: 'tora-official', model: 'deepseek-flash', parameters: { contextSize: 32768 } } });
  const id = (await made.json()).session_id;
  const record = loadSessionRecord(id);
  record.config.naming = { auto: false };
  const user = content => ({ role: 'user', content });
  const assistant = content => ({ role: 'assistant', content });
  const correction = '发布安排更正：周四下午，交接编号 KX-04871。';
  const search = '列出三份校验资料，接下来我会指定引用哪一份。';
  const links = ['https://docs.example/alpha', 'https://docs.example/source-4df8a2', 'https://docs.example/gamma'];
  const hits = links.map((url, i) => `<a class="result__a" href="${url}">资料 ${i + 1}</a><a class="result__snippet">${'已发布的材料说明'.repeat(40)}</a>`).join('');
  const nativeFetch = globalThis.fetch;
  let searches = 0;
  t.mock.method(globalThis, 'fetch', (url, init) => {
    if (new URL(url).hostname.endsWith('duckduckgo.com')) { searches++; return Promise.resolve(new Response(hits)); }
    assert.equal(new URL(url).origin, base);
    return nativeFetch(url, init);
  });
  const filler = '长篇设计说明和实施记录。'.repeat(1500);
  record.internal = [
    user('发布安排：周一上午，交接编号 KX-00000。'), assistant(filler),
    ...Array.from({ length: 7 }, (_, i) => [user('详细说明第 ' + i + ' 章。'), assistant(filler)]).flat(),
    user(correction), assistant(filler),
  ];
  saveSessionRecord(record);
  const requests = [];
  setModelFetcher(async (_url, init) => {
    const body = JSON.parse(init.body);
    requests.push(body);
    if (requests.length === 1) return Response.json({ choices: [{ message: { role: 'assistant', content: '', tool_calls: [
      { id: 'search', type: 'function', function: { name: 'WebSearch', arguments: '{"query":"公开校验材料"}' } },
    ] } }] });
    const correct = body.messages.some(m => m.role === 'user' && m.content === correction);
    const citation = body.messages.some(m => String(m.content).includes(links[1]));
    const answer = requests.length <= 3 ? filler : correct && citation ? '周四下午 KX-04871 ' + links[1] : '资料不足';
    return Response.json({ choices: [{ message: assistant(answer) }] });
  });
  t.after(() => setModelFetcher(null));
  for (const text of [search, '请展开说明。', '按最后一次更正回答发布安排和编号，附上刚才检索的第二条链接。']) {
    const res = await post('/chat/', { agent_id: agent.id, session_id: id, view_mode: 'tochat', input: { role: 'user', content: [{ type: 'text', text }] } });
    assert.equal(res.status, 200);
    const deadline = Date.now() + 3000;
    while (isRunning(id) && Date.now() < deadline) await new Promise(resolve => setTimeout(resolve, 10));
    assert.equal(isRunning(id), false);
  }
  assert.equal(searches, 1);
  assert.equal(requests.length, 4, 'Official summaries must stay local');
  assert.ok(requests[1].messages.some(m => m.role === 'tool' && m.content.includes(links[1])));
  assert.equal(loadSessionRecord(id).display.at(-1).content.find(b => b.type === 'text')?.text, '周四下午 KX-04871 ' + links[1]);
  for (const req of requests.slice(2)) {
    assert.ok(req.messages.every(m => !String(m.content).includes(filler)), 'The long replies should be compacted');
    assert.ok(req.messages.some(m => m.role === 'user' && m.content === correction));
    assert.ok(req.messages.some(m => String(m.content).includes('2. 资料 2\n   ' + links[1])));
  }
});

test('same work session accepts both execution views, retains messages/cwd, and ordinary chat stays separate', async t => {
  const agent = (await (await fetch(base + '/agent/')).json()).agents[0];
  const cwd = join(home, 'project');
  mkdirSync(cwd);
  const auth = await post('/admin/tochat-config', { baseURL: base, authToken: 'synthetic-account' });
  assert.equal(auth.status, 200, await auth.text());
  const sent = [];
  setModelFetcher(async (url, init) => {
    if (url === base + '/tochat/title') return Response.json({ title: 'Shared work' });
    assert.equal(url, base + '/tochat/v1/chat/completions');
    sent.push({ headers: init.headers, body: JSON.parse(init.body) });
    return Response.json({ choices: [{ message: { role: 'assistant', content: 'reply-' + sent.length } }] });
  });
  t.after(() => setModelFetcher(null));

  const start = async config => {
    const result = await post('/sessions/', {
      agent_id: agent.id, chat_model_config: { credential_id: 'tora-official', model: 'deepseek-flash' }, ...config,
    });
    assert.ok(result.ok, await result.clone().text());
    return (await result.json()).session_id;
  };
  const send = (session_id, view_mode, text) => post('/chat/', {
    agent_id: agent.id, session_id, view_mode, input: { role: 'user', content: [{ type: 'text', text }] },
  });
  const run = async (sessionId, view, text) => {
    const result = await send(sessionId, view, text);
    assert.equal(result.status, 200, await result.text());
    const deadline = Date.now() + 3000;
    while (isRunning(sessionId) && Date.now() < deadline) await new Promise(resolve => setTimeout(resolve, 10));
    assert.equal(isRunning(sessionId), false);
    const lastReply = loadSessionRecord(sessionId).display.at(-1);
    assert.equal(lastReply.finished_reason, 'completed', JSON.stringify(lastReply.content));
  };

  const work = await start({ application_mode: 'tocode', cwd });
  await run(work, 'tocode', 'Work in tocode');
  await run(work, 'tochat', 'Work in tochat');
  assert.deepEqual(sent.map(r => r.headers['x-tora-feature']), ['tocode', 'work']);
  assert.ok(sent.every(r => r.headers['x-tochat-mode'] === 'work'));
  assert.ok(sent[1].body.messages.some(m => m.role === 'user' && m.content === 'Work in tocode'));
  assert.ok(sent[1].body.messages.some(m => m.role === 'assistant' && m.content === 'reply-1'));
  const record = loadSessionRecord(work);
  assert.equal(record.config.application_mode, 'tocode');
  assert.equal(record.config.cwd, cwd);
  assert.equal(record.display.filter(m => m.role === 'user').length, 2);

  const chat = await start({ application_mode: 'tochat', task_mode: 'chat' });
  assert.equal((await send(chat, 'tocode', 'not permitted')).status, 409);
  assert.equal(loadSessionRecord(chat).display.length, 0);
  assert.equal(sent.length, 2);
  await run(chat, 'tochat', 'First chat question');
  await run(chat, 'tochat', 'Continue the chat');
  assert.deepEqual(sent.slice(2).map(r => r.headers['x-tochat-mode']), ['chat', 'chat']);
  const history = sent[3].body.messages;
  assert.ok(history.some(m => m.role === 'user' && m.content === 'First chat question'));
  assert.ok(history.some(m => m.role === 'assistant' && m.content === 'reply-3'));
  assert.match(history.at(-1).content, /Continue the chat/);
  assert.doesNotMatch(JSON.stringify(history), /Work in tocode|Work in tochat/);
});

test('ordinary chat publishes exactly one valid fenced JSON value only for an explicit raw-output request', async t => {
  const { readModelResponse } = await import('../src/model-transport.js');
  const agent = (await (await fetch(base + '/agent/')).json()).agents[0];
  await post('/admin/tochat-config', { baseURL: base, authToken: 'format-fixture' });
  const created = await post('/sessions/', { agent_id: agent.id, application_mode: 'tochat', task_mode: 'chat',
    chat_model_config: { credential_id: 'tora-official', model: 'deepseek-flash', parameters: { thinking: false } } });
  const id = (await created.json()).session_id;
  const record = loadSessionRecord(id);
  record.config.naming = { auto: false }; saveSessionRecord(record);
  const inner = '{\r\n  "link":"bad.example/path", "n":1.00, "text":"\\u7532```"\r\n}';
  const fence = '\n\n```JSON\r\n' + inner + '\r\n```\n';
  const cases = [
    ['只输出 JSON 对象，不要 Markdown 围栏。', fence, inner],
    ['输出一个 JSON 对象，包含链接和数字，不加解释。', fence, inner],
    ['Return only a JSON array, without Markdown.', '```\n[false, null, 3]\n```', '[false, null, 3]'],
    ['Return a JSON object; no explanation.', fence, inner],
    ['Only output JSON.', fence, inner],
    ['Do not return only JSON; explain it.', fence, fence],
    ['用 Markdown 代码块展示一个 JSON 示例。', fence, fence],
    ['Show me a Markdown example; return JSON only inside the code block.', fence, fence],
    ['请解释“只输出 JSON”是什么意思。', fence, fence],
    ['请写一句问候。', fence, fence, '[Selected skills]\n\n只输出 JSON。'],
    ['只输出 JSON。', '示例：\n' + fence, '示例：\n' + fence],
    ['只输出 JSON。', fence + '另有说明', fence + '另有说明'],
    ['只输出 JSON。', fence + fence, fence + fence],
    ['只输出 JSON。', '```json\n{n:1}\n```', '```json\n{n:1}\n```'],
  ];
  let active, calls = 0;
  const encoder = new TextEncoder();
  const packet = value => encoder.encode('data: ' + JSON.stringify({ choices: [{ delta: { content: value } }] }) + '\n\n');
  setModelFetcher(async () => {
    calls++;
    return new Response(new ReadableStream({ start(controller) {
      for (let i = 0; i < active.length; i += 2) controller.enqueue(packet(active.slice(i, i + 2)));
      controller.enqueue(encoder.encode('data: [DONE]\n\n')); controller.close();
    } }), { headers: { 'content-type': 'text/event-stream' } });
  });
  t.after(() => setModelFetcher(null));
  for (const [prompt, raw, expected, context] of cases) {
    active = raw;
    const signal = AbortSignal.timeout(5000);
    const stream = await fetch(base + '/sessions/' + id + '/stream', { signal });
    const accepted = await post('/chat/', { agent_id: agent.id, session_id: id, view_mode: 'tochat',
      input: { role: 'user', content: [{ type: 'text', text: prompt }] },
      ...(context ? { auto_context: [{ type: 'text', text: context }] } : {}) });
    assert.equal(accepted.status, 200);
    let live = '';
    for await (const { data } of readModelResponse(stream, signal)) {
      if (data.type === 'TEXT_BLOCK_DELTA') live += data.delta;
      if (data.type === 'REPLY_END') break;
    }
    const history = await (await fetch(base + '/sessions/' + id + '/messages')).json();
    assert.equal(live, expected, prompt);
    assert.equal(history.messages.at(-1).content.filter(b => b.type === 'text').map(b => b.text).join(''), expected, prompt);
    assert.equal(loadSessionRecord(id).internal.at(-1).content, expected, prompt);
  }
  assert.equal(calls, cases.length);

  let release, upstreamClosed = false, sawPrefix = false;
  setModelFetcher(async () => new Response(new ReadableStream({ start(controller) {
    controller.enqueue(packet('{"live":'));
    release = () => {
      upstreamClosed = true;
      controller.enqueue(packet('true}')); controller.enqueue(encoder.encode('data: [DONE]\n\n')); controller.close();
    };
  } }), { headers: { 'content-type': 'text/event-stream' } }));
  const signal = AbortSignal.timeout(3500);
  const stream = await fetch(base + '/sessions/' + id + '/stream', { signal });
  await post('/chat/', { agent_id: agent.id, session_id: id, view_mode: 'tochat',
    input: { role: 'user', content: [{ type: 'text', text: 'Only output JSON.' }] } });
  try {
    for await (const { data } of readModelResponse(stream, signal)) {
      if (data.type === 'TEXT_BLOCK_DELTA' && data.delta === '{"live":') {
        assert.equal(upstreamClosed, false);
        sawPrefix = true; release();
      }
      if (data.type === 'REPLY_END') break;
    }
  } finally { if (!upstreamClosed) release?.(); }
  assert.ok(sawPrefix, 'bare JSON must stream while the upstream request is still open');
  assert.equal(loadSessionRecord(id).internal.at(-1).content, '{"live":true}');
});
