# history-sync layer

End-to-end encrypted chat-history sync between Covey for desktop and the iOS app. The server keeps
opaque records and relays wrapped keys; it never sees a sync key or plaintext. Client format and
crypto: `packages/core/src/asapi/history-sync-crypto.js` (desktop) and
`ios/Covey/Services/HistorySync.swift` (iOS), checked against each other with shared test vectors.

Endpoints (all need a signed-in session; every call names the calling device):

| | |
| --- | --- |
| `GET /sync/status?device=` | space on/off, key check, bytes / 200 MB limit, devices |
| `POST /sync/setup` | first device creates the space with a key check value |
| `POST /sync/devices` | a device registers its P-256 public key (untrusted until granted) |
| `POST /sync/grants` | a trusted device posts the sync key wrapped for another device |
| `GET /sync/grant?device=` | the new device fetches its wrapped key |
| `DELETE /sync/devices/:id` | remove a device |
| `POST /sync/push` | upsert up to 200 records or tombstones; quota 200 MB per account |
| `GET /sync/pull?since=` | records changed after a sequence number, 500 per page |
| `POST /sync/reset` | delete the space, devices and records |

Tables are created on first use (`sync_spaces`, `sync_records`, `sync_devices`); no migration.
A push publishes `sync-changed` on the account event socket so other devices pull at once.

Test: `node --test regional-layers/history-sync/history-sync.test.mjs`
End-to-end with the desktop engine: `node --test packages/core/test/history-sync.test.mjs`.

Deploy: cut from the current top release (model-protocol), copy `tora-history-sync.mjs` into
`bundle/`, run `node patch.mjs bundle/index.js`, add a drop-in that points `TORA_WORKER_BUNDLE` and
`ExecStart` at the copy, daemon-reload, `systemctl restart tora-regional-api`, then check
https://cogniticteam.com and `GET https://api.cogniticteam.com/sync/status` (401 when signed out).
Rollback: remove the drop-in, daemon-reload, restart. The extra tables are ignored by older bundles.
