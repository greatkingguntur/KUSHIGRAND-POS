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

try {
  const config = await readFile(path.join(root, "supabase-config.js"), "utf8");
  if (!config.includes('https://fviuwzfjaajlcpumocct.supabase.co')) {
    errors.push("Supabase browser URL does not match the configured production project");
  }
} catch {
  errors.push("Supabase browser configuration is missing");
}

try {
  const cname = (await readFile(path.join(root, "CNAME"), "utf8")).trim();
  if (cname !== "funtastikpos.co.in") errors.push("CNAME does not match funtastikpos.co.in");
} catch {
  errors.push("CNAME file is missing");
}

if (errors.length) {
  console.error("Public website validation failed:");
  for (const error of errors) console.error(` - ${error}`);
  process.exitCode = 1;
} else {
  console.log(`Public website validation passed: ${htmlFiles.length} HTML pages, local links/assets, metadata, image alt text and custom domain.`);
}
