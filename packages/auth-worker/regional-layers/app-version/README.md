# app-version layer

Forced update for the iOS app and Covey Desktop (`platform=desktop`, see the end). The app asks the server for its update rule at launch and every
time it returns to the foreground, and compares its own version with the App Store's live version
(iTunes lookup). When the rule says the installed build is too old, a full-screen page with a single
"Update on the App Store" button covers the whole app; it cannot be dismissed.

| | |
| --- | --- |
| `GET /mobile/app-version?platform=ios` | public, no sign-in, cached 60 s |
| `GET /admin/app-version` | every platform's rule (admin key) |
| `PUT /admin/app-version` | `{ platform, minimumVersion, requireLatest, message }`, fields left out are kept |

- `requireLatest: true` (the default when nothing is saved): every App Store release must be
  installed. The app looks the live version up itself, so a release takes effect with no server step.
- `minimumVersion: "1.2"`: versions below it must update, whatever the App Store shows.
- `message`: optional text on the update page (null uses the app's own localized text).
- `{ "minimumVersion": null, "requireLatest": false }` switches the rule off (kill switch).

The path lives under `/mobile/` so the China proxies (`china-cloudflare.js`,
`china-website-app-api.js`) forward it unchanged. The app fails open: if neither the server nor the
App Store answers, nothing is blocked. If the server answers 404 (layer not deployed), the app uses
the default rule (requireLatest) against the App Store. TestFlight and review builds newer than the
App Store version are never blocked.

```sh
curl -X PUT https://api.cogniticteam.com/admin/app-version \
  -H "authorization: Bearer $ADMIN_TOKEN" -H 'content-type: application/json' \
  -d '{"platform":"ios","minimumVersion":"1.2","requireLatest":true}'
```

Table `app_version_policy` is created on first use; no migration.

Test: `node --test regional-layers/app-version/app-version.test.mjs` (also checks `patch.mjs`
against local `src/index.js`; the live bundle may need the anchors checked at deploy time).

Deploy: cut from the current top release (history-sync), copy `tora-app-version.mjs` into
`bundle/`, run `node patch.mjs bundle/index.js`, add a drop-in that points `TORA_WORKER_BUNDLE` and
`ExecStart` at the copy, daemon-reload, `systemctl restart tora-regional-api`, then check
https://cogniticteam.com and `GET https://api.cogniticteam.com/mobile/app-version?platform=ios`.
Rollback: remove the drop-in, daemon-reload, restart. The extra table is ignored by older bundles.

## Desktop

`GET /mobile/app-version?platform=desktop` adds `latestVersion`: the version published on the
website. Desktop has no store to look up, so **raise `latestVersion` each time a Desktop release is
published** (after the installers are live on the website):

```sh
curl -X PUT https://api.cogniticteam.com/admin/app-version \
  -H "authorization: Bearer $ADMIN_TOKEN" -H 'content-type: application/json' \
  -d '{"platform":"desktop","latestVersion":"1.1.4"}'
```

Defaults: `requireLatest: true`, `latestVersion: null`, so nothing is blocked until it is set.
`minimumVersion` works as on iOS. Desktop (`packages/desktop/app-version-policy.js`, wired into
`checkForUpdates` in `main.js`) checks at launch, every 6 hours and when a window regains focus
after 10 minutes; when blocked it shows the existing required-update screen in a `manual` state
with only "open the website download page" and "quit". Test: `node --test scripts/test-app-version-policy.mjs`.

The `latest_version` column is added on first use (`ALTER TABLE`) to a table made by the iOS-only
first deploy.
