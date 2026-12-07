import { readFileSync, readdirSync, writeFileSync, unlinkSync } from "node:fs";
import { join } from "node:path";
import { spawnSync } from "node:child_process";
import assert from "node:assert/strict";

const root = new URL("../", import.meta.url).pathname;
const jsDir = join(root, "js");
const modules = readdirSync(jsDir).filter((name) => name.endsWith(".js"));
assert.ok(modules.length >= 5, "Expected shared Web POS data modules");
for (const file of modules) {
  const result = spawnSync(process.execPath, ["--check", join(jsDir, file)], { encoding: "utf8" });
  assert.equal(result.status, 0, file + " must parse: " + result.stderr);
}

const html = readFileSync(join(root, "index.html"), "utf8");
assert.match(html, /type="module"/, "Web POS entry point must use an ES module");
assert.doesNotMatch(readFileSync(join(root, "js", "billing-workspace.js"), "utf8"), /razorpay|payment_intent|pending-checkout|refund/i, "Billing POS must not include online payment or refund processing");
assert.doesNotMatch(html, /checkout\\.razorpay\\.com|razorpay/i, "Web POS must not load an online payment gateway");
assert.match(html, /deviceToken:result\.device_token/, "Web POS must pass the ephemeral terminal credential to Billing POS");
assert.match(html, /redirectTo:window\.location\.href/, "Google OAuth must return to the Web POS route that initiated sign-in");
assert.doesNotMatch(html, /service[_ -]?role\\s*[:=]\\s*["\x27][^"\x27]+/i, "Browser entry point must not embed a service-role credential");
const inline = html.match(/<script type="module">([\s\S]*?)<\/script>/);
assert.ok(inline, "Expected browser module script");
const temp = join(root, ".inline-check.mjs");
try {
  writeFileSync(temp, inline[1]);
  const result = spawnSync(process.execPath, ["--check", temp], { encoding: "utf8" });
  assert.equal(result.status, 0, "Web POS inline module must parse: " + result.stderr);
} finally {
  try { unlinkSync(temp); } catch {}
}
console.log("Web POS JavaScript syntax and browser-secret checks passed.");
