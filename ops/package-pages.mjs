import {cp, mkdir, readFile, writeFile, access} from "node:fs/promises";
import {resolve, dirname} from "node:path";
import {fileURLToPath} from "node:url";

const repo = fileURLToPath(new URL("../", import.meta.url));
const out = resolve(process.argv[2]);
await mkdir(out);
await cp(resolve(repo, "BalajiProduct"), out, {recursive:true,
  filter: source => !["node_modules","playwright-report","test-results","tests","scripts","package.json","package-lock.json","playwright.config.mjs","local.config.mjs"].includes(source.split("/").at(-1)) && !source.endsWith(".md")});
const pos = resolve(out, "web/pos");
await mkdir(pos, {recursive:true});
await cp(resolve(repo, "web/pos/js"), resolve(pos,"js"), {recursive:true});
const html = (await readFile(resolve(repo,"web/pos/index.html"),"utf8"))
  .replaceAll("../../BalajiProduct/", "../../");
await writeFile(resolve(pos,"index.html"), html);

// Check each local script, stylesheet, account link and module dependency.
const seen = new Set();
async function verify(file) {
  if (seen.has(file)) return;
  seen.add(file);
  await access(file);
  if (!file.endsWith(".js") && !file.endsWith(".html")) return;
  const source = await readFile(file,"utf8");
  for (const [,path] of source.matchAll(/(?:src=|href=|from\s+|import\s*\()(['"]\.\.?\/[^'"]+['"])/g)) {
    await verify(resolve(dirname(file),path.slice(1,-1).split(/[?#]/)[0]));
  }
}
await verify(resolve(pos,"index.html"));
