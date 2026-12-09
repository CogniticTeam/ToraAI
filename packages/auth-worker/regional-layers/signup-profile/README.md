# signup-profile layer

Live `/auth/signup` dropped the `username` Desktop sends and had no avatar. `patch.mjs` makes it
validate and store both (`users.username`, `users.avatar`). Both are optional server-side so iOS and
web sign-up keep working; Desktop requires them. Validation runs before the email code is spent.

Cut from the mail-link release. Deploy: copy the release, run `node patch.mjs bundle/index.js`,
add a drop-in that points `TORA_WORKER_BUNDLE` and `ExecStart` at the copy, daemon-reload, restart.
Rollback: remove the drop-in, daemon-reload, restart.

## Step 2: web and provider registration

`patch-register.mjs` (applied on top of `patch.mjs`) lets `/auth/register` (web) and
`/auth/federated/register` (iOS and Desktop after Apple, Google, QQ or GitHub sign-in) store an
optional `avatar` the same way.
