import { toolRequiresWorkspace } from './registry.js';

const CORE_TOOLS = new Set([
  'Bash', 'Read', 'Write', 'Edit', 'Glob', 'Grep',
  'WebSearch', 'WebFetch', 'AskUserQuestion', 'ToolSearch', 'ToolOutput',
]);
const SEARCH_LIMIT = 4;

/** A run keeps one stable tool prefix and appends selected definitions in place. */
export function createToolDiscovery({ tools, registry, loadIntegrations, context, isReact }) {
  const local = tools.map((tool, index) => ({ tool, definition: registry.definitions[index] }));
  const available = tool => Boolean(context.cwd) || !toolRequiresWorkspace(tool);
  const advertised = new Set();
  const definitions = [];
  let integrationLoad;

  function reveal(entry) {
    if (advertised.has(entry.tool.name)) return;
    advertised.add(entry.tool.name);
    definitions.push(entry.definition);
  }

  const edit = local.find(entry => entry.tool.name === 'Edit');
  function revealLineEdit() {
    if (!edit?.tool.lineDefinition || !available(edit.tool)) return '';
    const definition = edit.tool.lineDefinition;
    const { name, description, parameters } = definition.function;
    if (!advertised.has(name)) {
      advertised.add(name);
      definitions.push(definition);
    }
    return `${name}(path, start_line, end_line, new_string) — ${description}${isReact() ? '\n参数：' + JSON.stringify(parameters) : ''}`;
  }

  async function integrations() {
    integrationLoad ??= Promise.resolve().then(loadIntegrations).then(items => {
      const entries = [];
      for (const tool of (items ?? []).slice().sort((a, b) => a.name.localeCompare(b.name, 'en'))) {
        if (!registry.has(tool.name)) entries.push({ tool, definition: registry.register(tool) });
      }
      return entries;
    });
    return integrationLoad;
  }

  const search = {
    name: 'ToolSearch',
    requiresWorkspace: false,
    description: '按能力名称查找额外工具，如 Browser、Task、Git。已知文件路径直接用 Read；搜索文件名用 Glob，搜索源码用 Grep。MCP 或自定义工具使用 scope=integrations。',
    parameters: {
      type: 'object',
      properties: {
        query: { type: 'string', minLength: 1, maxLength: 120, description: '工具名、工具族、服务器名或简短关键词。用 * 列出首批。' },
        scope: { type: 'string', enum: ['local', 'integrations'], description: '默认 local。integrations 搜索已启用的 MCP 和已信任的自定义工具。' },
      },
      required: ['query'],
    },
    async execute({ query, scope = 'local' }) {
      const term = query.trim().toLowerCase();
      if (!term) return '请输入工具名称或关键词。';
      if (scope === 'local' && /editlines|(?:按行|行号|行区间).*(?:编辑|替换|修改)|(?:edit|replace).*\blines?\b|\blines?\b.*(?:edit|replace)/.test(term)) {
        const variant = revealLineEdit();
        if (variant) return variant;
      }
      const candidates = scope === 'integrations' ? await integrations() : local;
      if (context.signal?.aborted) return { ok: false, text: '已中止工具搜索。' };

      const ranked = candidates.map(entry => {
        const name = entry.tool.name.toLowerCase();
        const description = String(entry.tool.description || '').toLowerCase();
        const rank = name === term ? 3 : name.includes(term) ? 2 : term === '*' || description.includes(term) ? 1 : 0;
        return { entry, rank };
      }).filter(({ entry, rank }) => rank > 0 && available(entry.tool))
        .sort((a, b) => b.rank - a.rank || Number(advertised.has(a.entry.tool.name)) - Number(advertised.has(b.entry.tool.name)));
      const matches = ranked[0]?.rank === 3 ? ranked.slice(0, 1) : ranked;
      const found = matches.slice(0, SEARCH_LIMIT);
      if (!found.length) {
        const next = context.cwd
          ? '如果要处理工作区文件，已有路径直接用 Read(path)，查找路径用 Glob，查找代码用 Grep。'
          : '需要访问工作区的工具须先选择工作目录。';
        return {
          ok: false,
          text: `没有找到匹配的可用工具。请更换能力名称或搜索范围。${next}`,
          meta: { failure: { kind: 'tool-not-found', retryable: false } },
        };
      }
      for (const { entry } of found) reveal(entry);
      const rows = found.map(({ entry: { tool } }) => {
        const schema = isReact() ? `\n参数：${JSON.stringify(tool.parameters ?? {})}` : '';
        return `${tool.name} — ${String(tool.description || '').slice(0, 180)}${schema}`;
      });
      if (matches.length > found.length) rows.push(`另有 ${matches.length - found.length} 项匹配。可以用更具体的名称搜索。`);
      return rows.join('\n');
    },
  };
  // Reserve the discovery name before loading extensions so they cannot shadow it.
  local.push({ tool: search, definition: registry.register(search) });
  for (const entry of local) {
    if (CORE_TOOLS.has(entry.tool.name) && available(entry.tool)) reveal(entry);
  }
  const initialNames = definitions.map(definition => definition.function.name);

  return { definitions, initialNames, revealLineEdit };
}
