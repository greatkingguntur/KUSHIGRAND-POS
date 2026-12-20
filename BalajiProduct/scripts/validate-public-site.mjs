import { readdir, readFile, access } from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const errors = [];
const htmlFiles = (await readdir(root, { withFileTypes: true, recursive: true }))
  .filter((entry) => entry.isFile() && entry.name.endsWith(".html"))
  .map((entry) => path.join(entry.parentPath ?? entry.path, entry.name));

for (const file of htmlFiles) {
  const source = await readFile(file, "utf8");
  const relative = path.relative(root, file);
  for (const [label, pattern] of [
    ["language", /<html\b[^>]*\blang=["'][^"']+["']/i],
    ["title", /<title>\s*[^<]+<\/title>/i],
    ["description", /<meta\b[^>]*name=["']description["'][^>]*content=["'][^"']+["']/i],
    ["viewport", /<meta\b[^>]*name=["']viewport["']/i],
  ]) {
    if (!pattern.test(source)) errors.push(`${relative}: missing or empty ${label} metadata`);
  }
  if (/<img\b(?![^>]*\balt=)[^>]*>/i.test(source)) errors.push(`${relative}: image missing alt attribute`);

  const ids = new Set([...source.matchAll(/\bid=["']([^"']+)["']/gi)].map((match) => match[1]));
  for (const match of source.matchAll(/\b(?:href|src)=["']([^"']+)["']/gi)) {
    const value = match[1].trim();
    if (!value || /^(?:https?:|mailto:|tel:|data:|javascript:|#)/i.test(value)) {
      if (value.startsWith("#") && value.length > 1 && !ids.has(decodeURIComponent(value.slice(1)))) {
        errors.push(`${relative}: missing fragment target ${value}`);
      }
      continue;
    }
    const [pathname, fragment] = value.split("#", 2);
    if (!pathname) continue;
    const target = path.resolve(path.dirname(file), decodeURIComponent(pathname.split("?")[0]));
    try {
      await access(target);
      if (fragment && target.endsWith(".html")) {
        const targetSource = await readFile(target, "utf8");
        const targetIds = new Set([...targetSource.matchAll(/\bid=["']([^"']+)["']/gi)].map((item) => item[1]));
        if (!targetIds.has(decodeURIComponent(fragment))) errors.push(`${relative}: ${value} points to a missing fragment`);
      }
    } catch {
      errors.push(`${relative}: broken local reference ${value}`);
    }
  }
}

// PR7D release gate: verify the principal restaurant and hospitality workspaces
// are present in the same public-site artifact, not merely linked from navigation.
const requiredWorkspaces = [
  ["billing-pos.html", "Billing POS"],
  ["waiter-pos.html", "Waiter POS"],
  ["kitchen-pos.html", "Kitchen POS"],
  ["master-pos.html", "Master POS"],
  ["online-orders.html", "Online Orders"],
  ["hotel-dashboard.html", "Hotel Room Dashboard"],
  ["hotel-guest-portal.html", "Hotel Guest Portal"],
  ["hotel-guest-portal-settings.html", "Guest Portal Settings"],
  ["hotel-master-pos.html", "Hotel administration overview"],
  ["hotel-inventory.html", "Inventory & Advanced Operations"],
  ["reports.html", "Reports & Analytics"],
  ["payroll.html", "Payroll Management"],
];
for (const [name, heading] of requiredWorkspaces) {
  const file = path.join(root, name);
  try {
    const source = await readFile(file, "utf8");
    if (!/<title>\s*[^<]+<\/title>/i.test(source)) errors.push(`${name}: release workspace is missing its page title`);
    if (!source.includes(heading)) errors.push(`${name}: expected workspace heading/content is missing`);
    if (name === "reports.html") {
      if (!source.includes('data-reports')) errors.push("reports.html: Reports & Analytics mount point is missing");
      if (!/type=["']module["']\s+src=["']reports\.js["']/i.test(source)) errors.push("reports.html: reports.js module entry point is missing");
    }
  } catch {
    errors.push(`${name}: required release workspace is missing from the public-site artifact`);
  }
}

try {
  const cname = (await readFile(path.join(root, "CNAME"), "utf8")).trim();
  if (cname !== "funtastikpos.co.in") errors.push("CNAME does not match funtastikpos.co.in");
} catch {
  errors.push("CNAME file is missing");
}


const pr7Pages = ["onboarding.html", "downloads.html", "help.html", "terms.html", "account-deletion.html", "public-site.css", "help-search.js"];
for (const name of pr7Pages) {
  try { await access(path.join(root, name)); }
  catch { errors.push(`PR7 public resource is missing: ${name}`); }
}
for (const name of ["onboarding.html", "downloads.html", "help.html", "terms.html", "account-deletion.html"]) {
  try {
    const source = await readFile(path.join(root, name), "utf8");
    if (!/<main[\\s>]/i.test(source)) errors.push(`${name}: semantic main landmark is missing`);
    if (!/<nav[^>]+aria-label=/i.test(source)) errors.push(`${name}: accessible navigation label is missing`);
    if (!source.includes("public-site.css")) errors.push(`${name}: shared public design system is missing`);
  } catch { /* already reported above */ }
}
const homepage = await readFile(path.join(root, "index.html"), "utf8");
if (/₹\\s*\\d+\\s*(?:per month|\\/month)/i.test(homepage) || /subscribe separately|combined plan/i.test(homepage)) {
  errors.push("index.html: obsolete paid subscription messaging remains on the public homepage");
}
if (!/permanently free|free to use|software workspaces are free/i.test(homepage)) {
  errors.push("index.html: clear free-access statement is missing");
}
const downloadPage = await readFile(path.join(root, "downloads.html"), "utf8");
if (!downloadPage.includes("Production package not yet published")) errors.push("downloads.html: unverified release status must be explicit");
if (!downloadPage.includes("android-production-release.yml")) errors.push("downloads.html: production release workflow link is missing");
const helpPage = await readFile(path.join(root, "help.html"), "utf8");
if (!helpPage.includes("help-search.js")) errors.push("help.html: searchable help script is missing");

if (errors.length) {
  console.error("Public website validation failed:");
  for (const error of errors) console.error(` - ${error}`);
  process.exitCode = 1;
} else {
  console.log(`Public website validation passed: ${htmlFiles.length} HTML pages, local links/assets, metadata, image alt text and custom domain.`);
}
