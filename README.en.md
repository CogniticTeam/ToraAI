<p align="right"><b>English</b> | <a href="README.md">简体中文</a></p>

<div align="center">

<img src="logo.PNG" width="120" alt="Covey logo" />

# Covey — A Comprehensive Coding Agent

**Bring Your Own Model · Low-Token, High-Efficiency · CLI / Electron / iOS**

</div>

A self-hosting-friendly coding agent with a **CLI, an Electron desktop edition and a native iOS client**. The desktop edition adopts an [agentscope](https://github.com/agentscope-ai/agentscope)-style UI (sidebar session list + tool call cards + streaming chat + permission confirmation cards), while the core engine is **zero-dependency**, protocol-complete, and works with OpenAI Chat Completions and Responses, native Anthropic Messages, native Gemini GenerateContent, or a ChatGPT/Codex subscription.

## ✨ Features

This repository covers the Covey application and its included tools (CLI, Electron desktop edition, iOS client and the optional account worker). Website source, website assets and operational content are maintained separately and are not part of this open-source repository.

Website history was removed from public branches and tags on 2026-10-01. If you cloned this repository earlier, clone it again rather than merging or pushing the old history. Before publishing, run `npm run verify:public-source` and `node scripts/test-public-source-boundary.mjs --history`.

- **Bring your own model**: OpenAI-compatible endpoints (OpenAI / DeepSeek / Zhipu / Moonshot / Ollama / vLLM…), OpenAI Responses, native Anthropic Messages, native Gemini GenerateContent, and ChatGPT/Codex subscriptions; when the model doesn't support `tool_calls`, it automatically falls back to text-based ReAct instead of breaking entirely
- **Do more with fewer tokens**: repo map + local code index (symbol / semantic inverted) + automatic context management (evicting old tool outputs + history summarization) + tool output truncation + prompt cache + change-aware context
- **Zero-dependency core**: the core package depends on no npm modules — pure Node.js (≥18) + fetch
- **35 built-in tools (excluding dynamic MCP tools)**:
  - Files & commands: `Bash` `Read` `Write` `Edit` `Glob` `Grep`
  - Web & browser: `WebFetch` `WebSearch` `Browser` (supports screenshots for the model) `WebPreview`
  - Code intelligence: `Git` `RepoMap` `Search` `Lsp` `Checkpoint`
  - Tasks & collaboration: `TaskCreate` `TaskUpdate` `TaskGet` `TaskList` `Subagent` `AskUserQuestion`
  - Agent teams: `TeamCreate` `AgentCreate` `AgentRun` `AgentMessage` `AgentHandoff` `AgentList` `TeamDocWrite` `TeamDocRead` `TeamDelete`
  - Long-term memory: `MemorySave` `MemorySearch` `MemoryList` `MemoryForget`
  - Computer control: `Computer`
- **Agent teams**: a captain spawns workers in-session (`AgentCreate` / `AgentRun`) with git-worktree isolation; permissions can only go down, never up
- **Long-term memory & skills**: `MemorySave` / `MemorySearch` / `MemoryList` / `MemoryForget` plus memory distillation; skill packs, Skill Hub and MCP Hub, custom tools and slash commands
- **Covey Code / Covey Chat dual modes**: work mode and ordinary chat are separate but share work history; built-in terminal, change previews, webpage previews and a checkpoints panel
- **Scheduled tasks**: schedules (list / calendar) and automation tasks are dispatched by the engine
- **Multilingual**: 20 languages/variants on desktop and 15 language/region options on iOS (follow the system, switchable manually)
- **Optional account service**: auth-worker provides sign-up/login, email codes, passkeys, model-config sync, speech transcription and quotas
- **MCP server support**: `mcpServers` in `config.json` (stdio transport, same shape as Claude Desktop); tools enter the session as `mcp__server__tool`; visual add/remove and probing in Settings → Advanced
- **Built-in browser**: the right-side "Browser" panel is a real browser built into the app (Electron `<webview>`) — you can type URLs, log in, and read docs yourself; the Agent can use the `Browser` tool to open pages, read content, click, and type in the very same view
- **Human-in-the-loop (HITL)**: three desktop approval modes, confirmation cards, and persistent allow rules
- **Lifecycle hooks**: four hook points — `UserPromptSubmit` / `PreToolUse` / `PostToolUse` / `Stop` — driven by arbitrary commands for decisions and context injection
- **Rollback-able**: a checkpoint is created automatically before every write/execution round; one-click rollback via CLI `/restore` or the desktop "Checkpoints" panel
- **Three editions**:
  - **CLI** — terminal REPL with ANSI streaming output and interactive permission confirmations
  - **Electron desktop** — agentscope-style web UI with a built-in browser, terminal, and UI hot updates
  - **iOS native** — SwiftUI, iOS 26+, chat / model picker / voice / image & video / Apple Intelligence / ChatGPT subscription

## 📸 Screenshots

Updated on 2026-10-03 using a demo account and sample conversation. No real credentials are shown.

| | |
|---|---|
| ![Chat home](docs/screenshots/2026-10-03-chat-home.jpg) | ![Dark theme](docs/screenshots/2026-10-03-dark-chat.jpg) |
| *Chat home · Covey Code and project navigation* | *Dark theme · grouped tool calls and change previews* |
| ![Settings window](docs/screenshots/2026-10-03-settings.jpg) | ![Add model](docs/screenshots/2026-10-03-add-model.jpg) |
| *Settings · general preferences and notification sounds* | *Add model · API key and advanced configuration* |

## 📦 Architecture (monorepo)

```
packages/
├── core/                        # Engine + ASAPI protocol adapter (zero-dependency)
│   ├── src/
│   │   ├── model.js             Protocol routing + OpenAI Chat Completions + capability probing
│   │   ├── openai-responses.js  OpenAI Responses protocol (streaming / tools / multimodal)
│   │   ├── anthropic.js         Native Anthropic Messages protocol
│   │   ├── gemini.js            Native Gemini GenerateContent protocol
│   │   ├── codex.js / codex-auth.js   ChatGPT/Codex subscription (device-code auth + Responses streaming)
│   │   ├── model-transport.js   HTTP transport, system proxy and error normalization
│   │   ├── agent.js             Agent loop (permission gates / parallel tools / HITL / critic rework / fallback)
│   │   ├── context.js           Token estimation + eviction + summarization compaction
│   │   ├── security.js          Path sandbox / subprocess env sanitization / secret redaction
│   │   ├── prompt.js            Project instruction injection (TORA.md / AGENTS.md) + system prompt assembly
│   │   ├── react.js             Text ReAct action parsing (used when the model lacks function calling)
│   │   ├── hooks.js             The four lifecycle hooks
│   │   ├── config.js            Model wiring & low-token config (TORA_HOME redirects the data root)
│   │   ├── discover.js          Local model auto-discovery (Ollama / LM Studio / vLLM …)
│   │   ├── commands.js          Custom slash commands (~/.tora/commands/*.md)
│   │   ├── tools/               35 built-in tools
│   │   │   ├── builtin.js       Bash / Read / Write / Edit / Glob / Grep / AskUserQuestion
│   │   │   ├── web.js           WebFetch / WebSearch
│   │   │   ├── web-preview.js / browser.js   Web preview / built-in browser
│   │   │   ├── git.js / repomap.js / lsp.js / semantic.js / checkpoint.js
│   │   │   ├── tasks.js / subagent.js / team.js   Structured tasks / sub-agents / agent teams
│   │   │   ├── memory.js / mcp.js / computer.js   Long-term memory / MCP / computer control
│   │   │   └── shell.js / shell-sandbox.js        Persistent shell and sandbox
│   │   ├── asapi/               agentscope frontend protocol adapter
│   │   │   ├── server.js        Full routing (frontend SPA, SSE, permissions, checkpoints, terminal…)
│   │   │   ├── bridge.js        runAgent event stream → AgentEvent protocol + SSE broadcast
│   │   │   ├── protocol.js      AgentEvent factories + Msg building + incremental merging
│   │   │   ├── store.js         agents / credentials / sessions storage + search/branch/export
│   │   │   ├── team-store.js / schedules.js / memory.js / hubs.js / skillhub.js
│   │   │   └── terminal.js / usage.js / session-import.js / session-diff.js
│   │   └── index.js
│   └── test/                    End-to-end integration tests (mock SSE)
├── cli/                         # Terminal edition (zero-dependency)
│   └── src/{index,repl,render,config-wizard,sessions}.js
├── desktop/                     # Electron desktop edition
│   ├── main.js / preload.cjs    Main process, windows/updates/notifications, renderer bridge
│   └── frontend/                React 19 + Vite + Tailwind 4 (chat/work/schedule/skills/MCP/knowledge/settings)
└── auth-worker/                 # Optional cloud service: accounts, verification codes, passkeys, model sync, speech and quotas (Cloudflare Worker + D1)
    ├── src/                     Routes and business modules
    └── wrangler.toml            Deployment config (D1 binding, Resend email, Turnstile)

ios/                             # Native SwiftUI client (iOS 26+, Xcode project + SwiftPM core tests)
scripts/                         # Regression tests, UI automation, packaging and release scripts
docs/                            # Design docs, audit records, release notes
```

> Pure local use (with your own model credentials) requires **no auth-worker deployment and no account**; auth-worker provides accounts, multi-device model-config sync, passkeys, speech transcription and quotas.

## 🚀 Quick Start

### 0. Prepare a model

```bash
# Config location: ~/.tora/config.json (TORA_HOME relocates the entire data root)
# Use TORA_* environment variables; they take priority over the config file
# First launch copies legacy data to ~/.tora, preserving the original; existing new data is not overwritten
export TORA_BASE_URL="https://api.deepseek.com/v1"
export TORA_API_KEY="sk-xxx"
export TORA_MODEL="deepseek-flash"
```

Or run the interactive wizard (also opened automatically on the first interactive launch when no configuration exists):

```bash
node packages/cli/src/index.js config
node packages/cli/src/index.js models   # scans Ollama 11434 / LM Studio 1234 / vLLM 8000
```

CLI and Desktop share `packages/core/src/provider-presets.js` for provider IDs, endpoints, key links, and default models, including OpenAI, DeepSeek, MiniMax, Kimi, Alibaba Cloud, OpenRouter, and Ollama. The wizard can also discover other local models. API keys are hidden while typing, and settings are saved only after a successful connection test; a failed test does not overwrite existing configuration by default. Use `node packages/cli/src/index.js config --list` to inspect the current configuration with the key redacted.

### 1. CLI edition

```bash
# One-shot task (bypass permissions by default; only the interactive REPL asks)
node packages/cli/src/index.js "Analyze this project's code structure"

# Read a task from a pipe or file
printf 'Analyze this project' | node packages/cli/src/index.js -

# List and resume sessions (a unique ID prefix works; omit the task to enter the REPL)
node packages/cli/src/index.js sessions
node packages/cli/src/index.js --session <id> "Continue the previous task"

# Read-only analysis for this run: no file changes or command execution
node packages/cli/src/index.js --permission explore "Analyze this project's code structure"

# Interactive REPL (default permission mode: reads auto-approved, writes/executions ask first)
node packages/cli/src/index.js
```

REPL commands:

| Command | Description |
|---|---|
| `/help` | Help |
| `/mode [mode]` | View/switch permission mode (default / accept_edits / explore / bypass / dont_ask) |
| `/rules [add\|rm\|clear]` | View/manage the allowlist, e.g. `/rules add Bash "npm install"` |
| `/repomap [subdir]` | Print the repository symbol skeleton (the token-saving entry point) |
| `/checkpoints` `/restore <round>` | List checkpoints / roll back the working directory |
| `/commands` | List available custom slash commands |
| `/index [keyword]` | Rebuild the symbol/semantic index; with a keyword, search directly (word-based, Chinese supported) |
| `/lsp` | Detect local language servers, inspect `lspServers` config |
| `/hooks` | List active hooks (including whether project hooks are trusted) |
| `/new` `/sessions` `/load <id>` | Session management |
| `/model <name>` `/compact` `/stats` | Model & context |
| `/export [md\|json]` | Export the current session |
| `/tools` `/exit` | Tool list / exit |

### 2. Electron desktop edition

```bash
cd packages/desktop
npm install           # only the desktop package needs electron
npm start             # launch the GUI
```

The Electron main process will:
1. Start the ASAPI server (backend + frontend hosting) on a local port (3210 by default, falling back to a random port if taken)
2. Seed localStorage's `server_url` and `username` (**shell convenience**)
3. Load the UI

### UI notes

- **Left navbar**: expanded by default (with text labels), `collapsible="none"` — never collapses
- **Settings window**: click "Settings" at the bottom of the sidebar to open; configure backend URL and username, test the connection, clear data
- **Permission confirmation card**: floats above the input box when a tool needs authorization; `↑↓` to choose, `Enter` to confirm; choosing "always allow" writes the rule into the allowlist
- **Right panel** (enable via the top-bar panel menu): Plan / Skills / **Change preview** (uncommitted `git diff`, per-line coloring + add/remove stats) / **Checkpoints** (snapshot before each round's changes, in-place second confirmation before rollback) / **Hooks** (active hooks and workspace trust controls)
- **`/` menu**: top half lists custom slash commands (selecting one pastes the template body into the input for you to edit), bottom half lists skills (selecting one attaches it as a chip)
- **Browser panel** (enable via the top-bar panel menu, or opened automatically by the Agent): address bar + back/forward/reload + the page itself
- **Settings → General → Advanced**: hook toggles, change-awareness toggle, language servers (one-click enable/disable; auto-adds `tsserver.path` when detected), code index (rebuild + size), project hook trust (trust/revoke per directory)
- **No separate "connect to server" onboarding page** — you land straight on the chat page; connection info lives in the settings window

> Frontend customization is concentrated in `frontend/src/components/layout/AppSidebar.tsx`, `frontend/src/components/dialog/SettingsDialog.tsx`, and `frontend/src/App.tsx`; the rest of the upstream code stays untouched.

### 3. iOS edition

Native SwiftUI client (iOS 26+, Xcode 26 toolchain) for iPhone and iPad:

```bash
bash ios/prepare-qq-sdk.sh     # install the pinned Tencent QQ login SDK
open ios/Covey.xcodeproj        # run in the simulator or on a device from Xcode
bash ios/test-core.sh          # Foundation core tests (no simulator required)
python3 ios/test-interactions.py   # simulator touch regressions (needs an iOS runtime)
```

See [ios/README.md](ios/README.md) for features, verification boundaries and release notes.

### 4. Browser only

```bash
node packages/core/src/asapi/server.js 3210
# Open http://127.0.0.1:3210 in a browser — straight to the chat page
```

## 🧪 Testing

```bash
npm test        # = the two commands below

# Core engine: tools / sandbox / permission decisions / HITL / context / project instructions / ReAct fallback / persistent shell
#              LSP + semantic index / all four hook points / change awareness / HTTP
node packages/core/test/run.js        # Real LSP is auto-skipped if unavailable; Browser uses a fake driver

# ASAPI protocol adapter: agentscope-frontend endpoints + SSE chat stream + permissions/checkpoints/git/commands
#                         index / hook trust / HITL event ordering
node packages/core/test/asapi.js
```

Tests redirect the data root to a temp directory (`TORA_HOME`) and **never touch your real `~/.tora`**.

Other common regressions: `npm run test:ui` (headless UI), `npm run test:ui:critical`, `npm run test:desktop-security`, `npm run test:providers`; iOS tests are covered in the previous section.

## 🔌 Model providers

| Provider | Example baseURL |
|---|---|
| OpenAI | `https://api.openai.com/v1` |
| DeepSeek | `https://api.deepseek.com/v1` |
| Zhipu GLM | `https://open.bigmodel.cn/api/paas/v4` |
| Moonshot Kimi | `https://api.moonshot.cn/v1` |
| Anthropic (native Messages) | `https://api.anthropic.com/v1` |
| Google Gemini (native GenerateContent) | `https://generativelanguage.googleapis.com/v1beta` |
| Ollama (local) | `http://127.0.0.1:11434/v1` |
| vLLM / SGLang | `http://your-host:8000/v1` |
| ChatGPT / Codex subscription | Device-code authorization, no API key (Responses streaming) |

### API protocols

CLI and Desktop share `packages/core/src/api-protocols.js`: `openai_chat` (Chat Completions), `openai_responses`, `anthropic_messages`, and `gemini_generate`. Provider identity and wire protocol are configured independently, and the protocol is preserved in local settings and account sync. Use `--protocol <name>` or `TORA_PROTOCOL` to override it for a CLI run.

Credential management (desktop UI "Credentials" page): each credential is of type `openai_compatible`, storing `base_url` + `api_key`, reusable across sessions on demand. Session-level settings (model name / parameters / working directory) live to the right of the sidebar.

Besides your own credentials, the desktop edition ships provider presets (OpenAI / Anthropic / Zhipu / Moonshot / xAI / Mistral / Groq / StepFun / Baidu Qianfan …) and supports ChatGPT/Codex subscription login; when a unified official model catalog and billing are needed, the optional auth-worker can proxy requests (keys stay server-side, see [docs/providers](docs/providers/)).

**Capability probing**: if an endpoint rejects the `tools` parameter, the Agent remembers that capability, switches to the text ReAct protocol automatically, and keeps going (the round never fails wholesale); vision capability is inferred from the model name, and can be set manually via `vision` when detection fails.

## 🔐 Permissions & security

### Desktop approval modes

| Mode | Behavior |
|---|---|
| Ask for approval (`default`) | File writes, risky commands, and website access require approval by default |
| Approve for me (`accept_edits`) | Approves workspace edits automatically and asks about Git writes, browser interactions, and checkpoint restores |
| Full access (`bypass`) | The terminal can access local files and the network with system permissions, subject to the user's deny rules |

The CLI and existing background jobs also support the `explore` and `dont_ask` policies.

When asked, the card presents `suggested_rules` (Bash: first words; paths: directory globs; Git: subcommands; WebFetch: host). Choosing "always allow" persists the rule into `permissionRules`, and similar calls skip confirmation afterwards.

### Three hard lines

- **Path sandbox**: all file paths go through `resolveInRoots()` and are compared against real paths (symlink escapes included); out-of-bounds returns an actionable hint; extra directories go through `allowedRoots`
- **Subprocess env sanitization**: `Bash` no longer inherits the full `process.env` — `API_KEY` / `TOKEN` / `PASSWORD` / `NODE_OPTIONS` etc. are always stripped (removed by name; PATH/HOME etc. pass through as usual)
- **Secret redaction**: `redact()` does literal replacement of registered secrets and recognizes common shapes like `Bearer …`, `sk-`/`ghp_`; tool outputs and text sent to the model/logs all pass through it
- Binds to 127.0.0.1 only, never exposed to the network; renderer has no Node integration (contextIsolation + sandbox enabled)

### Checkpoints & rollback

Whenever a round involves write/execution tools, a content-addressed snapshot of the working directory is taken before that round starts (`~/.tora/checkpoints/<session>/`, last 10 rounds kept automatically). `/checkpoints` to view, `/restore <round>` to roll back (overwrites changed files, removes files created after the snapshot). This is the prerequisite for daring to enable `bypass`.

## 🪶 Low-token strategy

| Strategy | Description |
|---|---|
| Repo map (proactive) | A symbol skeleton replaces "repeated glob + grep"; a few hundred tokens replace dozens of tool calls, injected only above a threshold |
| Local code index | Symbol index (with line numbers) and semantic inverted index persisted to `~/.tora/index/`, rebuilt incrementally by mtime; `Search` matches by words (`findUserById` splits into `find/user/by/id`), Chinese comments split by bigrams, definition lines weighted |
| Change-aware context | Injects "recently changed files + dirty git files" into the system prompt, so the model knows files on disk may no longer look like what it remembers |
| On-demand project instructions | Convention files like `TORA.md` / `AGENTS.md` are injected only when present, with a character cap |
| Tool output truncation | `cfg.toolOutputLimit` (default 6000 chars); large outputs keep head+tail |
| Context eviction | Token estimate over budget → older tool results replaced with placeholders (last 4 kept intact) |
| History summarization | Still over limit → the model summarizes intermediate history once; multimodal content contributes text summaries only, no base64 flooding |
| Compact system prompt | Direct commands, no pleasantries; prefer `Edit` over `Write`, changes previewed as `+/-` |
| Prompt cache | Passes through `prompt_cache_key`, normalizes per-provider cached-token counting (DeepSeek / OpenAI / Anthropic) |
| Standard fields only | Before sending, only OpenAI-standard fields are kept; internal metadata stripped |

## 🌐 Built-in browser

The right-side "Browser" panel is a real browser built into the app, shared by you and the Agent:

- **You use it manually**: type a URL in the address bar (`example.com` auto-completes `https://`), back/forward/reload — like any normal browser.
- **The Agent uses it**: the `Browser` tool with actions `open` / `read` / `state` / `click` / `type` / `press` / `back` / `forward` / `reload`. The first call automatically opens this panel, so you can watch what it's doing.

### Division of labor vs WebFetch

| | WebFetch | Browser |
|---|---|---|
| What you get | HTML converted to plain text | The page rendered by a real browser |
| JS-rendered sites | No content | Works (the reason it exists) |
| Login state / interaction | No | Yes (click, type, paginate) |
| Speed & tokens | Fast, cheap | Much slower, body may be truncated |

**Use WebFetch to "read content"; use Browser only to "operate a page" or when "the page is JS-rendered."** This rule is written into the tool's description, and the model picks accordingly.

### Permissions

Navigation actions (`open` / `back` / `forward` / `reload`) are treated as **read**, same class as WebFetch; `click` / `type` / `press` are treated as **write** — they may submit forms or trigger server-side side effects, so under the default permission mode they ask first.

### Two surfaces (and why there's an iframe)

| Environment | Uses | Capability |
|---|---|---|
| Electron desktop | `<webview>` | Real browser: separate process, can log in, runs JS, reads any site |
| Opened in a browser | `<iframe>` | Same-origin pages fully usable; most cross-origin sites refuse embedding via X-Frame-Options / CSP — **when content can't be read it fails loudly**, never pretending success with empty content |

> Two narrowings are applied when `<webview>` is enabled on desktop: `will-attach-webview` strips preload, forces Node integration off, and allows http(s) only; `window.open` inside the webview is caught by the main process and navigates in place instead of popping a new window.

## 🧩 Extensibility

### Project instruction files

Drop `TORA.md` / `AGENTS.md` at the project root (also recognized: `CLAUDE.md` / `.cursorrules` / `.github/copilot-instructions.md` / `.tora/AGENTS.md`); the content is injected into the system prompt automatically.

### Custom slash commands

`~/.tora/commands/*.md` or `<project>/.tora/commands/*.md` (project level overrides same names):

```markdown
---
description: Review changes
---
Review these changes, focusing on edge cases: $ARGUMENTS
```

Use `/review the latest commit` directly in the REPL; it also appears in the frontend `/` menu.

### LSP (optional)

Without configuration, the `Lsp` tool falls back to the local symbol index (go-to-definition / find-references / diagnostics — zero-dependency and good enough, but no type info). Install a language server, add it to the config, and it switches to real LSP:

```jsonc
// ~/.tora/config.json
{
  "lspServers": {
    ".ts": {
      "command": "/abs/path/to/typescript-language-server",
      "args": ["--stdio"],
      // Key: typescript-language-server must find typescript **inside the opened project**,
      // and most projects don't ship it — without tsserver.path it exits immediately.
      "initializationOptions": { "tsserver": { "path": "/abs/path/to/typescript/lib/tsserver.js" } }
    },
    ".py": { "command": "pyright-langserver", "args": ["--stdio"] }
  }
}
```

**Desktop Settings → General → Advanced** can configure this in one click: it probes locally installed servers (including `~/.workbuddy`-managed workspaces, `~/.local/bin`, Homebrew and other non-PATH locations), auto-adds `tsserver.path`, and writes the config on "Enable". The CLI exposes the same probe results via `covey lsp` or REPL `/lsp`.

Any failure (not installed, handshake timeout, process crash) falls back to the local index, **and the failure reason is stated in the result** — otherwise "configured but not working" and "never configured" look identical.

> Field note: `typescript@7` (the Go rewrite) is incompatible with `typescript-language-server` (which needs 5.x's `lib/tsserver.js`). Install `typescript@5` alongside the server.

### Lifecycle hooks

`~/.tora/hooks.json` (always active) and `<project>/.tora/hooks.json` (**not executed by default**, see below):

```json
{
  "hooks": {
    "PreToolUse": [
      { "matcher": "Bash|Write", "hooks": [{ "type": "command", "command": "node .tora/hooks/guard.js", "timeout": 10 }] }
    ]
  }
}
```

Hooks receive the event JSON on stdin (`hook_event_name` / `tool_name` / `tool_input` / `prompt` …) and can:

- Output `{"decision":"allow|deny|ask","reason":"…"}` to decide — **a `PreToolUse` deny takes precedence over permission-mode approvals; even `bypass` cannot override it**
- Output `{"updatedInput":{…}}` to rewrite tool arguments
- Output `{"additionalContext":"…"}` to inject context, or print plain text (equivalent to injection)
- `exit 2` to block, with stderr as the reason

Set `"required": true` on a `Stop` command to make an existing test or build a completion condition. For example, `{"Stop":[{"command":"npm test","timeout":90,"required":true}]}`. A failed check, timeout, or launch error blocks completion.

For Covey Desktop work sessions, set `"repair": true` to return a failed check (exit code 1) to the agent. A different check can request a repair, as can a new failure from the same check after a file edit. The run allows up to three repairs within its action budget and stops on a repeated failure. The agent receives redacted diagnostics and must pass the check again. Exit code 2 and explicit denials block completion immediately.

⚠️ **Project-level hooks are untrusted by default**: they come from repository content — cloning a repo and executing its commands equals arbitrary code execution. You must explicitly trust the directory in settings (or via `POST /hooks/trust`) before they run; while untrusted, the event stream and UI show "detected but skipped".

### Custom tools

In Covey Desktop, Covey Code and Covey Chat work mode start with basic tools. The agent can use `ToolSearch` to find Browser, Git, task tools, or enabled MCP and custom tools on demand. [Session recovery and tool outputs](docs/session-event-journal.md)

`<project>/.tora/tools/*.js` or `~/.tora/tools/*.js`, `export default` a tool object or an array of tools:

```js
export default {
  name: 'HelloTool',
  description: 'Example',
  parameters: { type: 'object', properties: {} },
  async execute(args, ctx) { return 'hi'; }
};
```

## 📋 Protocol notes

The agentscope frontend relies on the `@agentscope-ai/agentscope` npm SDK's `appendEvent` for event merging (no manual handling on the frontend). The AgentEvents produced by Covey's ASAPI server are fully compatible with that SDK — see the SSE stream validation in `core/test/asapi.js`. Tool names uniformly use **PascalCase** (consistent with the SDK's built-in tool family and the frontend `tool-renderers` mapping); legacy snake_case names in old sessions remain usable through the normalization table.

## 📝 License

This project is released under the [GNU AGPL-3.0](./LICENSE) license.
