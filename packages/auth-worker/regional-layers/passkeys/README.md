# passkeys layer

Passkey sign-in and "add a passkey" for Covey Desktop, on the regional API.

Two ways to run the ceremony, both on the same flow API:

- **In-app (signed Covey for Mac).** Desktop calls `POST /auth/passkeys/start`, then
  `/auth/passkeys/options` and `/auth/passkeys/verify` itself, with Apple's passkey sheet in
  between (`packages/desktop/native/passkeys.mm`). The sheet reports origin
  `https://cogniticteam.com`, which verify accepts next to the page origin. This needs the app's
  associated-domains entitlement and `webcredentials` in
  https://cogniticteam.com/.well-known/apple-app-site-association.
- **Browser hand-off (fallback, Windows, unsigned builds).** Desktop opens the returned
  `https://api.cogniticteam.com/auth/passkeys#flow=…` page and polls `POST /auth/passkeys/poll`.
  The page runs options/verify and then opens `covey://passkey?flow=…&code=XXXX-XXXX`.

A passkey login is released by `poll` only with the one-time return code that verify hands out
(`awaiting_code` without it, `wrong_code` for a bad one, the flow fails after 5 bad codes), so a
browser page completed by someone else cannot sign their account into this Covey. In-app login
gets the code straight from verify. RP ID is `cogniticteam.com` (works for `api.` and `api-global.`).

- Adding a passkey needs no password if the session was issued in the last 30 minutes
  (right after sign-in); older sessions must send `password`.
- Login uses discoverable credentials, so no account name is needed.
- `GET /account/passkeys` lists the account's passkeys; `DELETE /account/passkeys/<id>` removes one.
- Uses the existing 0013 tables (`passkeys`, `passkey_users`, `passkey_domains`,
  `passkey_handoffs`, `passkey_challenges`, `passkey_flow_domains`); no schema change.

Files: `tora-passkeys.src.mjs` (source), `build/tora-passkeys.mjs` (self-contained bundle with
@simplewebauthn/server), `patch.mjs` (adds the import and one route line to `bundle/index.js`),
`passkeys.test.mjs` (software P-256 authenticator: add, sign in, return codes, in-app origin).

Build and test:

    website/node_modules/.bin/rolldown regional-layers/passkeys/tora-passkeys.src.mjs \
      --format esm --platform browser -o regional-layers/passkeys/build/tora-passkeys.mjs
    node --test regional-layers/passkeys/passkeys.test.mjs

Deploy: cut a new release from the appeal-link release, copy `build/tora-passkeys.mjs` into
`bundle/`, run `node patch.mjs bundle/index.js`, add a drop-in that points `TORA_WORKER_BUNDLE`
and `ExecStart` at the copy, daemon-reload, `systemctl restart tora-regional-api`, then check
https://cogniticteam.com and `GET https://api.cogniticteam.com/auth/passkeys` (200 HTML).
Rollback: remove the drop-in, daemon-reload, restart.
