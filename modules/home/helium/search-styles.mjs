// Turns the patched Stylus's managed-styles.json into page scripts for Search,
// run by ./search-styles.nix. Search cannot load that Stylus build to follow
// rebuilds (see search-styles.nix), but it does run your own page scripts from
// a folder. Each userstyle is therefore compiled here as Stylus compiles it,
// with the same less release, then cut into its @-moz-document sections. The
// page script it becomes applies the sections that match the page by Stylus's
// rules, as a stylesheet adopted by the document.
//
// Usage: node search-styles.mjs <less module> <managed-styles.json> <youtube-favicon.js> <youtube dir> <file prefix> <out>
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";

const [lessModule, stylesPath, faviconPath, youtubeDir, prefix, out] = process.argv.slice(2);
const { default: less } = await import(lessModule);

// Search skips a script over 1 MiB (UserScripts.sizeLimit).
const SIZE_LIMIT = 1_048_576;
// What Stylus counts as no code at all (STYLE_CODE_EMPTY_RE in its worker).
const EMPTY = /\s+|\/\*([^*]+|\*(?!\/))*(\*\/|$)|@namespace[^;]+;|@charset[^;]+;/iuy;
const KINDS = {
  domain: "domains",
  "url-prefix": "urlPrefixes",
  url: "urls",
  regexp: "regexps",
};

function isEmpty(code) {
  EMPTY.lastIndex = 0;
  let end = 0;
  while (EMPTY.exec(code) && (end = EMPTY.lastIndex) !== code.length);
  return end === code.length;
}

// Stylus's simplifyUsercssVars: a select's chosen option stands for its value,
// a number carries its unit.
function lessVars(vars) {
  const result = {};
  for (const [name, variable] of Object.entries(vars ?? {})) {
    let value = variable.value ?? variable.default;
    if (["select", "dropdown", "image"].includes(variable.type)) {
      const option = variable.options.find((candidate) => candidate.name === value);
      if (!option) throw new Error(`${name}: no option named ${value}`);
      value = option.value;
    } else if (["number", "range"].includes(variable.type)) {
      value += variable.units ?? "";
    }
    result[`@${name}`] = value;
  }
  return result;
}

// One quoted CSS string or url() argument, as Stylus reads it: less output
// only has its doubled backslashes undone, plain CSS every escape.
function unquote(raw, fromLess) {
  const quote = raw[0];
  if (quote !== '"' && quote !== "'") return raw.trim();
  const body = raw.slice(1, -1);
  if (fromLess) return body.replace(/\\\\/g, "\\");
  return body.replace(/\\([0-9a-fA-F]{1,6}\s?|[^])/g, (_, escape) =>
    /^[0-9a-fA-F]/.test(escape)
      ? String.fromCodePoint(Number.parseInt(escape, 16))
      : escape,
  );
}

// Index just past the string or comment at `at`, or `at` when there is none.
function skipQuoted(css, at) {
  const char = css[at];
  if (char === "/" && css[at + 1] === "*") {
    const end = css.indexOf("*/", at + 2);
    return end < 0 ? css.length : end + 2;
  }
  if (char !== '"' && char !== "'") return at;
  let index = at + 1;
  while (index < css.length && css[index] !== char) {
    index += css[index] === "\\" ? 2 : 1;
  }
  return index + 1;
}

function documentConditions(prelude, fromLess) {
  const section = {};
  const rule =
    /\s*(domain|url-prefix|url|regexp)\(\s*("(?:[^"\\]|\\[^])*"|'(?:[^'\\]|\\[^])*'|[^)]*?)\s*\)\s*(?:,|$)/giy;
  let match;
  let end = 0;
  while ((match = rule.exec(prelude))) {
    (section[KINDS[match[1].toLowerCase()]] ??= []).push(unquote(match[2], fromLess));
    end = rule.lastIndex;
  }
  if (end !== prelude.length || !end) {
    throw new Error(`unreadable @-moz-document conditions: ${prelude}`);
  }
  return section;
}

// Global code and @-moz-document blocks at the top level, as Stylus keeps
// them: a section per block with its conditions, and the code between them
// as sections that apply everywhere.
function sections(css, fromLess) {
  const found = [];
  const global = (code) => {
    if (!isEmpty(code)) found.push({ code: code.trim() });
  };
  let depth = 0;
  let from = 0;
  let index = 0;
  while (index < css.length) {
    const skipped = skipQuoted(css, index);
    if (skipped !== index) {
      index = skipped;
      continue;
    }
    const char = css[index];
    if (char === "{") depth++;
    else if (char === "}") depth--;
    else if (depth === 0 && css.startsWith("@-moz-document", index)) {
      global(css.slice(from, index));
      const open = css.indexOf("{", index);
      const section = documentConditions(css.slice(index + 14, open).trim(), fromLess);
      let level = 1;
      let cursor = open + 1;
      while (level) {
        if (cursor >= css.length) throw new Error("unclosed @-moz-document block");
        const next = skipQuoted(css, cursor);
        if (next !== cursor) {
          cursor = next;
          continue;
        }
        if (css[cursor] === "{") level++;
        else if (css[cursor] === "}") level--;
        cursor++;
      }
      section.code = css.slice(open + 1, cursor - 1).trim();
      if (!isEmpty(section.code)) found.push(section);
      index = from = cursor;
      continue;
    }
    index++;
  }
  global(css.slice(from));
  return found;
}

// Where Search should put the script. Each condition is narrowed to the
// sites it can match: a domain with its subdomains, the host of a URL or URL
// prefix, the literal host a regexp starts with. Anything wider, or a section
// with no conditions, puts it on every site; the check in the script then
// decides as Stylus would. A URL prefix or regexp that stops mid-host would
// also match longer hosts; those are left out.
const ALL = "*://*/*";
const HOST = /^[a-z0-9-]+(?:\.[a-z0-9-]+)+$/;
const REGEXP_HOST = /^https?\??:(?:\\?\/){2}((?:[a-z0-9-]|\\\.)+)(?=\\?\/|\(|\$|$)/;

function urlHost(address) {
  let parsed;
  try {
    parsed = new URL(address);
  } catch {
    return null;
  }
  return /^https?:$/.test(parsed.protocol) ? parsed.hostname : null;
}

function matches(list) {
  const patterns = new Set();
  for (const section of list) {
    const hosts = [
      ...(section.urlPrefixes ?? []).map(urlHost),
      ...(section.urls ?? []).map(urlHost),
      ...(section.regexps ?? []).map((pattern) => REGEXP_HOST.exec(pattern)?.[1].replaceAll("\\.", ".")),
    ];
    const domains = (section.domains ?? []).map((domain) => domain.toLowerCase());
    if (!hosts.length && !domains.length) return [ALL];
    if (![...hosts, ...domains].every((host) => host && HOST.test(host))) return [ALL];
    for (const domain of domains) patterns.add(`*://*.${domain}/*`);
    for (const host of hosts) patterns.add(`*://${host}/*`);
  }
  return [...patterns].sort();
}

// Runs in Search's user-script world at document start, in every frame.
// Stylus's urlMatchSection, then one sheet adopted by the document, which
// sits after every sheet of the page in the cascade as Stylus keeps its own
// last, and which a style-src policy cannot turn away. A page that sets its
// adopted sheets anew drops it, so it is put back once the document is
// parsed and once it has loaded. Sections that depend on more than the host
// are checked again whenever the page changes its address without loading
// another (GitHub's Turbo), as Stylus does.
const runtime = `
const host = location.hostname;
const regexps = new Map(
  SECTIONS.flatMap((section) => section.regexps ?? []).map((pattern) => [pattern, new RegExp("^(" + pattern + ")$")]),
);
const applies = (section, url) =>
  (!section.domains && !section.urlPrefixes && !section.urls && !section.regexps) ||
  section.domains?.some((domain) => host === domain || host.endsWith("." + domain)) ||
  section.urlPrefixes?.some((prefix) => prefix && url.startsWith(prefix)) ||
  section.urls?.some((exact) => exact === url || exact === url.split("#", 1)[0]) ||
  section.regexps?.some((pattern) => regexps.get(pattern).test(url));
const sheet = new CSSStyleSheet();
let applied = "";
const adopt = () => {
  const adopted = document.adoptedStyleSheets;
  if (applied && !adopted.includes(sheet)) document.adoptedStyleSheets = [...adopted, sheet];
};
const update = () => {
  const url = location.href;
  const code = SECTIONS.filter((section) => applies(section, url)).map((section) => section.code).join("\\n");
  if (code === applied) return;
  applied = code;
  sheet.replaceSync(code);
  adopt();
};
update();
document.addEventListener("DOMContentLoaded", adopt, { once: true });
addEventListener("load", adopt, { once: true });
if (SECTIONS.some((section) => section.urlPrefixes || section.urls || section.regexps)) {
  navigation.addEventListener("currententrychange", update);
}
`;

function header(fields) {
  const lines = ["// ==UserScript=="];
  for (const [key, value] of fields) lines.push(`// @${key.padEnd(12)}${value}`.trimEnd());
  lines.push("// ==/UserScript==", "");
  return lines.join("\n");
}

function slug(name) {
  return name.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "");
}

mkdirSync(out, { recursive: true });
const written = [];
function write(name, source) {
  const size = Buffer.byteLength(source);
  if (size > SIZE_LIMIT) throw new Error(`${name} is ${size} bytes; Search skips scripts over ${SIZE_LIMIT}`);
  writeFileSync(join(out, name), source);
  written.push(name);
}

const items = JSON.parse(readFileSync(stylesPath, "utf8")).filter((item) => item.sourceCode && item.enabled !== false);
for (const [position, style] of items.entries()) {
  const { preprocessor, vars } = style.usercssData ?? {};
  const fromLess = preprocessor === "less";
  let css = style.sourceCode;
  if (fromLess) {
    // compileUsercss's preLess, option for option.
    ({ css } = await less.render(css, { math: "parens-division", modifyVars: lessVars(vars) }));
  } else if ((preprocessor && preprocessor !== "default") || Object.keys(vars ?? {}).length) {
    throw new Error(`${style.name}: ${preprocessor ?? "default"} styles with variables are not compiled here`);
  }
  const list = sections(css, fromLess);
  if (!list.length) throw new Error(`${style.name} compiled to no code`);
  for (const section of list) {
    // An adopted sheet ignores @import.
    if (/@import\s/i.test(section.code)) throw new Error(`${style.name} uses @import`);
    // A regexp the page script could not compile would stop the whole style.
    for (const pattern of section.regexps ?? []) new RegExp(`^(${pattern})$`);
  }
  const fields = [
    ["name", style.name],
    ["description", "Helium's Stylus userstyle, compiled by Nix (modules/home/helium/search-styles.nix)"],
    ...matches(list).map((pattern) => ["match", pattern]),
    ["run-at", "document-start"],
  ];
  const source =
    header(fields) +
    `const SECTIONS = ${JSON.stringify(list, null, 1)};\n` +
    runtime;
  write(`${prefix}${String(position + 1).padStart(2, "0")}-${slug(style.name)}.js`, source);
}

// The patched Stylus's YouTube favicon content script, top frame only as there.
write(
  `${prefix}${String(items.length + 1).padStart(2, "0")}-youtube-favicon.js`,
  header([
    ["name", "YouTube favicon"],
    ["description", "Helium's YouTube favicon in the shared accent (modules/home/helium/youtube-favicon.js)"],
    ["match", "*://*.youtube.com/*"],
    ["run-at", "document-start"],
    ["noframes", ""],
  ]) + readFileSync(faviconPath, "utf8"),
);

// Use the same host scope and script as the Helium extension.
const youtube = JSON.parse(readFileSync(join(youtubeDir, "manifest.json"), "utf8"));
const [controls] = youtube.content_scripts;
write(
  `${prefix}${String(items.length + 2).padStart(2, "0")}-youtube-controls.js`,
  header([
    ["name", youtube.name],
    ["description", youtube.description],
    ...controls.matches.map((pattern) => ["match", pattern]),
    ["run-at", "document-start"],
    ["noframes", ""],
  ]) + readFileSync(join(youtubeDir, controls.js[0]), "utf8"),
);

console.log(written.join("\n"));
