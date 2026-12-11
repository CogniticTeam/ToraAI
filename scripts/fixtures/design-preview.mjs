// Isolated preview for visual design work: a local ASAPI with one configured model,
// a few seeded conversations (one with rich Markdown), and a stub cloud on port+1.
// Nothing here talks to real services. Usage: node scripts/fixtures/design-preview.mjs [port]
import { mkdtempSync } from 'node:fs';
import { createServer } from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const home = mkdtempSync(join(tmpdir(), 'tora-design-preview-'));
process.env.TORA_HOME = home;
for (const key of ['TORA_API_KEY', 'OPENAI_API_KEY', 'TORA_BASE_URL', 'OPENAI_BASE_URL', 'TORA_MODEL']) delete process.env[key];
const port = Number(process.argv.slice(2).find(value => /^\d+$/.test(value)) || 3399), cloudPort = port + 1;
const cloudBase = `http://127.0.0.1:${cloudPort}`;
const { loadConfig, saveConfig } = await import('../../packages/core/src/config.js');
const { createSessionRecord, listAgents, saveSessionRecord } = await import('../../packages/core/src/asapi/store.js');
const { userMsg, assistantMsgShell } = await import('../../packages/core/src/asapi/protocol.js');
const { startASAPIServer } = await import('../../packages/core/src/asapi/server.js');
const { setBuiltinAuth } = await import('../../packages/core/src/builtin-models.js');

// Several models so the picker shows numbered rows, effort levels and "More models".
// Real provider base URLs only so the core declares each model's effort levels; the preview never sends a message.
const providerBase = { openai: 'https://api.openai.com/v1', deepseek: 'https://api.deepseek.com/v1', anthropic: 'https://api.anthropic.com/v1' };
const model = (provider, name) => ({ id: name, provider, label: name, model: name, baseURL: providerBase[provider] ?? cloudBase + '/model/v1', apiKey: 'fixture-only', enabled: true });
const models = [model('openai', 'gpt-5.5'), model('deepseek', 'deepseek-flash'), model('anthropic', 'claude-sonnet-4-5'), model('custom', 'design-fixture'), model('openai', 'gpt-5.5-mini'), model('deepseek', 'deepseek-pro')];
saveConfig({ modelList: models, model: models[0].model, baseURL: models[0].baseURL, apiKey: 'fixture-only', thinking: false, injectProjectContext: false, checkpointEnabled: false });
const agent = listAgents().find(item => item.builtin === 'covey') ?? listAgents()[0];

const reply = `Here's a quick plan for the **landing page** refresh.

## What changes

1. Replace the hero copy with one clear sentence.
2. Move pricing above the fold on wide screens.
3. Cut the testimonial carousel; keep the two strongest quotes.

> Keep the page under 1 MB so it loads fast on mobile data.

Run the checks with \`npm run lint\` before you push:

\`\`\`bash
npm run lint && npm test
\`\`\`

See the [style guide](https://example.com/style) for spacing rules.`;

const seed = (name, turns, minutesAgo) => {
	const session = createSessionRecord({ agent_id: agent.id, name, coveyCfg: loadConfig(), chat_model_config: { type: 'openai_compatible', credential_id: 'cocode-models', model: models[0].model, parameters: { thinking: false } } });
	Object.assign(session.config, { naming: { auto: false } });
	const at = new Date(Date.now() - minutesAgo * 60000).toISOString();
	session.display = turns.flatMap(([question, answer], index) => {
		const user = userMsg(question);
		user.created_at = at;
		const assistant = assistantMsgShell('reply-' + index);
		assistant.content = [{ id: 'text-' + index, type: 'text', text: answer, created_at: at, finished_at: at }];
		assistant.created_at = at;
		assistant.finished_at = at;
		assistant.finished_reason = 'completed';
		return [user, assistant];
	});
	saveSessionRecord(session);
	return session;
};
seed('Weekly report outline', [['Draft an outline for this week\'s report.', 'Sure: wins, risks, next steps.']], 600);
seed('Fix flaky login test', [['The login test fails 1 in 10 runs.', 'It races the redirect; wait for the URL instead of a fixed delay.']], 240);
const main = seed('Landing page refresh', [['Help me plan the landing page refresh. Keep it short.', reply]], 5);
// Show a partly filled context ring under the composer.
main.state = { ...(main.state ?? {}), context_tokens: 96400 };
saveSessionRecord(main);
console.log('design-preview session', `/chat/${agent.id}/${main.session_id ?? main.id}`);

const cloud = createServer((req, res) => {
	res.setHeader('access-control-allow-origin', '*');
	res.setHeader('access-control-allow-headers', 'content-type, authorization');
	res.setHeader('access-control-allow-methods', 'GET, POST, PATCH, PUT, DELETE, OPTIONS');
	if (req.method === 'OPTIONS') { res.writeHead(204); return res.end(); }
	const path = new URL(req.url, 'http://localhost').pathname;
	const data = path === '/auth/me' ? { id: 'design-fixture', username: 'Jason', email: 'jason@example.com' }
		: path === '/models' ? { models }
		: path === '/plans' ? { plans: [] }
		: path === '/account/messages' ? { messages: [], unread: 0 }
		: path === '/account/events-ticket' ? { ticket: 'design-fixture' }
		: path === '/tochat/quota' ? { enabled: false, models: [] }
		: path.startsWith('/model/v1') ? { choices: [{ message: { role: 'assistant', content: 'Fixture reply.' } }], usage: { prompt_tokens: 1, completion_tokens: 1 } }
		: {};
	res.setHeader('content-type', 'application/json');
	res.end(JSON.stringify(data));
});
await new Promise(resolve => cloud.listen(cloudPort, '127.0.0.1', resolve));
setBuiltinAuth({ baseURL: cloudBase, authToken: "fixture-token" });
await startASAPIServer({ port });
console.log(`Design preview ready at http://127.0.0.1:${port}`);
