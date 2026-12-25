// The Help page: one article at a time, and a search with the same rules as the app's.
import { initChrome } from "./ui.js";

initChrome();

const articles = [...document.querySelectorAll(".article")];
const navLinks = [...document.querySelectorAll("[data-help-nav] a")];
const index = JSON.parse(document.getElementById("help-index").textContent);
const search = document.querySelector("[data-help-search]");
const results = document.querySelector("[data-help-results]");
const nav = document.querySelector("[data-help-nav]");

function show() {
  let target = null;
  try { target = document.getElementById(decodeURIComponent(location.hash.slice(1))); } catch { /* a broken address */ }
  const article = target?.closest(".article") ?? articles[0];
  for (const each of articles) each.toggleAttribute("data-current", each === article);
  for (const link of navLinks) {
    if (link.hash === `#${article.id}`) link.setAttribute("aria-current", "page");
    else link.removeAttribute("aria-current");
  }
  document.title = `${article.dataset.title} – Passwards Help`;
  revealInNav(navLinks.find((link) => link.hasAttribute("aria-current")));
  if (target && target !== article) target.scrollIntoView();
  else scrollTo(0, 0);
}

/** Scrolls only the list of articles, never the page. */
function revealInNav(link) {
  if (!link) return;
  const side = document.querySelector(".help-side");
  if (nav.scrollWidth > nav.clientWidth) {
    nav.scrollLeft += link.getBoundingClientRect().left - nav.getBoundingClientRect().left - (nav.clientWidth - link.offsetWidth) / 2;
  } else {
    const box = side.getBoundingClientRect();
    const row = link.getBoundingClientRect();
    if (row.top < box.top || row.bottom > box.bottom) side.scrollTop += row.top - box.top - box.height / 2;
  }
}
addEventListener("hashchange", show);
show();

// Articles that hold every word, with those that have them in the title first.
const fold = (text) => text.normalize("NFD").replace(/\p{M}/gu, "").toLowerCase();
const escapeHTML = (text) => text.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
function find(query) {
  const words = fold(query).split(/\s+/).filter(Boolean);
  if (!words.length) return null;
  const hits = index.filter((article) => words.every((word) => fold(article.title).includes(word) || fold(article.text).includes(word)));
  const inTitle = (article) => words.every((word) => fold(article.title).includes(word));
  return [...hits.filter(inTitle), ...hits.filter((article) => !inTitle(article))].map((article) => ({ ...article, snippet: snippet(article.text, [words.join(" "), ...words]) }));
}
function snippet(text, words) {
  const folded = fold(text);
  const word = words.find((each) => folded.includes(each));
  if (!word || folded.length !== text.length) return escapeHTML(text.length > 90 ? `${text.slice(0, 90)}…` : text);
  const at = folded.indexOf(word);
  let start = Math.max(at - 30, 0);
  const space = text.indexOf(" ", start);
  if (start > 0 && space !== -1 && space < at) start = space + 1;
  const end = Math.min(at + word.length + 60, text.length);
  return (start > 0 ? "…" : "") + escapeHTML(text.slice(start, at)) + `<mark>${escapeHTML(text.slice(at, at + word.length))}</mark>` + escapeHTML(text.slice(at + word.length, end)) + (end < text.length ? "…" : "");
}

search.addEventListener("input", () => {
  const hits = find(search.value);
  results.hidden = !hits;
  nav.hidden = Boolean(hits);
  if (!hits) return;
  results.innerHTML = hits.length
    ? hits.map((hit) => `<a href="#${hit.id}"><b>${escapeHTML(hit.title)}</b><span>${hit.snippet}</span></a>`).join("")
    : `<p>Nothing in the Help has all of these words.</p>`;
});
search.addEventListener("keydown", (event) => {
  if (event.key !== "Escape" || !search.value) return;
  search.value = "";
  search.dispatchEvent(new Event("input"));
});
document.addEventListener("keydown", (event) => {
  if (event.key !== "/" || event.metaKey || event.ctrlKey || /input|textarea|select/i.test(document.activeElement?.tagName ?? "")) return;
  event.preventDefault();
  search.focus();
});
