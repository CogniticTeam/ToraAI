# appeal-link layer

Points the ban email's button at the standalone review page instead of ToChat.

Built on top of the app-store-sandbox release. In `bundle/tora-mail-en.mjs` (`banEmail`):

    action: { label: 'Log in to request a review', href: APP_URL }
    ->
    action: { label: 'Request a review', href: SITE + '/appeal/' }

The page itself lives in `website/public/appeal/` (index.html, appeal.css, appeal.js) and uses
`/auth/login`, `/auth/email-code` + `/auth/email-login`, `/auth/me`, `/account/enforcement`
and `/account/enforcement/appeals` on api.cogniticteam.com. All of these accept held accounts.

Deploy: copy the previous release, apply the sed above, `node --check`, add a drop-in that sets
`TORA_WORKER_BUNDLE` and `ExecStart` to the new release, `daemon-reload`, `restart`.
