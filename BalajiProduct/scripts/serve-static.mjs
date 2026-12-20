import http from "node:http";
import { readFile } from "node:fs/promises";
import { extname, resolve, sep } from "node:path";
import { fileURLToPath } from "node:url";
import {mkdtemp} from "node:fs/promises";
import {tmpdir} from "node:os";
import {execFileSync} from "node:child_process";
const root = resolve(await mkdtemp(resolve(tmpdir(), "pages-")), "site");
execFileSync(process.execPath, [fileURLToPath(new URL("../../ops/package-pages.mjs", import.meta.url)), root]);
const types = { ".html":"text/html; charset=utf-8", ".js":"text/javascript; charset=utf-8", ".css":"text/css; charset=utf-8", ".json":"application/json; charset=utf-8", ".webp":"image/webp", ".png":"image/png", ".svg":"image/svg+xml" };
http.createServer(async (req,res) => {
  try {
    const pathname = decodeURIComponent(new URL(req.url, "http://localhost").pathname);
    const file = resolve(root, "." + pathname.replace(/^\/BalajiProduct\//, "/"));
    if (file !== root && !file.startsWith(root + sep)) { res.writeHead(403).end(); return; }
    const body = await readFile(file);
    res.writeHead(200, { "Content-Type": types[extname(file)] || "application/octet-stream", "Cache-Control":"no-store" });
    res.end(body);
  } catch { res.writeHead(404).end("Not found"); }
}).listen(4173, "127.0.0.1");
