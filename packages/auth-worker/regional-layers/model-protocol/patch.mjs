// Stores each model's API protocol in the account's cloud model list (`user_models`).
// Desktop sends `protocol` when a model is added or edited, but the live table had no column for
// it, so the choice was dropped and every device fell back to OpenAI Chat for that model.
// Adds a nullable `protocol` column on first use, saves it on POST/PATCH, and returns it from GET.
// Older clients that send no protocol keep working; their rows stay NULL.
// Usage: node patch.mjs <bundle/index.js>
import { readFileSync, writeFileSync } from 'node:fs';
const file = process.argv[2];
let src = readFileSync(file, 'utf8');
const swap = (from, to) => {
  const count = src.split(from).length - 1;
  if (count !== 1) throw new Error(`expected 1 match, found ${count}: ${from.slice(0, 80)}`);
  src = src.replace(from, to);
};

// GET: return the stored protocol (null when none was saved).
swap(`    vision: r.vision == null ? null : !!r.vision
  }), "modelRowToItem");`,
`    vision: r.vision == null ? null : !!r.vision,
    protocol: r.protocol ?? null
  }), "modelRowToItem");
  // tora-model-protocol: nullable column, added on first use of the models API.
  const TORA_MODEL_PROTOCOLS = ["openai_chat", "openai_responses", "anthropic_messages", "gemini_generate"];
  const toraModelProtocol = /* @__PURE__ */ __name((value) => TORA_MODEL_PROTOCOLS.includes(value) ? value : null, "toraModelProtocol");
  if (p === "/models" || p.startsWith("/models/")) {
    globalThis.__toraModelProtocolColumn ??= (async () => {
      const { results } = await env.DB.prepare("PRAGMA table_info(user_models)").all();
      if (!(results ?? []).some((column) => column.name === "protocol")) {
        await env.DB.prepare("ALTER TABLE user_models ADD COLUMN protocol TEXT").run();
      }
    })().catch((error) => { globalThis.__toraModelProtocolColumn = undefined; throw error; });
    await globalThis.__toraModelProtocolColumn;
  }`);

// POST: read the protocol once for the whole batch.
swap(`    const vision = typeof body.vision === "boolean" ? body.vision ? 1 : 0 : null;
    const models = Array.isArray(body.models)`,
`    const vision = typeof body.vision === "boolean" ? body.vision ? 1 : 0 : null;
    const protocol = toraModelProtocol(body.protocol);
    const models = Array.isArray(body.models)`);

// POST, existing model: update its protocol when one was sent.
swap(`        await env.DB.prepare("UPDATE user_models SET enabled = 1 WHERE id = ?").bind(dup.id).run();
        updated++;`,
`        await env.DB.prepare("UPDATE user_models SET enabled = 1 WHERE id = ?").bind(dup.id).run();
        if (protocol) {
          await env.DB.prepare("UPDATE user_models SET protocol = ? WHERE id = ?").bind(protocol, dup.id).run();
        }
        updated++;`);

// POST, new model: insert with its protocol.
swap(`"INSERT INTO user_models (id, user_id, provider, label, model, base_url, api_key, enabled, vision, position, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, 1, ?, 0, ?, ?)"
        ).bind(id, user.id, provider, label, model, baseRaw, apiKey, effVision, now, now).run();`,
`"INSERT INTO user_models (id, user_id, provider, label, model, base_url, api_key, enabled, vision, position, created_at, updated_at, protocol) VALUES (?, ?, ?, ?, ?, ?, ?, 1, ?, 0, ?, ?, ?)"
        ).bind(id, user.id, provider, label, model, baseRaw, apiKey, effVision, now, now, protocol).run();`);

// PATCH: change the protocol when a valid one was sent.
swap(`        if (body.vision === null) {
          sets.push("vision = NULL");`,
`        if (toraModelProtocol(body.protocol)) {
          sets.push("protocol = ?");
          binds.push(body.protocol);
        }
        if (body.vision === null) {
          sets.push("vision = NULL");`);

writeFileSync(file, src);
console.log('patched', file);
