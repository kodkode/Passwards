// Passwards popup: a list of logins with the current site's first, their details,
// and the password generator. Secrets never come here: the app fills and copies
// them after asking for Touch ID. The exception is a freshly generated password,
// which belongs to nothing yet.

// ---------------------------------------------------------------- pure parts

// What the list shows: [{ heading, items }].
function sections(items, suggestedIDs, { search = "", filter = "all" } = {}) {
  const words = search.trim().toLowerCase();
  if (words) {
    const found = items
      .map((item) => {
        const title = item.title.toLowerCase();
        const all = [title, item.username, ...(item.urls ?? [])].join("\n").toLowerCase();
        return { item, rank: title.startsWith(words) ? 0 : title.includes(words) ? 1 : all.includes(words) ? 2 : 3 };
      })
      .filter(({ rank }) => rank < 3)
      .sort((a, b) => a.rank - b.rank); // stable: stays alphabetical within a rank
    return [{ heading: null, items: found.map(({ item }) => item) }];
  }
  const shown = items.filter((item) =>
    filter === "all" || (filter === "favorites" ? item.favorite : item.vaultID === filter));
  if (filter !== "all") return [{ heading: null, items: shown }];
  const suggested = shown.filter((item) => suggestedIDs.has(item.itemID));
  if (!suggested.length) return [{ heading: null, items: shown }];
  return [
    { heading: "Suggested for this site", items: suggested },
    { heading: "Everything else", items: shown.filter((item) => !suggestedIDs.has(item.itemID)) },
  ];
}

// A saved address the browser may open, or null. It may have no scheme, and one
// like "httpbin.org" only looks as if it had.
function webAddress(saved) {
  const text = saved.trim();
  try {
    const url = new URL(text.includes("://") ? text : `https://${text}`);
    return ["http:", "https:"].includes(url.protocol) ? url : null;
  } catch { return null; }
}

const LENGTHS = {
  random: { name: "Characters", min: 8, max: 100, normal: 20 },
  memorable: { name: "Words", min: 3, max: 15, normal: 4 },
  pin: { name: "Digits", min: 3, max: 12, normal: 6 },
};
const DEFAULT_RECIPE = { kind: "smart", numbers: true, symbols: true, separator: "hyphens", capitalize: false };

function normalRecipe(saved = {}) {
  const recipe = { ...DEFAULT_RECIPE, ...saved };
  if (!LENGTHS[recipe.kind]) return { ...recipe, kind: "smart", length: undefined }; // has no settings
  const { min, max, normal } = LENGTHS[recipe.kind];
  recipe.length = Math.min(max, Math.max(min, Math.round(Number(recipe.length)) || normal));
  return recipe;
}

if (typeof module !== "undefined") module.exports = { sections, webAddress, normalRecipe, LENGTHS };

// ---------------------------------------------------------------------- page

if (typeof document !== "undefined") (() => {
  const $ = (id) => document.getElementById(id);
  const send = async (cmd, extra = {}) => {
    try {
      return (await chrome.runtime.sendMessage({ cmd, ...extra })) ?? { error: "no answer" };
    } catch {
      return { error: "the extension was interrupted, try again" };
    }
  };

  let tab = null; // the page behind the popup; url only when it is a web page
  let version = 1;
  let items = [];
  let vaults = [];
  let suggested = new Set();
  let visible = []; // the rows in order
  let selectedID = null;
  const icons = new Map(); // itemID -> data URL, or null while asked for / without one

  function make(tagName, props = {}, ...children) {
    const el = document.createElement(tagName);
    for (const [key, value] of Object.entries(props)) {
      if (value === undefined) continue;
      if (key.startsWith("aria-") || key === "role") el.setAttribute(key, value);
      else el[key] = value;
    }
    el.append(...children.filter((child) => child != null));
    return el;
  }

  // Static drawings only; nothing from the vault or a page goes through here.
  const drawing = (viewBox, markup, className = "") => {
    const holder = document.createElement("template");
    holder.innerHTML = `<svg viewBox="${viewBox}" aria-hidden="true" class="${className}">${markup}</svg>`;
    return holder.content.firstChild;
  };
  const LOGIN_TILE = `<rect width="32" height="32" fill="#1a75eb"/><rect x="5" y="8" width="21" height="15" rx="2.6" fill="#fff"/>
    <circle cx="10.5" cy="14.2" r="2.7" fill="#1a75eb"/>
    <path d="M15.5 12.5h7M15.5 16h5" stroke="#b9c4d3" stroke-width="1.7"/>
    <path d="M20.6 20.2a3.1 3.1 0 1 1 2 2.9l-3.6 3.6h-2.2v-2.2z" fill="#fcc72e"/><circle cx="24.4" cy="19.4" r=".9" fill="#8a6400"/>`;
  const STAR = `<path d="M8 1.6l2 4.2 4.6.6-3.4 3.2.9 4.6L8 12l-4.1 2.2.9-4.6L1.4 6.400l4.600-.6z"/>`;
  const VAULT = `<circle cx="8" cy="8" r="6.2"/><circle cx="8" cy="8" r="2.2"/><path d="M8 1.800v4M8 10.200v4M1.800 8h4M10.200 8h4"/>`;
  const DOTS = `<g fill="currentColor" stroke="none"><circle cx="4" cy="9" r="1.500"/><circle cx="9" cy="9" r="1.500"/><circle cx="14" cy="9" r="1.500"/></g>`;
  const PADLOCK = `<path d="M22 38V27a18 18 0 0 1 36 0v11" stroke-width="5"/><rect x="13" y="37" width="54" height="36" rx="8" fill="#0572ec" stroke="none"/>
    <path d="M40 48a4.600 4.600 0 0 1 2.300 8.600V63h-4.600v-6.400A4.600 4.600 0 0 1 40 48z" fill="#fff" stroke="none"/>`;
  const PLUGS = `<rect x="6" y="16" width="68" height="48" rx="8" stroke-width="4"/><path d="M6 29h68" stroke-width="4"/>
    <circle cx="15" cy="22.500" r="1.800" fill="currentColor"/><circle cx="22" cy="22.500" r="1.800" fill="currentColor"/>
    <circle cx="33" cy="47" r="6" fill="#0572ec" stroke="none"/><path d="M38 47h16M49 47v6M54 47v5" stroke="#0572ec" stroke-width="4"/>`;

  let toastTimer;
  function toast(text) {
    $("toast").textContent = text;
    $("toast").hidden = false;
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => { $("toast").hidden = true; }, 2200);
  }

  // ------------------------------------------------------------- whole states

  function showState(art, title, text, buttonTitle, action) {
    $("browse").hidden = true;
    $("search").disabled = true;
    $("generate").hidden = $("new").hidden = true;
    const button = buttonTitle && make("button", { className: "push primary", textContent: buttonTitle, onclick: action });
    $("state").replaceChildren(drawing("0 0 80 80", art), make("h1", { textContent: title }), make("p", { textContent: text }), ...(button ? [button] : []));
    $("state").hidden = false;
    button?.focus();
  }

  // The app can lock or unlock, or drop this browser, while the popup is open.
  let watch = 0;
  async function watchApp(locked) {
    const turn = ++watch;
    for (;;) {
      await new Promise((resolve) => setTimeout(resolve, 1500));
      if (turn !== watch) return;
      const state = await send("state");
      if (turn !== watch) return;
      if (!state.error && (!state.paired || !!state.locked !== locked)) return start();
    }
  }

  function showLocked() {
    items = []; vaults = []; visible = []; selectedID = null; password = ""; // nothing stays after a lock
    icons.clear();
    $("list").replaceChildren();
    $("detail").replaceChildren();
    $("preview").replaceChildren();
    $("search").value = "";
    $("toast").hidden = true;
    closeGenerator();
    closeMenus();
    showState(PADLOCK, "Passwards is locked",
      version >= 2 ? "Unlock the app to see your logins here." : "Unlock the Passwards app, then open this again.",
      version >= 2 ? "Unlock Passwards" : null, () => send("open-app"));
    watchApp(true);
  }

  function showPairing() {
    // Pairing happens in a dedicated tab: the popup dies as soon as the
    // Passwards app takes focus for its approval alert.
    showState(PLUGS, "Connect this browser", "Pair it with Passwards on this Mac. You will compare a short code once.", "Connect…", () => {
      chrome.tabs.create({ url: chrome.runtime.getURL("pairing.html") });
      window.close();
    });
  }

  // Any answer can say that the vault was locked meanwhile.
  function failed(result) {
    if (result?.locked) { showLocked(); return true; }
    if (result?.error) { toast(sentence(result.error)); return true; }
    return false;
  }
  const sentence = (text) => `${text[0].toUpperCase()}${text.slice(1)}${/[.!?]$/.test(text) ? "" : "."}`;

  async function start() {
    watch += 1;
    const [active] = await chrome.tabs.query({ active: true, currentWindow: true });
    tab = { id: active?.id, url: /^https?:/.test(active?.url ?? "") ? active.url : null };
    // The app may be showing its Touch ID question for an earlier request.
    const slow = setTimeout(() => showState(PADLOCK, "Waiting for Passwards…", "The app may be starting, or waiting for your approval."), 1200);
    const state = await send("state");
    clearTimeout(slow);
    if (state.error) {
      return showState(PADLOCK, "Can’t reach Passwards",
        `Check that the app is on this Mac and that this browser is set up in its Settings, under Browser. (${sentence(state.error)})`, "Try Again", start);
    }
    if (!state.paired) return showPairing();
    version = state.version ?? 1;
    if (state.locked) return showLocked();

    const [all, here] = await Promise.all([send("items"), tab.url ? send("query", { url: tab.url }) : { matches: [] }]);
    if (all.locked || here.locked) return showLocked();
    if (all.error) return showState(PADLOCK, "Can’t read your logins", sentence(all.error), "Try Again", start);
    items = all.matches ?? [];
    vaults = all.vaults ?? [];
    suggested = new Set((here.matches ?? []).map((match) => match.itemID));

    $("state").hidden = true;
    $("browse").hidden = false;
    $("search").disabled = false;
    $("generate").hidden = $("new").hidden = version < 2;
    $("old-app").hidden = version >= 2;
    $("filter").replaceChildren(
      make("option", { value: "all", textContent: "All Logins" }),
      ...(version >= 2 ? [make("option", { value: "favorites", textContent: "Favorites" })] : []),
      ...(vaults.length > 1 ? [make("optgroup", { label: "Vaults" }, ...vaults.map((v) => make("option", { value: v.id, textContent: v.name })))] : []));
    render();
    $("search").focus();
    watchApp(false);
  }

  // --------------------------------------------------------------------- list

  const iconObserver = new IntersectionObserver((entries) => {
    const ids = entries.filter((e) => e.isIntersecting).map((e) => e.target.dataset.id).filter((id) => !icons.has(id));
    if (ids.length && version >= 2) loadIcons(ids.slice(0, 30));
  });

  // The app answers with what it has; an icon it was still fetching is there soon.
  async function loadIcons(ids, again = true) {
    for (const id of ids) icons.set(id, null);
    const result = await send("icons", { itemIDs: ids });
    for (const [id, png] of Object.entries(result.icons ?? {})) {
      icons.set(id, `data:image/png;base64,${png}`);
      for (const holder of document.querySelectorAll(`.tile[data-id="${CSS.escape(id)}"]`)) paint(holder, id);
    }
    const missing = ids.filter((id) => icons.get(id) === null);
    if (again && missing.length) setTimeout(() => { if (!$("browse").hidden) loadIcons(missing, false); }, 3000);
  }

  function paint(holder, id) {
    const source = icons.get(id);
    holder.querySelector(".picture")?.remove();
    holder.prepend(source ? make("img", { className: "picture", src: source, alt: "" }) : drawing("0 0 32 32", LOGIN_TILE, "picture"));
  }

  function tile(item) {
    const holder = make("div", { className: "tile" });
    holder.dataset.id = item.itemID;
    if (item.favorite) holder.append(drawing("0 0 16 16", STAR, "star"));
    paint(holder, item.itemID);
    return holder;
  }

  const CHUNK = 150;
  let pendingRows = [];

  function render() {
    const search = $("search").value;
    const searching = !!search.trim();
    $("results").hidden = !searching;
    document.querySelector(".filter").hidden = searching;
    const groups = sections(items, suggested, { search, filter: $("filter").value });
    visible = groups.flatMap((group) => group.items);
    iconObserver.disconnect();
    const list = $("list");
    list.replaceChildren();
    list.scrollTop = 0;
    pendingRows = groups.flatMap((group) => [...(group.heading && group.items.length ? [group.heading] : []), ...group.items]);
    addRows();
    if (!visible.length) {
      list.append(make("div", { className: "empty", textContent: searching ? "No login matches." : items.length ? "Nothing here yet." : "You have no logins yet. They appear here once saved." }));
    }
    select(visible.some((item) => item.itemID === selectedID) ? selectedID : visible[0]?.itemID);
  }

  // A long list is drawn as it is scrolled.
  function addRows() {
    for (const entry of pendingRows.splice(0, CHUNK)) {
      if (typeof entry === "string") { $("list").append(make("h2", { textContent: entry })); continue; }
      const picture = tile(entry);
      const row = make("div", { className: "item", id: `item-${entry.itemID}`, role: "option", "aria-selected": "false",
        onclick: () => select(entry.itemID), ondblclick: () => runDefault() },
        picture, make("div", { className: "names" },
          make("div", { className: "title", textContent: entry.title || "Untitled" }),
          make("div", { className: "sub", textContent: entry.username })));
      $("list").append(row);
      iconObserver.observe(picture);
    }
  }
  $("list").addEventListener("scroll", () => {
    const list = $("list");
    if (pendingRows.length && list.scrollTop + list.clientHeight > list.scrollHeight - 400) addRows();
  });

  const selectedItem = () => items.find((item) => item.itemID === selectedID);

  function select(id) {
    closeMenus();
    $("list").querySelector('[aria-selected="true"]')?.setAttribute("aria-selected", "false");
    for (const el of [$("search"), $("list")]) {
      if (id) el.setAttribute("aria-activedescendant", `item-${id}`); else el.removeAttribute("aria-activedescendant");
    }
    selectedID = id ?? null;
    if (id) {
      while (pendingRows.length && !document.getElementById(`item-${id}`)) addRows();
      const row = document.getElementById(`item-${id}`);
      row?.setAttribute("aria-selected", "true");
      row?.scrollIntoView({ block: "nearest" });
    }
    renderDetail();
  }

  function move(step) {
    if (!visible.length) return;
    const index = visible.findIndex((item) => item.itemID === selectedID);
    select(visible[Math.min(visible.length - 1, Math.max(0, index + step))].itemID);
  }

  // ------------------------------------------------------------------- detail

  function renderDetail() {
    const item = selectedItem();
    if (!item) return $("detail").replaceChildren();
    const matches = suggested.has(item.itemID);
    const sites = (item.urls ?? []).map(webAddress).filter(Boolean);
    const vault = vaults.find((v) => v.id === item.vaultID);
    const picture = tile(item);
    if (!icons.has(item.itemID) && version >= 2) loadIcons([item.itemID]);

    const main = matches ? make("button", { className: "push primary", textContent: "Fill", title: "Fill on this page (↩)", onclick: fill })
      : sites.length && canOpenAndFill(item) ? make("button", { className: "push primary", textContent: "Open & Fill", title: "Open in a new tab and fill (⌘↩)", onclick: () => openAndFill(item, sites[0]) })
      : sites.length ? make("button", { className: "push", textContent: "Open Website", title: "Open in a new tab (⌘↩)", onclick: () => openSite(sites[0]) }) : null;
    const more = version >= 2 ? make("button", { className: "tool", "aria-label": "More", "aria-haspopup": "menu", "aria-expanded": "false",
      onclick: (event) => toggleMore(event.currentTarget) }, drawing("0 0 18 18", DOTS)) : null;

    const fields = [];
    if (item.username) fields.push(field("username", item.username, "Copy", copyUsername));
    if (item.hasPassword ?? true) fields.push(field("password", "••••••••••", "Copy", copyPassword, "dots", "hidden"));
    if (item.hasCode) {
      fields.push(field("one-time password", "••• •••", "Copy", copyCode, "dots", "hidden"));
      if (matches) fields.push(field("on this page", "Fill one-time password", "Fill", fillCode));
    }
    const websites = sites.map((url) => field("website", url.host + (url.pathname === "/" ? "" : url.pathname), "Open", () => openSite(url), "link"));

    $("detail").replaceChildren(...[
      make("div", { className: "bar" },
        make("div", { className: "vault" }, vault && drawing("0 0 16 16", VAULT), vault && make("span", { textContent: vault.name })), main, more),
      item.alerts?.length ? make("button", { className: "alert", title: "Show in Passwards", onclick: () => inApp() },
        make("span", { textContent: item.alerts.join(", ") }), make("span", { textContent: "Show" })) : null,
      make("div", { className: "head" }, picture, make("h1", { textContent: item.title || "Untitled" })),
      fields.length ? make("div", { className: "card" }, ...fields) : null,
      websites.length ? make("div", { className: "card" }, ...websites) : null,
      make("p", { className: "hint", textContent: "Passwards asks for your approval each time a password is filled or copied." }),
    ].filter(Boolean));
  }

  function field(label, value, verb, action, className = "", spoken = value) {
    return make("button", { className: "field", onclick: action, "aria-label": `${label}, ${spoken}. ${verb}.` },
      make("div", { className: "text" },
        make("div", { className: "label", textContent: label }),
        make("div", { className: `value ${className}`, textContent: value })),
      make("div", { className: "do", textContent: verb }));
  }

  const openSite = (url) => { chrome.tabs.create({ url: url.href }); window.close(); };

  const canOpenAndFill = (item) => version >= 3 && (item.hasPassword ?? true);
  async function openAndFill(item, url) {
    const result = await send("open-fill", { itemID: item.itemID, url: url.href });
    // Some addresses may be opened but not filled, such as localhost.
    if (result?.error === "no such credential") return openSite(url);
    if (!failed(result)) window.close();
  }

  // Usually the popup is gone before these return: it closes when the app asks for
  // Touch ID. The background worker finishes the job.
  async function fill() {
    const item = selectedItem();
    if (!item || !suggested.has(item.itemID)) return;
    finishFill(await send("fill-tab", { tabId: tab.id, url: tab.url, itemID: item.itemID }));
  }
  async function fillCode() {
    finishFill(await send("fill-code-tab", { tabId: tab.id, url: tab.url, itemID: selectedID }));
  }
  function finishFill(result) {
    if (result.filled) return window.close();
    if (!failed(result)) toast(`Not filled: ${result.reason ?? "the page didn’t answer"}.`);
  }

  async function copyUsername() {
    const item = selectedItem();
    if (!item?.username) return;
    await navigator.clipboard.writeText(item.username);
    toast("Username copied");
  }
  async function copyPassword() {
    const item = selectedItem();
    if (item && (item.hasPassword ?? true) && !failed(await send("copy-password", { itemID: item.itemID }))) toast("Password copied");
  }
  async function copyCode() {
    const item = selectedItem();
    if (item?.hasCode && !failed(await send("copy-code", { itemID: item.itemID }))) toast("One-time password copied");
  }

  function runDefault() {
    const item = selectedItem();
    if (!item) return;
    if (suggested.has(item.itemID)) return fill();
    copyPassword();
  }

  async function inApp(action, itemID = selectedID) {
    if (version >= 2 && !failed(await send("open-app", { itemID, action }))) window.close();
  }

  // -------------------------------------------------------------------- menus

  function closeMenus() {
    for (const id of ["menu", "more"]) $(id).hidden = true;
    for (const el of document.querySelectorAll('[aria-expanded="true"]')) el.setAttribute("aria-expanded", "false");
  }

  function openMenu(menu, opener, entries) {
    const wasOpen = !menu.hidden;
    closeMenus();
    if (wasOpen) return;
    menu.replaceChildren(...entries.map(([title, key, action]) =>
      make("button", { role: "menuitem", onclick: () => { closeMenus(); action(); } }, make("span", { textContent: title }), key && make("kbd", { textContent: key }))));
    menu.hidden = false;
    opener.setAttribute("aria-expanded", "true");
    menu.firstChild.focus();
    menu.onkeydown = (event) => {
      const buttons = [...menu.children];
      const step = { ArrowDown: 1, ArrowUp: -1 }[event.key];
      if (step) buttons.at((buttons.indexOf(document.activeElement) + step) % buttons.length).focus();
      else if (event.key === "Escape") { closeMenus(); opener.focus(); }
      else return;
      event.preventDefault();
      event.stopPropagation();
    };
  }

  $("account").addEventListener("click", async () => {
    const browsing = !$("browse").hidden;
    const entries = [];
    if (version >= 2) entries.push(["Open Passwards", "", () => inApp(undefined, undefined)]);
    if (tab?.url && browsing) {
      const { hidden } = await send("site-hidden", { url: tab.url });
      const host = new URL(tab.url).hostname;
      entries.push([hidden ? `Show on ${host} again` : `Hide on ${host}`, "", async () => {
        await send("set-site-hidden", { url: tab.url, hidden: !hidden });
        toast(hidden ? `Shown on ${host} after a reload` : `No menus or save offers on ${host}`);
      }]);
    }
    if (browsing) {
      const { sites = [] } = await send("hidden-sites");
      if (sites.length) entries.push(["Hidden Websites…", "", () => showHiddenSites(sites)]);
    }
    if (browsing && version >= 2) entries.push(["Lock Passwards", "⇧⌘L", lock]);
    if (!entries.length) entries.push(["Try Again", "", start]);
    openMenu($("menu"), $("account"), entries);
  });

  function showHiddenSites(sites) {
    openMenu($("menu"), $("account"), [
      ...sites.map((site) => [new URL(site).host, "Show", async () => {
        await send("set-site-hidden", { url: site, hidden: false });
        toast(`Shown on ${new URL(site).host} after a reload`);
      }]),
      ...(sites.length > 1 ? [["Show on All", "", async () => {
        await send("show-all-sites");
        toast("Shown on all websites after a reload");
      }]] : []),
    ]);
  }

  async function toggleFavorite(item) {
    if (failed(await send("set-favorite", { itemID: item.itemID, on: !item.favorite }))) return;
    item.favorite = !item.favorite;
    render();
  }

  function toggleMore(opener) {
    const item = selectedItem();
    openMenu($("more"), opener, [
      ...(version >= 3 ? [[item.favorite ? "Remove from Favorites" : "Add to Favorites", "", () => toggleFavorite(item)]] : []),
      ["Open in Passwards", "⌘O", () => inApp()],
      ["Edit in Passwards", "⌘E", () => inApp("edit")],
    ]);
    $("more").style.cssText = "right: 18px; top: 44px";
  }

  document.addEventListener("click", (event) => {
    // The path, since an entry that opens another menu is no longer in the page.
    if (!event.composedPath().some((el) => el.matches?.("#menu, #more, [aria-haspopup]"))) closeMenus();
  });

  async function lock() {
    await send("lock-app");
    showLocked();
  }

  // ---------------------------------------------------------------- generator

  let recipe = normalRecipe();
  let password = "";
  const STRENGTH = [["Terrible", "#e04040"], ["Weak", "#f2851c"], ["Fair", "#f2c40f"], ["Good", "#73bf40"], ["Fantastic", "#33b352"]];

  async function openGenerator() {
    if (version < 2 || $("browse").hidden) return;
    closeMenus();
    recipe = normalRecipe((await chrome.storage.local.get(["recipe"])).recipe);
    $("generator").hidden = $("dim").hidden = false;
    $("gen-fill").disabled = !tab.url;
    showRecipe();
    await generate();
    $("gen-copy").focus();
  }

  function closeGenerator() {
    $("generator").hidden = $("dim").hidden = true;
    password = "";
    $("preview").replaceChildren();
  }

  function showRecipe() {
    const range = LENGTHS[recipe.kind];
    $("length").hidden = !range;
    $("length-label").textContent = range?.name ?? "";
    for (const el of $("recipe").querySelectorAll("[data-key]")) {
      const value = recipe[el.dataset.key];
      if (el.dataset.key === "length" && range) { el.min = range.min; el.max = range.max; }
      if (el.type === "checkbox") el.checked = value; else el.value = value ?? "";
    }
    for (const el of $("recipe").querySelectorAll("[data-for]")) el.hidden = el.dataset.for !== recipe.kind;
  }

  let asked = 0;
  async function generate() {
    const turn = ++asked;
    const result = await send("generate", { recipe });
    if (turn !== asked || $("generator").hidden || failed(result)) return;
    password = result.generated;
    $("preview").replaceChildren(make("div", {}, ...[...password].map((c) =>
      make("span", { textContent: c, className: /\d/.test(c) ? "d" : /\p{L}/u.test(c) ? "" : "s" }))));
    const [name, color] = STRENGTH[result.strength] ?? STRENGTH[0];
    $("strength-bar").style.cssText = `width: ${(result.strength + 1) * 20}%; background: ${color}`;
    $("strength-text").textContent = recipe.kind === "pin" ? "A PIN is only safe where wrong guesses are limited" : name;
  }

  $("recipe").addEventListener("input", (event) => {
    const { key } = event.target.dataset;
    if (key === "length" && event.target.type === "number" && !event.target.validity.valid) return; // still typing
    const value = event.target.type === "checkbox" ? event.target.checked : event.target.value;
    recipe = normalRecipe({ ...recipe, [key]: value, ...(key === "kind" ? { length: undefined } : {}) });
    showRecipe();
    chrome.storage.local.set({ recipe });
    generate();
  });
  $("recipe").addEventListener("change", showRecipe); // puts back a number out of range
  $("gen-again").addEventListener("click", generate);
  $("gen-close").addEventListener("click", closeGenerator);
  $("dim").addEventListener("click", closeGenerator);
  $("gen-copy").addEventListener("click", async () => {
    if (password && !failed(await send("copy-generated", { password }))) toast("Password copied");
  });
  $("gen-fill").addEventListener("click", async () => {
    if (!password) return;
    const result = await send("fill-generated", { tabId: tab.id, url: tab.url, password });
    finishFill(result.error ? { reason: "this page has to be reloaded first" } : result);
  });

  // ----------------------------------------------------------------- keyboard

  $("search").addEventListener("input", render);
  $("filter").addEventListener("change", render);
  $("generate").addEventListener("click", openGenerator);
  $("new").addEventListener("click", () => inApp("new", undefined));

  document.addEventListener("keydown", (event) => {
    if ($("browse").hidden) return;
    const command = event.metaKey || (event.ctrlKey && !/Mac/.test(navigator.platform));
    const key = event.key.toLowerCase();
    const generating = !$("generator").hidden;
    const done = (action) => { event.preventDefault(); action(); };

    if (event.key === "Escape") {
      if (generating) return done(closeGenerator);
      if ($("search").value) return done(() => { $("search").value = ""; render(); });
      return; // the browser closes the popup
    }
    if (command) {
      if (key === "l" && event.shiftKey) return done(lock);
      if (key === "g") return done(generating ? closeGenerator : openGenerator);
      if (generating) return;
      if (key === "f") return done(() => { $("search").focus(); $("search").select(); });
      if (key === "d") return done(() => { $("filter").focus(); $("filter").showPicker?.(); });
      if (key === "i") return done(() => inApp("new", undefined));
      if (key === "e") return done(() => inApp("edit"));
      if (key === "o") return done(() => inApp());
      if (key === "c" && event.shiftKey) return done(event.ctrlKey && event.metaKey ? copyCode : copyPassword);
      // Text selected in the search field is copied as usual.
      if (key === "c" && !($("search") === document.activeElement && $("search").selectionStart !== $("search").selectionEnd)) return done(copyUsername);
      if (event.key === "Enter") {
        const site = (selectedItem()?.urls ?? []).map(webAddress).find(Boolean);
        if (site) return done(() => (canOpenAndFill(selectedItem()) ? openAndFill(selectedItem(), site) : openSite(site)));
      }
      return;
    }
    if (generating) return;
    const inList = [$("search"), $("list"), document.body].includes(document.activeElement);
    if (!inList) return;
    if (event.key === "ArrowDown") done(() => move(1));
    else if (event.key === "ArrowUp") done(() => move(-1));
    else if (event.key === "Enter") done(runDefault);
  });

  start();
})();
