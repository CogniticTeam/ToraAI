# key-rotation layer

Live-server version of the local `feat/model-key-rotation` change. The live bundle was built without
the `/admin/model-channels` routes (removed in v1.1.3), so this layer adds a self-contained module
limited to channel keys.

| | |
| --- | --- |
| `GET /admin/official-models` | catalog view: `keySet`, `managedSecret`, `previousKeySet`, `previousKeySavedAt`; never keys or ciphertext |
| `PATCH /admin/model-channels/:id` | `{ revision, apiKey?, name?, enabled? }`; a new key is AES-256-GCM encrypted (bound to the channel id) and the old key is kept as the single previous key |
| `POST /admin/model-channels/:id/rollback-key` | `{ revision }`; swaps current and previous key (call again to undo); refused if the API address changed |

All three sit behind the existing admin key check. Audit rows: `channels:patch` (`apiKeyChanged`) and
`channels:rollback-key` (`apiKeyRolledBack`), never key material. Changing the URL, protocol or adapter
is refused here.

Key lookup for features outside the chat path: 1) key stored on the owning channel, 2) the channel's
env reference (`secretRef`), 3) `env[NAME]` when no channel owns it or the catalog is unreadable. A stored
key that cannot be decrypted returns 503. DeepSeek speech (`/tochat/audio/*`) and iOS DeepSeek V4 Pro
follow `deepseek-flash`'s channel; iOS GPT models follow a channel with id `tora_ios_openai_api_key` if
one exists. Chat and titles already used the channel key.

```sh
curl https://api.cogniticteam.com/admin/official-models -H "authorization: Bearer $ADMIN_TOKEN"
curl -X PATCH https://api.cogniticteam.com/admin/model-channels/deepseek_api_key \
  -H "authorization: Bearer $ADMIN_TOKEN" -H 'content-type: application/json' \
  -d "{\"revision\": $REV, \"apiKey\": \"$(cat new-key.txt)\"}"
curl -X POST https://api.cogniticteam.com/admin/model-channels/deepseek_api_key/rollback-key \
  -H "authorization: Bearer $ADMIN_TOKEN" -H 'content-type: application/json' -d "{\"revision\": $REV}"
```

Test: `node --test regional-layers/key-rotation/key-rotation.test.mjs`.

Deploy: cut from the current top release, copy `tora-key-rotation.mjs` into `bundle/`, run
`node patch.mjs bundle/index.js` (every anchor must match once), add a drop-in pointing
`TORA_WORKER_BUNDLE` and `ExecStart` at the copy, daemon-reload, `systemctl restart tora-regional-api`,
then check https://cogniticteam.com and the API health. Rollback: remove the drop-in, daemon-reload,
restart. A key stored with this layer stays usable after rollback (the bundle's chat path reads
`keyCipher` itself), but speech and iOS go back to the env variable.
