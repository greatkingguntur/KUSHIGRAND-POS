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
assert.ok(html.includes("https://checkout.razorpay.com/v1/checkout.js"), "Web POS must load Razorpay Checkout for browser payments");
assert.match(html, /deviceToken:result\.device_token/, "Web POS must pass the ephemeral terminal credential to Billing POS");
assert.match(readFileSync(join(root, "js", "billing-workspace.js"), "utf8"), /Reconcile pending payment/, "Billing POS must expose pending payment recovery");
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
const browserTests = readdirSync(join(root, "tests")).filter((name) => name.startsWith("browser-") && name.endsWith(".spec.mjs"));
for (const file of browserTests) {
  const result = spawnSync(process.execPath, ["--check", join(root, "tests", file)], { encoding: "utf8" });
  assert.equal(result.status, 0, file + " must parse: " + result.stderr);
}
console.log("Web POS JavaScript syntax and browser-secret checks passed.");
