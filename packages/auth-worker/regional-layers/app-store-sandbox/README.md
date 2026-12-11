# app-store-sandbox layer

Sandbox App Store purchases (App Review, TestFlight) were verified but never granted, so a
successful purchase showed "sandbox plan verified" and no plan. `patch.mjs` grants them like
production purchases (stored per environment, they expire on Apple's accelerated sandbox
schedule) and verifies sandbox server notifications with the Sandbox verifier.

Cut from the signup-profile release. Rollback: remove the drop-in, daemon-reload, restart.
