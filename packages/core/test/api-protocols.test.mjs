import test, { afterEach } from 'node:test';
import assert from 'node:assert/strict';
import { API_PROTOCOLS, normalizeProtocol, protocolsForProvider } from '../src/api-protocols.js';
import { PROVIDER_PRESETS } from '../src/provider-presets.js';
import { setModelFetcher } from '../src/model-transport.js';
import { chatCompletion, createClient } from '../src/model.js';

afterEach(() => setModelFetcher(null));

const tool = { type: 'function', function: {
  name: 'Read', description: 'Read a file',
  parameters: { type: 'object', properties: { path: { type: 'string' } }, required: ['path'] }
} };
const sse = events => new Response(new ReadableStream({ start(controller) {
  const bytes = new TextEncoder().encode(events.map(event => `data: ${JSON.stringify(event)}\r\n\r\n`).join(''));
  for (let i = 0; i < bytes.length; i += 7) controller.enqueue(bytes.slice(i, i + 7));
  controller.close();
} }), { headers: { 'content-type': 'text/event-stream' } });

test('协议目录覆盖所有服务商且保留旧配置默认值', () => {
  assert.deepEqual(API_PROTOCOLS.map(protocol => protocol.id), ['openai_chat', 'openai_responses', 'anthropic_messages', 'gemini_generate']);
  assert.equal(normalizeProtocol(undefined), 'openai_chat');
  assert.equal(normalizeProtocol('invalid'), 'openai_chat');
  assert.deepEqual(protocolsForProvider('openai').map(protocol => protocol.id), ['openai_chat', 'openai_responses']);
  assert.equal(protocolsForProvider('google')[0].id, 'gemini_generate');
  assert.equal(protocolsForProvider('anthropic')[0].id, 'anthropic_messages');
  for (const provider of PROVIDER_PRESETS) assert.ok(API_PROTOCOLS.some(protocol => protocol.id === provider.protocol), provider.key);
});

test('OpenAI Responses 转换流式文本、工具调用、历史与用量', async () => {
  const requests = [];
  setModelFetcher(async (url, init) => {
    requests.push({ url, headers: init.headers, body: JSON.parse(init.body) });
    return sse([
      { type: 'response.output_text.delta', delta: '先读取' },
      { type: 'response.output_item.added', output_index: 1, item: { id: 'item-1', type: 'function_call', call_id: 'call-1', name: 'Read', arguments: '' } },
      { type: 'response.function_call_arguments.delta', item_id: 'item-1', delta: '{"path":' },
      { type: 'response.function_call_arguments.delta', item_id: 'item-1', delta: '"a.txt"}' },
      { type: 'response.completed', response: { status: 'completed', output: [
        { id: 'message-1', type: 'message', content: [{ type: 'output_text', text: '先读取' }] },
        { id: 'item-1', type: 'function_call', call_id: 'call-1', name: 'Read', arguments: '{"path":"a.txt"}' }
      ], usage: { input_tokens: 12, output_tokens: 4, input_tokens_details: { cached_tokens: 3 } } } }
    ]);
  });
  const client = createClient({ protocol: 'openai_responses', baseURL: 'https://api.openai.com/v1', apiKey: 'test-key', model: 'gpt-5-test', thinkingEffort: 'medium' });
  const text = [];
  const result = await chatCompletion(client, {
    messages: [{ role: 'system', content: '系统提示' }, { role: 'user', content: '读取文件' }],
    tools: [tool], onDelta: delta => text.push(delta)
  });
  assert.equal(requests[0].url, 'https://api.openai.com/v1/responses');
  assert.equal(requests[0].headers.authorization, 'Bearer test-key');
  assert.equal(requests[0].body.instructions, '系统提示');
  assert.equal(requests[0].body.reasoning.effort, 'medium');
  assert.deepEqual(requests[0].body.tools[0], {
    type: 'function', name: 'Read', description: 'Read a file', parameters: tool.function.parameters, strict: false
  });
  assert.deepEqual(text, ['先读取']);
  assert.equal(result.message.content, '先读取');
  assert.deepEqual(result.message.tool_calls, [{ id: 'call-1', type: 'function', function: { name: 'Read', arguments: '{"path":"a.txt"}' } }]);
  assert.equal(result.usage.prompt_tokens, 12);
  assert.equal(result.usage.cached_tokens, 3);

  setModelFetcher(async (_url, init) => {
    requests.push({ body: JSON.parse(init.body) });
    return Response.json({ status: 'completed', output: [{ type: 'message', content: [{ type: 'output_text', text: '完成' }] }] });
  });
  await chatCompletion(client, { messages: [
    { role: 'user', content: [{ type: 'text', text: '图片' }, { type: 'image_url', image_url: { url: 'data:image/png;base64,cG5n' } }] },
    result.message,
    { role: 'tool', tool_call_id: 'call-1', content: '文件内容' }
  ] });
  const input = requests.at(-1).body.input;
  assert.equal(input[0].content[1].type, 'input_image');
  assert.equal(input[2].type, 'function_call');
  assert.deepEqual(input[3], { type: 'function_call_output', call_id: 'call-1', output: '文件内容' });
});

test('Gemini 原生 GenerateContent 转换 SSE、工具、图片和思考签名', async () => {
  const requests = [];
  setModelFetcher(async (url, init) => {
    requests.push({ url, headers: init.headers, body: JSON.parse(init.body) });
    return sse([
      { candidates: [{ content: { parts: [{ thought: true, text: '想一下' }] } }] },
      { candidates: [{ content: { parts: [{ text: '你好' }] } }] },
      { candidates: [{ content: { parts: [{ thoughtSignature: 'signed', functionCall: { name: 'Read', args: { path: 'a.txt' } } }] }, finishReason: 'STOP' }],
        usageMetadata: { promptTokenCount: 9, candidatesTokenCount: 5, totalTokenCount: 14, cachedContentTokenCount: 2 } }
    ]);
  });
  const client = createClient({ protocol: 'gemini_generate', baseURL: 'https://generativelanguage.googleapis.com/v1beta', apiKey: 'google-key', model: 'gemini-2.5-flash', thinking: false });
  const text = [], thinking = [];
  const result = await chatCompletion(client, {
    messages: [
      { role: 'system', content: '系统提示' },
      { role: 'user', content: [{ type: 'text', text: '读取图片' }, { type: 'image_url', image_url: { url: 'data:image/png;base64,cG5n' } }] }
    ],
    tools: [tool], onDelta: delta => text.push(delta), onThinking: delta => thinking.push(delta)
  });
  assert.equal(requests[0].url, 'https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:streamGenerateContent?alt=sse');
  assert.equal(requests[0].headers['x-goog-api-key'], 'google-key');
  assert.equal(requests[0].headers.authorization, undefined);
  assert.equal(requests[0].body.systemInstruction.parts[0].text, '系统提示');
  assert.equal(requests[0].body.contents[0].parts[1].inlineData.mimeType, 'image/png');
  assert.equal(requests[0].body.tools[0].functionDeclarations[0].name, 'Read');
  assert.equal(requests[0].body.generationConfig.thinkingConfig.thinkingBudget, 0);
  assert.deepEqual(text, ['你好']);
  assert.deepEqual(thinking, ['想一下']);
  assert.equal(result.message.tool_calls[0].function.name, 'Read');
  assert.equal(result.message.gemini_content[2].thoughtSignature, 'signed');
  assert.equal(result.usage.cached_tokens, 2);

  setModelFetcher(async (_url, init) => {
    requests.push({ body: JSON.parse(init.body) });
    return Response.json({ candidates: [{ content: { parts: [{ text: '完成' }] } }] });
  });
  const second = await chatCompletion(client, { messages: [result.message, { role: 'tool', tool_call_id: result.message.tool_calls[0].id, content: '文件内容' }] });
  assert.equal(second.message.content, '完成');
  const body = requests.at(-1).body;
  assert.equal(body.contents[0].parts[2].thoughtSignature, 'signed');
  assert.equal(body.contents[1].parts[0].functionResponse.name, 'Read');
  assert.equal(body.contents[1].parts[0].functionResponse.response.result, '文件内容');
});

const claudeClient = () => createClient({ protocol: 'anthropic_messages', model: 'claude-fixture', baseURL: 'https://fixture.invalid', apiKey: 'fixture' });
const question = [{ role: 'user', content: '继续' }];

test('Claude 从网关误标的响应中读取事件，在 message_stop 后立即释放仍打开的连接', async () => {
  const frames = [
    { type: 'content_block_start', index: 0, content_block: { type: 'text', text: '' } },
    { type: 'content_block_delta', index: 0, delta: { type: 'text_delta', text: '完成🙂' } },
    { type: 'content_block_stop', index: 0 },
    { type: 'message_delta', delta: { stop_reason: 'end_turn' }, usage: { output_tokens: 3 } },
    { type: 'message_stop' },
  ];
  let cancelled = false, guard;
  setModelFetcher(async () => new Response(new ReadableStream({
    start(stream) {
      stream.enqueue(new TextEncoder().encode(frames.map(frame => 'data: ' + JSON.stringify(frame) + '\r\r').join('')));
      guard = setTimeout(() => stream.error(new Error('等待连接结束超时')), 1500);
    },
    cancel() { clearTimeout(guard); cancelled = true; },
  }), { headers: { 'content-type': 'application/json' } }));
  const deltas = [];
  const result = await chatCompletion(claudeClient(), { messages: question, onDelta: text => deltas.push(text), signal: AbortSignal.timeout(1500) });
  assert.equal(result.message.content, '完成🙂');
  assert.deepEqual(deltas, ['完成🙂']);
  assert.equal(result.usage.completion_tokens, 3);
  assert.equal(cancelled, true);
});

test('Claude 的截断工具响应不能进入执行循环，JSON 与 SSE 均保留未完成状态', async () => {
  const block = { type: 'tool_use', id: 'call_x', name: 'Read', input: {} };
  const fixtures = [
    () => Response.json({ content: [block], stop_reason: 'max_tokens' }),
    () => sse([
      { type: 'content_block_start', index: 0, content_block: block },
      { type: 'content_block_delta', index: 0, delta: { type: 'input_json_delta', partial_json: '{"path":' } },
      { type: 'message_stop' },
    ]),
  ];
  for (const fixture of fixtures) {
    setModelFetcher(async () => fixture());
    await assert.rejects(chatCompletion(claudeClient(), { messages: question }), /未完成|中断|不完整/);
  }
});

test('Claude 空参数的工具可收到空 JSON 增量，回传时仍保留原始输入', async () => {
  const block = { type: 'tool_use', id: 'list', name: 'TaskList', input: {} };
  setModelFetcher(async () => sse([
    { type: 'content_block_start', index: 0, content_block: block },
    { type: 'content_block_delta', index: 0, delta: { type: 'input_json_delta', partial_json: '' } },
    { type: 'content_block_stop', index: 0 },
    { type: 'message_delta', delta: { stop_reason: 'tool_use' } },
    { type: 'message_stop' },
  ]));
  const { message } = await chatCompletion(claudeClient(), { messages: question });
  assert.deepEqual(message.anthropic_content, [block]);
  assert.equal(message.tool_calls[0].function.arguments, '{}');
});

test('Responses 完成快照保留回复中的每一段并补齐已推送的前缀', async () => {
  const output = ['第一段', '第二段'].map(text => ({ type: 'message', content: [{ type: 'output_text', text }, { type: 'output_text', text: '。' }] }));
  const result = { status: 'completed', output };
  const client = createClient({ protocol: 'openai_responses', model: 'fixture', baseURL: 'https://fixture.invalid', apiKey: 'fixture' });
  for (const fixture of [() => Response.json(result), () => sse([{ type: 'response.output_text.delta', delta: '第一' }, { type: 'response.completed', response: result }])]) {
    setModelFetcher(async () => fixture());
    const deltas = [];
    const reply = await chatCompletion(client, { messages: question, onDelta: text => deltas.push(text) });
    assert.equal(reply.message.content, '第一段。第二段。');
    assert.equal(deltas.join(''), reply.message.content);
  }
});

test('Responses 同一工具调用只返回一次，即使终帧省略流式条目 ID', async () => {
  const call = { type: 'function_call', call_id: 'run-read', name: 'Read', arguments: '{"path":"a"}' };
  setModelFetcher(async () => sse([
    { type: 'response.output_item.added', output_index: 0, item: { ...call, id: 'item-a', arguments: '' } },
    { type: 'response.function_call_arguments.delta', item_id: 'item-a', delta: call.arguments },
    { type: 'response.completed', response: { output: [call] } },
  ]));
  const client = createClient({ protocol: 'openai_responses', model: 'fixture', baseURL: 'https://fixture.invalid', apiKey: 'fixture' });
  const reply = await chatCompletion(client, { messages: question });
  assert.deepEqual(reply.message.tool_calls.map(call => [call.id, call.function.arguments]), [['run-read', call.arguments]]);
});

test('Gemini 多轮复用工具序号时按轮关联结果，保留同轮的并行结果和原生 ID', async () => {
  const responses = [
    [{ name: 'Read', args: { path: 'a' } }, { name: 'Glob', args: {}, id: 'native-glob' }],
    [{ name: 'Edit', args: {} }],
  ];
  const requests = [];
  setModelFetcher(async (_url, init) => {
    requests.push(JSON.parse(init.body));
    const calls = responses.shift();
    const parts = calls ? calls.map(functionCall => ({ functionCall })) : [{ text: '完成' }];
    return Response.json({ candidates: [{ content: { parts }, finishReason: 'STOP' }] });
  });
  const client = createClient({ protocol: 'gemini_generate', model: 'fixture', baseURL: 'https://fixture.invalid', apiKey: 'fixture' });
  const history = [...question], generated = new Set();
  for (let turn = 0; turn < 2; turn++) {
    const { message } = await chatCompletion(client, { messages: history });
    generated.add(message.tool_calls[0].id);
    // Exercise persisted sessions from the version that generated IDs from the index only.
    message.tool_calls.forEach((call, index) => { call.id = 'call_' + index; });
    history.push(message, ...message.tool_calls.map(call => ({ role: 'tool', tool_call_id: call.id, content: call.function.name + ' ok' })));
  }
  await chatCompletion(client, { messages: history });
  assert.equal(generated.size, 2);
  const results = requests.at(-1).contents.flatMap(item => item.parts[0]?.functionResponse ?
    [item.parts.map(part => [part.functionResponse.name, part.functionResponse.id, part.functionResponse.response.result])] : []);
  assert.deepEqual(results, [[['Read', undefined, 'Read ok'], ['Glob', 'native-glob', 'Glob ok']], [['Edit', undefined, 'Edit ok']]]);
});

test('Responses 以输出序号关联先到的条目 ID、后到的调用 ID，并保留调用参数', async () => {
  const client = createClient({ protocol: 'openai_responses', model: 'fixture', baseURL: 'https://fixture.invalid', apiKey: 'fixture' });
  const args = '{"path":"a.txt"}';
  const make = (first, final) => sse([
    { type: 'response.output_item.added', output_index: 0, item: { type: 'function_call', name: 'Read', ...first } },
    { type: 'response.function_call_arguments.delta', item_id: first.id || first.call_id, delta: args },
    { type: 'response.completed', response: { output: [{ type: 'function_call', name: 'Read', ...final }] } },
  ]);
  for (const [first, final] of [[{ id: 'fc_a' }, { call_id: 'call_a', arguments: '' }], [{ call_id: 'call_a' }, { id: 'fc_a' }]]) {
    setModelFetcher(async () => make(first, final));
    const { message } = await chatCompletion(client, { messages: question });
    assert.deepEqual(message.tool_calls, [{ id: 'call_a', type: 'function', function: { name: 'Read', arguments: args } }]);
  }
  setModelFetcher(async () => make({ id: 'fc_a', call_id: 'first' }, { id: 'fc_a', call_id: 'conflict' }));
  await assert.rejects(chatCompletion(client, { messages: question }), /标识冲突/);
});

test('Responses 正确处理只推送末段的网关以及无正文快照的完成帧', async () => {
  const client = createClient({ protocol: 'openai_responses', model: 'fixture', baseURL: 'https://fixture.invalid', apiKey: 'fixture' });
  const withSnapshot = () => sse([
    { type: 'response.output_text.delta', delta: '后段' },
    { type: 'response.completed', response: { output: ['前段', '后段'].map(text => ({ type: 'message', content: [{ type: 'output_text', text }] })) } },
  ]);
  setModelFetcher(async () => withSnapshot());
  assert.equal((await chatCompletion(client, { messages: question })).message.content, '前段后段');
  const partial = [];
  await assert.rejects(chatCompletion(client, { messages: question, onDelta: text => partial.push(text) }), /不一致/);
  assert.deepEqual(partial, ['后段']);
  setModelFetcher(async () => sse([
    { type: 'response.output_text.delta', delta: '完整正文' },
    { type: 'response.completed', response: { status: 'completed' } },
  ]));
  assert.equal((await chatCompletion(client, { messages: question, onDelta() {} })).message.content, '完整正文');
});

test('Gemini 的提前 EOF 与非成功终帧不会提交半途收到的工具或文本', async () => {
  const client = createClient({ protocol: 'gemini_generate', model: 'fixture', baseURL: 'https://fixture.invalid', apiKey: 'fixture' });
  for (const part of [{ text: '不完整' }, { functionCall: { name: 'Read', args: {} } }]) {
    for (const reason of [undefined, 'MALFORMED_FUNCTION_CALL']) {
      setModelFetcher(async () => sse([{ candidates: [{ content: { parts: [part] }, finishReason: reason }] }]));
      await assert.rejects(chatCompletion(client, { messages: question }), /未完成/);
    }
  }
  setModelFetcher(async () => sse([
    { candidates: [{ content: { parts: [{text: '完成'}] }, finishReason: 'STOP' }] },
    { usageMetadata: { totalTokenCount: 9 } },
  ]));
  assert.equal((await chatCompletion(client, { messages: question })).usage.total_tokens, 9);
});

test('saved models keep a protocol the cloud list does not store', async () => {
  const { resolveModelProtocol } = await import('../src/api-protocols.js');
  assert.equal(resolveModelProtocol({ provider: 'anthropic' }), 'anthropic_messages');
  assert.equal(resolveModelProtocol({ provider: 'google' }), 'gemini_generate');
  assert.equal(resolveModelProtocol({ provider: 'deepseek' }), 'openai_chat');
  assert.equal(resolveModelProtocol({ provider: 'custom' }, { protocol: 'anthropic_messages' }), 'anthropic_messages');
  assert.equal(resolveModelProtocol({ provider: 'custom', protocol: 'openai_responses' }, { protocol: 'anthropic_messages' }), 'openai_responses');
  // A stale OpenAI Chat fallback on an Anthropic model is corrected, not kept.
  assert.equal(resolveModelProtocol({ provider: 'anthropic', protocol: 'openai_chat' }, { protocol: 'openai_chat' }), 'anthropic_messages');
});
