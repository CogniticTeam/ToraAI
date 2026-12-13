# model-protocol layer

The account's cloud model list (`user_models`) had no protocol column. Desktop sends `protocol`
(`openai_chat`, `openai_responses`, `anthropic_messages`, `gemini_generate`) when a model is added
or edited, but the live API dropped it and `GET /models` never returned one, so a custom model's
protocol was lost on every sync and on every other device.

`patch.mjs` adds a nullable `protocol` column on first use of `/models` (PRAGMA check, then
`ALTER TABLE ... ADD COLUMN`), stores it on `POST /models` (new rows and re-added rows) and
`PATCH /models/:id`, and returns it from `GET /models`. Unknown values are ignored. Clients that
send no protocol keep working; their rows stay NULL and Desktop falls back to the provider's own
protocol.

Cut from the passkeys v2 release.
Deploy: copy the release, run `node patch.mjs bundle/index.js`, add a drop-in that points
`TORA_WORKER_BUNDLE` and `ExecStart` at the copy, daemon-reload, restart.
Rollback: remove the drop-in, daemon-reload, restart. The extra column is harmless to older bundles.

`model-protocol.e2e.mjs` runs the release locally (unpatched, then patched) against a throwaway
database: it needs the release copied next to it with a macOS `node_modules` (Miniflare 4.20260730).
