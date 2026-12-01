// Refuses a build whose wrapper relies on Excalidraw internals or on props the
// installed release no longer has. build.mjs runs it before bundling, both for
// local builds and in-app updates, so an incompatible release never replaces a
// working editor.
import { access, readFile } from "node:fs/promises";
import path from "node:path";

export const marker = "Compatibility check failed:";
const publicImports = new Set(["@excalidraw/excalidraw", "@excalidraw/excalidraw/index.css"]);
const classPattern = /\.(-?[_a-zA-Z][\w-]*)/g;

export async function checkCompatibility(root) {
  const upstream = path.join(root, "node_modules/@excalidraw/excalidraw");
  const read = (file) => readFile(path.join(root, file), "utf8");
  const [bootstrap, jsx, html] = await Promise.all(["bootstrap.js", "editor.jsx", "index.html"].map(read));
  const css = (await read("editor.css")).replace(/\/\*[\s\S]*?\*\//g, "");
  const problems = [];

  // Only the package's public entry points; deep paths move between releases.
  for (const [file, text] of [["bootstrap.js", bootstrap], ["editor.jsx", jsx], ["editor.css", css]]) {
    for (const [, spec] of text.matchAll(/(?:\bfrom|\bimport|@import)\s*\(?\s*["']([^"']+)["']/g)) {
      if (spec.startsWith("@excalidraw/") && !publicImports.has(spec)) {
        problems.push(`${file} imports ${spec}, which is not a public Excalidraw entry point.`);
      }
    }
  }

  // CSS may style only this wrapper's own elements, plus CSS variables on .excalidraw.
  const own = new Set(
    [...jsx.matchAll(/className=["']([^"']+)["']/g), ...html.matchAll(/class=["']([^"']+)["']/g)]
      .flatMap(([, names]) => names.split(/\s+/)));
  for (const [, selector, body] of css.matchAll(/([^{}@]+)\{([^{}]*)\}/g)) {
    const classes = [...selector.matchAll(classPattern)].map(([, name]) => name);
    const foreign = classes.find((name) => name !== "excalidraw" && !own.has(name));
    if (foreign) {
      problems.push(`editor.css styles .${foreign}, which this wrapper does not render. ` +
        "Style Excalidraw through CSS variables on .excalidraw instead.");
    } else if (classes.includes("excalidraw") &&
               body.split(";").some((rule) => rule.trim() && !rule.trim().startsWith("--"))) {
      problems.push(`editor.css sets more than CSS variables on .excalidraw (${selector.trim()}).`);
    }
  }

  // Every prop passed to <Excalidraw> must still exist in the release's types.
  const props = [...(jsx.match(/<Excalidraw\b([\s\S]*?)\/>/)?.[1] ?? "").matchAll(/\s([A-Za-z]\w*)=\{/g)]
    .map(([, name]) => name);
  const { types } = JSON.parse(await readFile(path.join(upstream, "package.json"), "utf8"));
  const declared = await readFile(path.join(upstream, path.dirname(types ?? "."), "types.d.ts"), "utf8")
    .then(memberNames).catch(() => null);
  if (!declared) {
    problems.push("The release's ExcalidrawProps type could not be found, so the editor's props could not be verified.");
  } else {
    for (const prop of props.filter((name) => !declared.has(name))) {
      problems.push(`<Excalidraw ${prop}> is no longer a prop in this release.`);
    }
  }

  // build.mjs copies the fonts from this path.
  await access(path.join(upstream, "dist/prod/fonts")).catch(() =>
    problems.push("The release no longer ships fonts at dist/prod/fonts."));

  if (problems.length) throw new Error([marker, ...problems.map((problem) => "- " + problem)].join("\n"));
}

function memberNames(source) {
  // tsc emits one top-level member per line at four spaces of indentation.
  const body = /interface ExcalidrawProps\s*\{\n([\s\S]*?)\n\}/.exec(source)?.[1] ?? "";
  const names = new Set([...body.matchAll(/^ {4}(?:readonly )?([A-Za-z_]\w*)\??[:(]/gm)].map(([, name]) => name));
  return names.size ? names : null;
}
