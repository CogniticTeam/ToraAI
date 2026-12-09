// App Store sandbox purchases (App Review, TestFlight, sandbox testers) used to be verified and then
// dropped: the production server only answered "sandbox plan verified" and never granted the plan,
// so a successful purchase never activated. This layer grants them like production purchases.
// They stay separate by environment in app_store_subscription_* and expire on Apple's accelerated
// sandbox schedule (a monthly plan renews every few minutes, at most 12 times).
// Sandbox server notifications are verified with the Sandbox verifier as well.
// Usage: node patch.mjs <bundle/tora-account-features.mjs>
import { readFileSync, writeFileSync } from 'node:fs';
const file = process.argv[2];
let src = readFileSync(file, 'utf8');
const swap = (from, to) => {
  const count = src.split(from).length - 1;
  if (count !== 1) throw new Error(`expected 1 match, found ${count}: ${from.slice(0, 80)}`);
  src = src.replace(from, to);
};
swap(`    if (configured === "Production" && environment === "Sandbox") {
      await transactionOwner(env2.DB, transaction, user.id);
      console.info("[app-store] Sandbox purchase verified");
      return authJSON({ ok: true, sandboxPlan: plan.name, subscription: await readActiveSubscription(env2.DB, user.id) });
    }
`, `    // tora-app-store-sandbox: sandbox purchases are granted (kept apart by environment).
    if (environment === "Sandbox") console.info("[app-store] Sandbox purchase granted");
`);
swap(`      const verifier2 = await createVerifier(env2);
      const signedPayload = await signedBody(request, "signedPayload");`,
`      const signedPayload = await signedBody(request, "signedPayload");
      // tora-app-store-sandbox: verify sandbox notifications with the Sandbox verifier.
      let notificationEnvironment = env2.APP_STORE_ENVIRONMENT || "Production";
      try {
        const claims = JSON.parse(Buffer2.from(signedPayload.split(".")[1], "base64url").toString("utf8"));
        if (notificationEnvironment === "Production" && claims?.data?.environment === "Sandbox") notificationEnvironment = "Sandbox";
      } catch {
      }
      const verifier2 = await createVerifier(env2, notificationEnvironment);`);
writeFileSync(file, src);
console.log('patched', file);
