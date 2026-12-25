#!/usr/bin/env node
// Writes the parts of the website that come from the app's own files:
//   help/index.html            from Passwards/Help/PasswardsHelp.md (the same file the app shows)
//   the questions in index.html from that file's "Questions and Answers"
//   assets/data/words.json     from the word list the generator uses
// Run it after the Help changes:  node website/build.mjs
// It needs no packages. The rules for splitting the file are those of HelpLibrary.swift.
import { readFileSync, writeFileSync, mkdirSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const repo = join(here, "..");
const markdown = readFileSync(join(repo, "Passwards/Help/PasswardsHelp.md"), "utf8");

// ---------- Reading the file ----------

/** The same rule as GitHub's heading links, and as HelpLibrary.slug. */
const slug = (text) => [...text.toLowerCase()].map((char) => /[\p{L}\p{N}]/u.test(char) ? char : char === " " || char === "-" ? "-" : "").join("");

const escapeHTML = (text) => text.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");

/** Bold, italics, code and links. `link` turns a target into an href. */
function inline(text, link) {
  const kept = [];
  const keep = (html) => `\u0000${kept.push(html) - 1}\u0000`;
  let html = escapeHTML(text)
    .replace(/`([^`]+)`/g, (_, code) => keep(`<code>${code}</code>`))
    .replace(/\[([^\]]+)\]\(([^)\s]+)\)/g, (_, label, target) => keep(`<a href="${link(target)}"${target.startsWith("#") ? "" : ' rel="noopener"'}>${label}</a>`))
    .replace(/\*\*([^*]+)\*\*/g, "<strong>$1</strong>")
    .replace(/(^|[^*\w])\*([^*\s][^*]*)\*(?!\w)/g, "$1<em>$2</em>");
  return html.replace(/\u0000(\d+)\u0000/g, (_, index) => kept[index]).replace(/\u0000(\d+)\u0000/g, (_, index) => kept[index]);
}
const plain = (text) => text.replace(/`([^`]+)`/g, "$1").replace(/\[([^\]]+)\]\([^)]+\)/g, "$1").replace(/\*\*([^*]+)\*\*/g, "$1");

function readLibrary(source) {
  const groups = [];
  const used = new Set();
  let group = "Help";
  let title = null;
  let body = [];
  let inCode = false;

  const finish = () => {
    if (title !== null) {
      let id = slug(title);
      for (let number = 2; used.has(id); number++) id = `${slug(title)}-${number}`;
      used.add(id);
      const article = { id, title, group, blocks: readBlocks(body) };
      (groups.find((entry) => entry.name === group) ?? groups[groups.push({ name: group, articles: [] }) - 1]).articles.push(article);
    }
    title = null;
    body = [];
  };

  for (const raw of source.split("\n")) {
    const line = raw.trim();
    if (line.startsWith("```")) inCode = !inCode;
    const marker = !inCode && line.startsWith("<!--") && line.endsWith("-->") && line.includes("GROUP:") ? line.slice(line.indexOf("GROUP:") + 6, -3).trim() : null;
    if (marker) { finish(); group = marker; }
    else if (!inCode && line.startsWith("# ")) { finish(); title = line.slice(2); }
    else body.push(raw);
  }
  finish();
  return groups;
}

function readBlocks(lines) {
  const blocks = [];
  let paragraph = [];
  let callout = [];
  let paragraphIndented = false;
  const flush = () => {
    if (paragraph.length) blocks.push({ kind: "paragraph", text: paragraph.join(" "), indented: paragraphIndented });
    if (callout.length) blocks.push({ kind: "callout", text: callout.join(" ") });
    paragraph = [];
    callout = [];
  };

  for (let index = 0; index < lines.length;) {
    const raw = lines[index++];
    const line = raw.trim();
    const indent = raw.length - raw.trimStart().length;
    if (line.startsWith(">")) {
      if (paragraph.length) flush();
      callout.push(line.slice(1).trim());
      continue;
    }
    if (callout.length) flush();

    const heading = /^(#{1,3}) (.*)$/.exec(line);
    const numbered = /^(\d+)\. (.*)$/.exec(line);
    if (!line) flush();
    else if (line.startsWith("```")) {
      flush();
      const code = [];
      while (index < lines.length && !lines[index].trim().startsWith("```")) {
        const own = lines[index].length - lines[index].trimStart().length;
        code.push(lines[index++].slice(Math.min(indent, own)));
      }
      index++;
      blocks.push({ kind: "code", text: code.join("\n"), indented: indent >= 2 });
    } else if (line === "---" || line === "***") { flush(); blocks.push({ kind: "divider" }); }
    else if (line.startsWith("|")) {
      flush();
      const rows = [line];
      while (index < lines.length && lines[index].trim().startsWith("|")) rows.push(lines[index++].trim());
      const cells = (row) => row.replace(/^\|+|\|+$/g, "").split("|").map((cell) => cell.trim());
      if (rows.length >= 2) blocks.push({ kind: "table", headers: cells(rows[0]), rows: rows.slice(2).map(cells) });
    } else if (heading) { flush(); blocks.push({ kind: "heading", level: Math.max(heading[1].length, 2), text: heading[2] }); }
    else if (line.startsWith("- ") || line.startsWith("* ")) { flush(); blocks.push({ kind: "bullet", text: line.slice(2), indented: indent >= 2 }); }
    else if (numbered) { flush(); blocks.push({ kind: "numbered", number: Number(numbered[1]), text: numbered[2], indented: indent >= 2 }); }
    else {
      if (!paragraph.length) paragraphIndented = indent >= 2;
      paragraph.push(line);
    }
  }
  flush();
  return blocks;
}

function blockText(block) {
  if (block.kind === "table") return [block.headers, ...block.rows].flat().map(plain).join(" ");
  return block.kind === "divider" ? "" : block.kind === "code" ? block.text : plain(block.text);
}

// ---------- Writing HTML ----------

const groups = readLibrary(markdown);
const articles = groups.flatMap((entry) => entry.articles);

// Where a link inside the file leads: an article, or the first heading with that name.
const anchors = new Map(articles.map((article) => [article.id, article.id]));
for (const article of articles) {
  for (const block of article.blocks) {
    if (block.kind !== "heading") continue;
    const name = slug(plain(block.text));
    if (anchors.has(name)) block.anchor = `${article.id}--${name}`; // taken: still gets an id of its own
    else { block.anchor = name; anchors.set(name, name); }
  }
}
const broken = [];
const linkFrom = (prefix) => (target) => {
  if (!target.startsWith("#")) return target; // already escaped by inline()
  if (!anchors.has(target.slice(1))) broken.push(target);
  return `${prefix}${target}`;
};

function renderBlocks(blocks, link, { headingIDs = true } = {}) {
  const html = [];
  for (let index = 0; index < blocks.length; index++) {
    const block = blocks[index];
    if (block.kind === "bullet" || block.kind === "numbered") {
      // A list item owns the indented blocks under it.
      const tag = block.kind === "bullet" ? "ul" : "ol";
      const items = [];
      while (index < blocks.length && blocks[index].kind === block.kind && (!items.length || !blocks[index].indented)) {
        const item = blocks[index++];
        const inner = [];
        while (index < blocks.length && blocks[index].indented) inner.push(blocks[index++]);
        const nested = inner.length ? renderBlocks(inner.map((entry) => ({ ...entry, indented: false })), link, { headingIDs }) : "";
        items.push(`<li${item.kind === "numbered" ? ` value="${item.number}"` : ""}>${inline(item.text, link)}${nested}</li>`);
      }
      index--;
      html.push(`<${tag}>${items.join("")}</${tag}>`);
    } else if (block.kind === "heading") {
      html.push(`<h${block.level + 1}${headingIDs ? ` id="${block.anchor}"` : ""}>${inline(block.text, link)}</h${block.level + 1}>`);
    } else if (block.kind === "paragraph") html.push(`<p>${inline(block.text, link)}</p>`);
    else if (block.kind === "callout") html.push(`<p class="callout">${inline(block.text, link)}</p>`);
    else if (block.kind === "code") html.push(`<pre><code>${escapeHTML(block.text)}</code></pre>`);
    else if (block.kind === "divider") html.push("<hr>");
    else if (block.kind === "table") {
      html.push(`<div class="table"><table><thead><tr>${block.headers.map((cell) => `<th scope="col">${inline(cell, link)}</th>`).join("")}</tr></thead><tbody>${
        block.rows.map((row) => `<tr>${row.map((cell) => `<td>${inline(cell, link)}</td>`).join("")}</tr>`).join("")}</tbody></table></div>`);
    }
  }
  return html.join("\n");
}

const inHelp = linkFrom("");
const helpNav = groups.map((entry) => `
      <section>
        <h2>${escapeHTML(entry.name)}</h2>
        <ul>${entry.articles.map((article) => `<li><a href="#${article.id}">${escapeHTML(article.title)}</a></li>`).join("")}</ul>
      </section>`).join("");

const helpArticles = articles.map((article, index) => {
  const previous = articles[index - 1];
  const next = articles[index + 1];
  return `
    <article class="article" id="${article.id}" data-title="${escapeHTML(article.title)}">
      <p class="article-group">${escapeHTML(article.group)}</p>
      <h1>${escapeHTML(article.title)}</h1>
${renderBlocks(article.blocks, inHelp)}
      <nav class="article-next" aria-label="More articles">
        ${previous ? `<a href="#${previous.id}" rel="prev"><span>Before this</span>${escapeHTML(previous.title)}</a>` : "<span></span>"}
        ${next ? `<a href="#${next.id}" rel="next"><span>After this</span>${escapeHTML(next.title)}</a>` : ""}
      </nav>
    </article>`;
}).join("\n");

const searchIndex = articles.map((article) => ({ id: article.id, title: article.title, text: article.blocks.map(blockText).join(" ") }));

const helpPage = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>Passwards Help</title>
<meta name="description" content="How to use Passwards on your Mac and iPhone: setting up, everyday use, your browser, security, backups and the developer tools.">
<meta http-equiv="Content-Security-Policy" content="default-src 'self'; img-src 'self' data:; style-src 'self' 'unsafe-inline'; base-uri 'none'; form-action 'none'">
<link rel="icon" href="../assets/img/icon-64.png" type="image/png">
<link rel="apple-touch-icon" href="../assets/img/icon-180.png">
<link rel="preload" href="../assets/fonts/Fredoka.ttf" as="font" type="font/ttf" crossorigin>
<link rel="preload" href="../assets/fonts/DMSans.ttf" as="font" type="font/ttf" crossorigin>
<link rel="stylesheet" href="../assets/css/base.css">
<link rel="stylesheet" href="../assets/css/help.css">
<script src="../assets/js/theme.js"></script>
<script type="module" src="../assets/js/help.js"></script>
</head>
<body>
<!-- Written by website/build.mjs from Passwards/Help/PasswardsHelp.md. Change that file, not this one. -->
<nav class="nav" aria-label="Main">
  <a class="nav-brand" href="../"><img src="../assets/img/icon-180.png" alt="" width="34" height="34">Passwards</a>
  <ul class="nav-links" id="nav-links">
    <li><a href="../#keys">Security</a></li>
    <li><a href="../#everyday">Every day</a></li>
    <li><a href="../#watchtower">Watchtower</a></li>
    <li><a href="../#devices">iPhone</a></li>
    <li><a href="../#developers">Developers</a></li>
    <li><a href="./" aria-current="page">Help</a></li>
  </ul>
  <button class="icon-btn theme-btn" type="button" aria-label="Switch between light and dark">
    <svg class="sun" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><circle cx="12" cy="12" r="4.2"/><path d="M12 2.5v2.2M12 19.3v2.2M2.5 12h2.2M19.3 12h2.2M5.3 5.3l1.6 1.6M17.1 17.1l1.6 1.6M5.3 18.7l1.6-1.6M17.1 6.9l1.6-1.6"/></svg>
    <svg class="moon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M20 14.5A8.5 8.5 0 0 1 9.5 4a8.5 8.5 0 1 0 10.5 10.5Z"/></svg>
  </button>
  <a class="btn btn-primary btn-small" href="../#get">Get Passwards</a>
  <button class="icon-btn nav-menu-btn" type="button" aria-label="Menu" aria-expanded="false" aria-controls="nav-links">
    <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><path d="M4 7h16M4 12h16M4 17h16"/></svg>
  </button>
</nav>

<div class="help wrap">
  <aside class="help-side">
    <label class="help-search">
      <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" aria-hidden="true"><circle cx="11" cy="11" r="6.5"/><path d="m16 16 4.5 4.5"/></svg>
      <span class="visually-hidden">Search the Help</span>
      <input type="search" placeholder="Search the Help" autocomplete="off" data-help-search>
    </label>
    <div class="help-results" data-help-results hidden></div>
    <nav class="help-nav" aria-label="Help articles" data-help-nav>${helpNav}
    </nav>
  </aside>
  <main class="help-main" id="main">
${helpArticles}
  </main>
</div>

<footer class="footer">
  <div class="wrap">
    <div class="footer-top">
      <div class="footer-brand"><img src="../assets/img/icon-180.png" alt="" width="40" height="40">Passwards</div>
      <nav aria-label="Footer">
        <a href="../">Home</a>
        <a href="#how-your-data-is-protected">How your data is protected</a>
        <a href="#keyboard-shortcuts">Keyboard shortcuts</a>
        <a href="https://github.com/kodkode/Passwards" rel="noopener">Source on GitHub</a>
      </nav>
    </div>
    <div class="footer-notes"><p>This is the same Help that the Mac app shows under Help in the menu bar.</p></div>
  </div>
</footer>
<script type="application/json" id="help-index">${JSON.stringify(searchIndex).replace(/</g, "\\u003c")}</script>
</body>
</html>
`;

// ---------- The questions on the home page ----------

const questions = articles.find((article) => article.id === "questions-and-answers");
if (!questions) throw new Error('The Help has no "Questions and Answers" article.');
const fromHome = linkFrom("help/");
const faq = [];
for (const block of questions.blocks) {
  if (block.kind === "heading") faq.push({ question: block.text, blocks: [] });
  else faq.at(-1)?.blocks.push(block);
}
const faqHTML = faq.map((entry) => `      <details>
        <summary>${inline(entry.question, fromHome)}</summary>
        <div>${renderBlocks(entry.blocks, fromHome, { headingIDs: false })}</div>
      </details>`).join("\n");

const homePath = join(here, "index.html");
const home = readFileSync(homePath, "utf8");
const faqSlot = /(<!-- FAQ:START[^>]*-->)[\s\S]*?(<!-- FAQ:END -->)/;
if (!faqSlot.test(home)) throw new Error("index.html has lost its FAQ:START / FAQ:END comments.");

// ---------- The word list of the generator ----------

const words = readFileSync(join(repo, "Packages/PasswardsCore/Sources/PasswardsCore/Resources/eff_large_wordlist.txt"), "utf8")
  .split("\n").map((line) => line.split("\t")[1]?.trim()).filter(Boolean);
if (words.length !== 7776) throw new Error(`Expected 7776 words, found ${words.length}.`);

if (broken.length) {
  console.error(`Links in the Help that lead nowhere: ${[...new Set(broken)].join(", ")}`);
  process.exit(1);
}

mkdirSync(join(here, "help"), { recursive: true });
mkdirSync(join(here, "assets/data"), { recursive: true });
writeFileSync(join(here, "help/index.html"), helpPage);
writeFileSync(homePath, home.replace(faqSlot, (_, start, end) => `${start}\n${faqHTML}\n${end}`));
writeFileSync(join(here, "assets/data/words.json"), JSON.stringify(words));
console.log(`Help: ${articles.length} articles in ${groups.length} groups. Questions: ${faq.length}. Words: ${words.length}.`);
