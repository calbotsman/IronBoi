#!/usr/bin/env node
// Renders the App Store frames: frames.json + frame.css + raw captures -> PNG.
//   node docs/app-store/screenshots/2026-12-02/layout/render.mjs [frame-id ...]
// Needs Google Chrome (or set CHROME=/path/to/chrome). No npm packages.
import { execFileSync } from "node:child_process";
import { mkdirSync, readFileSync, writeFileSync, rmSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const root = resolve(here, "..");
const spec = JSON.parse(readFileSync(join(here, "frames.json"), "utf8"));
const chrome = process.env.CHROME || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";
const only = process.argv.slice(2);
const esc = (s) => String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;");
const tmp = join(here, ".tmp");
mkdirSync(tmp, { recursive: true });
mkdirSync(join(root, "frames"), { recursive: true });

for (const f of spec.frames) {
  if (only.length && !only.includes(f.id)) continue;
  const vars = [
    f.deviceTop != null ? `--device-top:${f.deviceTop}px` : "",
    f.deviceWidth != null ? `--device-width:${f.deviceWidth}px` : "",
    f.foot != null ? `--foot:${f.foot}px` : "",
  ].filter(Boolean).join(";");
  const html = `<!doctype html><meta charset="utf-8">
<link rel="stylesheet" href="${pathToFileURL(join(here, "frame.css"))}">
<body style="${vars}">
<div class="head"><div class="label">${esc(f.label)}</div>
<h1 class="headline">${esc(f.headline).replace(/\n/g, "<br>")}</h1>
${f.support ? `<p class="support">${esc(f.support)}</p>` : ""}</div>
<div class="device"><img src="${pathToFileURL(join(root, f.capture))}"></div>
<div class="foot"></div>
</body>`;
  const page = join(tmp, `${f.id}.html`);
  const out = join(root, "frames", `${f.id}.png`);
  writeFileSync(page, html);
  execFileSync(chrome, [
    "--headless=new", `--user-data-dir=${join(tmp, "profile")}`, "--no-first-run", "--disable-gpu", "--hide-scrollbars", "--force-device-scale-factor=1",
    `--window-size=${spec.width},${spec.height}`, `--screenshot=${out}`, pathToFileURL(page).href,
  ], { stdio: "ignore" });
  console.log(out);
}
rmSync(tmp, { recursive: true, force: true });
