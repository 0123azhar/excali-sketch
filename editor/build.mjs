import { build } from "esbuild";
import { checkCompatibility } from "./check.mjs";
import { cp, mkdir, readdir, readFile, writeFile } from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.dirname(fileURLToPath(import.meta.url));
const upstream = path.join(root, "node_modules/@excalidraw/excalidraw");
const { version } = JSON.parse(await readFile(path.join(upstream, "package.json"), "utf8"));
const output = path.join(root, "web");

try {
  await checkCompatibility(root);
} catch (error) {
  console.error(error.message);
  process.exit(1);
}

const result = await build({
  absWorkingDir: root,
  entryPoints: ["bootstrap.js"],
  bundle: true,
  minify: true,
  splitting: true,
  format: "esm",
  platform: "browser",
  conditions: ["production"],
  target: ["safari17", "chrome120", "firefox121"],
  outdir: "web",
  entryNames: "assets/[name]-[hash]",
  chunkNames: "assets/chunk-[hash]",
  assetNames: "assets/[name]-[hash]",
  loader: { ".woff2": "file", ".woff": "file", ".ttf": "file", ".svg": "file", ".png": "file" },
  define: { "process.env.NODE_ENV": JSON.stringify("production") },
  legalComments: "external",
  metafile: true
});
const entry = Object.entries(result.metafile.outputs)
  .find(([, metadata]) => metadata.entryPoint === "bootstrap.js");
if (!entry || !entry[1].cssBundle) throw new Error("Editor JavaScript or stylesheet is missing");
const script = path.relative("web", entry[0]);
const style = path.relative("web", entry[1].cssBundle);

await mkdir(output, { recursive: true });
const fonts = path.join(upstream, "dist/prod/fonts");
await cp(fonts, path.join(output, "fonts"), { recursive: true });
const html = await readFile(path.join(root, "index.html"), "utf8");
await writeFile(path.join(output, "index.html"), html.replace("{{script}}", script).replace("{{style}}", style));
await writeFile(path.join(output, "release.json"), JSON.stringify({ version, script, style }));

const { packages } = JSON.parse(await readFile(path.join(root, "package-lock.json"), "utf8"));
for (const [directory, metadata] of Object.entries(packages)) {
  if (!directory.startsWith("node_modules/")) continue;
  const source = path.join(root, directory);
  const entries = await readdir(source, { withFileTypes: true }).catch((error) => {
    if (error.code === "ENOENT" && metadata.optional) return [];
    throw error;
  });
  const notices = entries.filter((entry) => entry.isFile() && /^(licen[sc]e|copying|notice)([.-]|$)/i.test(entry.name));
  if (notices.length === 0) continue;
  const destination = path.join(output, "licenses", directory.replaceAll("node_modules/", ""));
  await mkdir(destination, { recursive: true });
  for (const notice of notices) await cp(path.join(source, notice.name), path.join(destination, notice.name));
}
