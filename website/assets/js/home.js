// The home page's demos. Everything here runs in the browser; nothing is sent anywhere.
import { initChrome, reducedMotion } from "./ui.js";

const $ = (selector, root = document) => root.querySelector(selector);
const $$ = (selector, root = document) => [...root.querySelectorAll(selector)];
const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const encoder = new TextEncoder();
const decoder = new TextDecoder();

/** An unbiased random whole number below `limit`. */
function randomBelow(limit) {
  const ceiling = Math.floor(0x100000000 / limit) * limit;
  const box = new Uint32Array(1);
  do crypto.getRandomValues(box); while (box[0] >= ceiling);
  return box[0] % limit;
}
const pick = (list) => list[randomBelow(list.length)];
function shuffle(list) {
  for (let i = list.length - 1; i > 0; i--) {
    const j = randomBelow(i + 1);
    [list[i], list[j]] = [list[j], list[i]];
  }
  return list;
}
const hex = (bytes) => [...bytes].map((byte) => byte.toString(16).padStart(2, "0")).join("");

// The made-up logins of the screenshots.
const LOGINS = [
  { title: "Harbor Bank", user: "maya.lindqvist@fastmail.example", site: "harborbank.example", color: "#6a5ae0", otp: true },
  { title: "Paperkite Mail", user: "maya.lindqvist@fastmail.example", site: "mail.paperkite.example", color: "#a8424f", otp: true },
  { title: "Fjord Air", user: "maya.l", site: "fjordair.example", color: "#3f9a63" },
  { title: "Lumen Streaming", user: "maya.lindqvist@fastmail.example", site: "lumen.example", color: "#4b9c6b" },
  { title: "Tallgrass Market", user: "maya.lindqvist@fastmail.example", site: "tallgrass.example", color: "#3d8f5f" },
  { title: "Northwind Rail", user: "maya.l", site: "northwindrail.example", color: "#b0489f" },
  { title: "Quillbook", user: "mlindqvist", site: "quillbook.example", color: "#66758c", otp: true },
  { title: "Cedar Cloud", user: "maya@studio-lind.example", site: "console.cedarcloud.example", color: "#5a5fe0" },
  { title: "Pinecone Health", user: "maya.lindqvist", site: "pineconehealth.example", color: "#7b52d3" },
  { title: "Moss & Ivy Books", user: "maya.lindqvist@fastmail.example", site: "mossandivy.example", color: "#6d7482" },
  { title: "Brightside Energy", user: "maya.lindqvist@fastmail.example", site: "brightside.example", color: "#3f9a63" },
  { title: "Kestrel Studio", user: "maya@studio-lind.example", site: "kestrel.example", color: "#5a5fe0" },
];
const initials = (title) => title.split(/[\s&]+/).filter(Boolean).slice(0, 2).map((word) => word[0]).join("").toUpperCase();

// The alphabet of Secret Keys and recovery codes: nothing that looks like something else.
const KEY_ALPHABET = "23456789ABCDEFGHJKMNPQRSTVWXYZ";
const keyGroup = (length) => Array.from({ length }, () => pick(KEY_ALPHABET)).join("");
const makeSecretKey = () => ["A3", keyGroup(6), keyGroup(6), keyGroup(5), keyGroup(5), keyGroup(5), keyGroup(5)].join("-");

initChrome();
hero();
scrollSpy();
forge();
quickAccess();
browserFill();
generator();
oneTimePassword();
watchtower();
itemTypes();
terminal();
emergencyKit();

// ---------- Hero: the mesh lights up under the pointer, the devices lean a little ----------
function hero() {
  const stage = $(".stage");
  const disc = $(".disc");
  const devices = $(".devices");
  if (!stage || reducedMotion() || !window.matchMedia("(pointer: fine)").matches) return;
  stage.addEventListener("pointermove", (event) => {
    const box = disc.getBoundingClientRect();
    disc.style.setProperty("--mx", `${event.clientX - box.left}px`);
    disc.style.setProperty("--my", `${event.clientY - box.top}px`);
    const area = stage.getBoundingClientRect();
    const x = (event.clientX - area.left) / area.width - 0.5;
    const y = (event.clientY - area.top) / area.height - 0.5;
    devices.style.setProperty("--ry", `${(x * 5).toFixed(2)}deg`);
    devices.style.setProperty("--rx", `${(-y * 4).toFixed(2)}deg`);
  });
  stage.addEventListener("pointerleave", () => {
    devices.style.setProperty("--ry", "0deg");
    devices.style.setProperty("--rx", "0deg");
  });

  // Browsers without scroll-linked animations get the progress line from here.
  if (!CSS.supports("animation-timeline: scroll()")) {
    const bar = $(".progress");
    const update = () => { bar.style.scale = `${scrollY / Math.max(1, document.documentElement.scrollHeight - innerHeight)} 1`; };
    addEventListener("scroll", update, { passive: true });
    update();
  }
}

function scrollSpy() {
  const links = new Map($$(".nav-links a[href^='#']").map((link) => [link.getAttribute("href").slice(1), link]));
  const observer = new IntersectionObserver((entries) => {
    for (const entry of entries) {
      if (!entry.isIntersecting) continue;
      for (const link of links.values()) link.removeAttribute("aria-current");
      links.get(entry.target.id)?.setAttribute("aria-current", "location");
    }
  }, { rootMargin: "-45% 0px -50% 0px" });
  // The hero and footer have no link: reaching them clears the highlight.
  for (const section of $$(".hero, main > section, body > footer")) observer.observe(section);
}

// ---------- Two keys: the real thing, with made-up secrets ----------
function forge() {
  const root = $("[data-forge]");
  if (!root) return;
  const els = {
    password: $("[data-forge-password]", root), secret: $("[data-forge-secret]", root), run: $("[data-forge-run]", root),
    status: $("[data-forge-status]", root), plain: $("[data-forge-plain]", root), sealed: $("[data-forge-sealed]", root),
    tests: $("[data-forge-tests]", root), verdict: $("[data-forge-verdict]", root), chain: $$("[data-chain]", root),
  };
  const WORDS = ["lantern", "harbor", "violet", "pepper", "canyon", "saddle", "marble", "thistle", "orbit", "walnut", "glacier", "ribbon",
    "anchor", "meadow", "copper", "falcon", "island", "juniper", "kettle", "linen", "magnet", "nectar", "oyster", "pebble", "quartz", "raven",
    "sunset", "tulip", "umber", "velvet", "willow", "zephyr", "bramble", "cobalt", "dapple", "ember"];
  const ROUNDS = 650_000;
  const account = { email: "maya@example.com", id: crypto.randomUUID?.() ?? "account-1" };
  const item = { id: "item-7f3a", other: "item-c21e", data: { title: "Harbor Bank", username: "maya.lindqvist", password: "Vq7#tulip-Marlin-52" } };
  let state = null;

  const newPassword = () => shuffle([...WORDS]).slice(0, 4).join("-");
  const reset = () => {
    state = { password: newPassword(), secretKey: makeSecretKey() };
    els.password.textContent = state.password;
    els.secret.textContent = state.secretKey;
    els.plain.textContent = JSON.stringify(item.data, null, 1);
    els.sealed.textContent = " ";
    els.status.textContent = "Nothing has been locked yet.";
    els.tests.hidden = true;
    els.verdict.textContent = "";
    els.verdict.removeAttribute("data-kind");
    for (const chip of els.chain) { chip.removeAttribute("data-on"); $("code", chip).textContent = ""; }
  };
  reset();
  $("[data-forge-reroll]", root).addEventListener("click", reset);

  if (!crypto.subtle) {
    els.run.disabled = true;
    els.status.textContent = "This demo needs a page opened over https.";
    return;
  }

  const hkdf = async (keyMaterial, salt, info) => {
    const key = await crypto.subtle.importKey("raw", keyMaterial, "HKDF", false, ["deriveBits"]);
    return new Uint8Array(await crypto.subtle.deriveBits({ name: "HKDF", hash: "SHA-256", salt, info: encoder.encode(info) }, key, 256));
  };
  const aes = (raw) => crypto.subtle.importKey("raw", raw, "AES-GCM", false, ["encrypt", "decrypt"]);
  // Like the apps' EncryptedBlob: AES-256-GCM, tied to the record it belongs to.
  const seal = async (key, bytes, belongsTo) => {
    const nonce = crypto.getRandomValues(new Uint8Array(12));
    const sealed = await crypto.subtle.encrypt({ name: "AES-GCM", iv: nonce, additionalData: encoder.encode(belongsTo) }, await aes(key), bytes);
    return new Uint8Array([...nonce, ...new Uint8Array(sealed)]);
  };
  const open = async (key, blob, belongsTo) => new Uint8Array(await crypto.subtle.decrypt(
    { name: "AES-GCM", iv: blob.slice(0, 12), additionalData: encoder.encode(belongsTo) }, await aes(key), blob.slice(12)));

  /** Password and Secret Key become the account key. */
  const accountKey = async (password, secretKey, salt) => {
    const stretchedSalt = await hkdf(salt, encoder.encode(account.email), "PBES2g-HS256");
    const material = await crypto.subtle.importKey("raw", encoder.encode(password.normalize("NFKD")), "PBKDF2", false, ["deriveBits"]);
    const fromPassword = new Uint8Array(await crypto.subtle.deriveBits({ name: "PBKDF2", hash: "SHA-256", salt: stretchedSalt, iterations: ROUNDS }, material, 256));
    const fromSecretKey = await hkdf(encoder.encode(secretKey), encoder.encode(account.id), "A3");
    return fromPassword.map((byte, index) => byte ^ fromSecretKey[index]);
  };
  const openAll = async (key, blob = state.blob, belongsTo = `item:${item.id}`) => {
    const master = await open(key, state.sealedMaster, `account:${account.id}`);
    const vault = await open(master, state.sealedVault, "vault:personal");
    const itemKey = await open(vault, state.sealedItemKey, `item:${item.id}`);
    return decoder.decode(await open(itemKey, blob, belongsTo));
  };
  const showSealed = (blob, marked = -1) => {
    els.sealed.replaceChildren(...[...blob].map((byte, index) => {
      const text = byte.toString(16).padStart(2, "0") + (index % 2 ? " " : "");
      if (index !== marked) return document.createTextNode(text);
      const mark = document.createElement("mark");
      mark.textContent = text.trim();
      return mark;
    }));
  };
  const light = async (index, key) => {
    els.chain[index].setAttribute("data-on", "");
    $("code", els.chain[index]).textContent = hex(key.slice(0, 6)) + "…";
    if (!reducedMotion()) await wait(260);
  };

  els.run.addEventListener("click", async () => {
    els.run.disabled = true;
    els.tests.hidden = true;
    for (const chip of els.chain) chip.removeAttribute("data-on");
    els.status.textContent = "Mixing the password 650,000 times…";
    try {
      state.salt = crypto.getRandomValues(new Uint8Array(16));
      const started = performance.now();
      const key = await accountKey(state.password, state.secretKey, state.salt);
      const seconds = ((performance.now() - started) / 1000).toFixed(2);
      const [master, vault, itemKey] = [0, 1, 2].map(() => crypto.getRandomValues(new Uint8Array(32)));
      state.key = key;
      state.sealedMaster = await seal(key, master, `account:${account.id}`);
      state.sealedVault = await seal(master, vault, "vault:personal");
      state.sealedItemKey = await seal(vault, itemKey, `item:${item.id}`);
      state.blob = await seal(itemKey, encoder.encode(JSON.stringify(item.data)), `item:${item.id}`);
      els.status.textContent = `The 650,000 rounds took ${seconds} seconds on this device. Anyone guessing has to do the same work for every single guess, and without the Secret Key no guess is right.`;
      await light(0, key); await light(1, master); await light(2, vault); await light(3, itemKey);
      showSealed(state.blob);
      els.verdict.textContent = "";
      els.verdict.removeAttribute("data-kind");
      els.tests.hidden = false;
    } catch {
      els.status.textContent = "Your browser couldn't run this demo.";
    }
    els.run.disabled = false;
    els.run.textContent = "Make it again";
  });

  const verdict = (kind, text) => { els.verdict.dataset.kind = kind; els.verdict.textContent = text; };
  els.tests.addEventListener("click", async (event) => {
    const test = event.target.closest("[data-forge-test]")?.dataset.forgeTest;
    if (!test || !state.blob) return;
    showSealed(state.blob);
    try {
      if (test === "flip") {
        const at = 12 + randomBelow(state.blob.length - 12);
        const changed = state.blob.slice();
        changed[at] ^= 1 << randomBelow(8);
        showSealed(changed, at);
        await openAll(state.key, changed);
      } else if (test === "move") {
        await openAll(state.key, state.blob, `item:${item.other}`);
      } else if (test === "wrong") {
        verdict("", "Trying “" + state.password.split("-").reverse().join("-") + "”…");
        await openAll(await accountKey(state.password.split("-").reverse().join("-"), state.secretKey, state.salt));
      } else {
        const text = await openAll(state.key);
        els.plain.textContent = JSON.stringify(JSON.parse(text), null, 1);
        return verdict("opened", "Opened. With the right password and the Secret Key, every key in the row fits the next one.");
      }
      verdict("opened", "It opened, which should never happen.");
    } catch {
      verdict("refused", {
        flip: "Refused. One changed character is enough: the seal no longer fits, so the item isn't opened at all.",
        move: "Refused. Saved data is tied to the item it belongs to. Copied into another item, it doesn't open.",
        wrong: "Refused. The same words in another order make a different key, and that key opens nothing.",
      }[test]);
    }
  });
}

// ---------- Quick Access ----------
function quickAccess() {
  const root = $("[data-qa]");
  if (!root) return;
  const input = $("[data-qa-input]", root);
  const list = $("[data-qa-list]", root);
  const toast = $("[data-qa-toast]", root);
  let shown = LOGINS;
  let selected = 0;
  let toastTimer;

  const render = () => {
    const query = input.value.trim().toLowerCase();
    shown = LOGINS.filter((login) => !query || `${login.title} ${login.user} ${login.site}`.toLowerCase().includes(query));
    selected = Math.min(selected, Math.max(shown.length - 1, 0));
    list.replaceChildren(...shown.map((login, index) => {
      const row = document.createElement("li");
      row.id = `qa-row-${index}`;
      row.setAttribute("role", "option");
      row.setAttribute("aria-selected", String(index === selected));
      row.innerHTML = `<span class="tile"></span><span><b></b><small></small></span>`;
      $(".tile", row).textContent = initials(login.title);
      $(".tile", row).style.background = login.color;
      $("b", row).textContent = login.title;
      $("small", row).textContent = login.user;
      row.addEventListener("click", () => { selected = index; render(); input.focus(); });
      row.addEventListener("dblclick", () => act("open"));
      return row;
    }));
    if (!shown.length) list.innerHTML = `<li class="none">No items match your search.</li>`;
    input.setAttribute("aria-activedescendant", shown.length ? `qa-row-${selected}` : "");
    // Keep the chosen row in view by moving the list only. scrollIntoView would also
    // move the whole page, on load as well.
    const chosen = $(`#qa-row-${selected}`, list);
    if (chosen) {
      const top = chosen.offsetTop - list.offsetTop;
      if (selected === 0) list.scrollTop = 0;
      else if (top < list.scrollTop) list.scrollTop = top;
      else if (top + chosen.offsetHeight > list.scrollTop + list.clientHeight) list.scrollTop = top + chosen.offsetHeight - list.clientHeight;
    }
  };
  const say = (text) => {
    toast.textContent = text;
    toast.setAttribute("data-show", "");
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => toast.removeAttribute("data-show"), 3200);
  };
  const act = (what) => {
    const login = shown[selected];
    if (!login) return;
    say({
      open: `In the app, this opens ${login.site} and fills in the login.`,
      user: `In the app, this copies the username of ${login.title}.`,
      pass: "In the app, this copies the password. It is removed from the clipboard again after a while.",
      otp: login.otp ? `In the app, this copies the one-time password of ${login.title}.` : `${login.title} has no one-time password.`,
    }[what]);
  };

  input.addEventListener("input", () => { selected = 0; render(); });
  input.addEventListener("keydown", (event) => {
    const copies = (event.metaKey || event.ctrlKey) && event.code === "KeyC";
    if (event.key === "ArrowDown") selected = Math.min(selected + 1, shown.length - 1);
    else if (event.key === "ArrowUp") selected = Math.max(selected - 1, 0);
    else if (event.key === "Enter") act("open");
    else if (copies && event.altKey) act("otp");
    else if (copies && event.shiftKey) act("pass");
    else if (copies && input.selectionStart === input.selectionEnd) act("user");
    else return;
    event.preventDefault();
    render();
  });
  $("[data-qa-actions]", root).addEventListener("click", (event) => {
    const what = event.target.closest("[data-qa-act]")?.dataset.qaAct;
    if (what) act(what);
  });
  render();
}

// ---------- Filling in a login, and the look-alike website ----------
function browserFill() {
  const root = $("[data-fill]");
  if (!root) return;
  const login = LOGINS[0];
  const els = {
    address: $("[data-fill-address]", root), user: $("[data-fill-user]", root), pass: $("[data-fill-pass]", root),
    menu: $("[data-fill-menu]", root), touch: $("[data-fill-touch]", root), open: $("[data-fill-open]", root),
  };
  let site = "real";

  const reset = () => {
    els.address.innerHTML = site === "real"
      ? `<b>harborbank.example</b><span class="dim">/sign-in</span>`
      : `<span class="dim">harborbank.example.</span><b>account-check.test</b><span class="dim">/sign-in</span>`;
    for (const field of [els.user, els.pass]) { field.value = ""; field.classList.remove("filled"); }
    els.menu.hidden = true;
    els.touch.hidden = true;
    for (const button of $$("[data-fill-site]", root)) button.setAttribute("aria-pressed", String(button.dataset.fillSite === site));
  };
  const showMenu = () => {
    if (site === "real") {
      els.menu.innerHTML = `<button type="button" data-fill-choose><span class="tile">HB</span><span><b>${login.title}</b><small>${login.user}</small></span></button>`;
    } else {
      els.menu.innerHTML = `<p><b>No logins for this website</b>Your Harbor Bank login was saved for harborbank.example. This page belongs to account-check.test, so Passwards doesn't offer it.</p>`;
    }
    els.menu.hidden = false;
    $("button", els.menu)?.focus();
  };

  els.open.addEventListener("click", () => (els.menu.hidden ? showMenu() : (els.menu.hidden = true)));
  els.user.addEventListener("click", showMenu);
  els.menu.addEventListener("click", (event) => {
    if (!event.target.closest("[data-fill-choose]")) return;
    els.menu.hidden = true;
    els.touch.hidden = false;
    $("[data-fill-approve]", root).focus();
  });
  $("[data-fill-approve]", root).addEventListener("click", () => {
    els.touch.hidden = true;
    els.user.value = login.user;
    els.pass.value = "••••••••••";
    for (const field of [els.user, els.pass]) field.classList.add("filled");
    els.open.focus();
  });
  $("[data-fill-cancel]", root).addEventListener("click", () => { els.touch.hidden = true; els.open.focus(); });
  root.addEventListener("keydown", (event) => {
    if (event.key !== "Escape") return;
    els.menu.hidden = true;
    els.touch.hidden = true;
  });
  document.addEventListener("click", (event) => { if (!root.contains(event.target)) els.menu.hidden = true; });
  for (const button of $$("[data-fill-site]", root)) button.addEventListener("click", () => { site = button.dataset.fillSite; reset(); });
  reset();
}

// ---------- The generator ----------
function generator() {
  const root = $("[data-gen]");
  if (!root) return;
  const LETTERS = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ";
  const DIGITS = "0123456789";
  const SYMBOLS = "!@#$%^&*()_+-=[]{};:,.<>?";
  const SEPARATORS = { hyphens: ["-"], spaces: [" "], periods: ["."], commas: [","], underscores: ["_"], numbers: [...DIGITS], numbersAndSymbols: [...DIGITS + SYMBOLS] };
  const out = $("[data-gen-out]", root);
  const options = { tab: "random", length: 20, digits: true, symbols: true, words: 4, separator: "hyphens", capitalize: false, pin: 6 };
  let words = null;
  let current = "";

  // The app's rule for PINs that are among the first anyone would try.
  const isObviousPIN = (pin) => {
    const digits = [...pin].map(Number);
    const steps = digits.slice(1).map((digit, index) => (digit - digits[index] + 10) % 10);
    if (digits.length < 3 || new Set(steps).size === 1) return true;
    for (let part = 1; part <= digits.length / 2; part++) {
      if (digits.length % part === 0 && digits.every((digit, index) => index < part || digit === digits[index - part])) return true;
    }
    if (digits.length % 2 === 0) {
      if (digits.every((digit, index) => index % 2 === 0 || digit === digits[index - 1])) return true;
      if (digits.length <= 6 && pin === [...pin].reverse().join("")) return true;
    }
    if (["2580", "0852", "147258", "258369", "147369", "159753", "123654", "321654"].includes(pin)) return true;
    return [4, 6, 8].includes(digits.length) && [pin.slice(0, 4), pin.slice(-4)].some((part) => part >= 1920 && part <= 2039);
  };

  const make = () => {
    if (options.tab === "pin") {
      for (;;) {
        const pin = Array.from({ length: options.pin }, () => pick(DIGITS)).join("");
        if (!isObviousPIN(pin)) return pin;
      }
    }
    if (options.tab === "memorable") {
      const separators = SEPARATORS[options.separator];
      return Array.from({ length: options.words }, () => {
        const word = pick(words);
        return options.capitalize ? word[0].toUpperCase() + word.slice(1) : word;
      }).reduce((text, word, index) => text + (index ? pick(separators) : "") + word, "");
    }
    // At least one of each kind that is switched on, like the app.
    const pool = LETTERS + (options.digits ? DIGITS : "") + (options.symbols ? SYMBOLS : "");
    const chars = [pick(LETTERS), ...(options.digits ? [pick(DIGITS)] : []), ...(options.symbols ? [pick(SYMBOLS)] : [])];
    while (chars.length < options.length) chars.push(pick(pool));
    return shuffle(chars).join("");
  };
  // How many guesses it takes, as a power of two. The words and limits are the app's.
  const strength = () => {
    if (options.tab === "pin") return ["Common PINs are left out", "var(--muted)"]; // the app doesn't rate a PIN
    const bits = options.tab === "memorable" ? options.words * Math.log2(words.length) + (options.words - 1) * Math.log2(SEPARATORS[options.separator].length)
      : options.length * Math.log2(52 + (options.digits ? 10 : 0) + (options.symbols ? SYMBOLS.length : 0));
    if (bits < 28) return ["Terrible", "var(--bad)"];
    if (bits < 40) return ["Weak", "var(--bad)"];
    if (bits < 60) return ["Fair", "var(--warn)"];
    if (bits < 80) return ["Good", "var(--good)"];
    return ["Fantastic", "var(--good)"];
  };
  const draw = () => {
    out.classList.toggle("dense", current.length > 40);
    out.replaceChildren(...[...current].map((char, index) => {
      const cell = document.createElement("span");
      cell.style.setProperty("--i", Math.min(index, 40));
      if (/\d/.test(char)) cell.className = "d";
      else if (char === " ") cell.className = "sp";
      else if (!/\p{L}/u.test(char)) cell.className = "s";
      cell.append(char === " " ? "" : char);
      const number = document.createElement("small");
      number.textContent = index + 1;
      cell.append(number);
      return cell;
    }));
    out.setAttribute("aria-label", `The generated password: ${current}`);
    const [label, color] = strength();
    const badge = $("[data-gen-strength]", root);
    badge.textContent = label;
    badge.style.setProperty("--c", color);
    $("[data-gen-bits]", root).textContent = options.tab === "memorable" ? `${options.words} words` : options.tab === "pin" ? `${options.pin} digits` : `${options.length} characters`;
  };
  const refresh = async () => {
    if (options.tab === "memorable" && !words) {
      try { words = await (await fetch("assets/data/words.json")).json(); }
      catch { options.tab = "random"; selectTab(); }
    }
    current = make();
    draw();
  };
  const selectTab = () => {
    for (const tab of $$("[data-gen-tab]", root)) tab.setAttribute("aria-selected", String(tab.dataset.genTab === options.tab));
    for (const panel of $$("[data-gen-panel]", root)) panel.hidden = panel.dataset.genPanel !== options.tab;
  };

  for (const tab of $$("[data-gen-tab]", root)) tab.addEventListener("click", () => { options.tab = tab.dataset.genTab; selectTab(); refresh(); });
  for (const control of $$("[data-gen-opt]", root)) {
    control.addEventListener("input", () => {
      const name = control.dataset.genOpt;
      options[name] = control.type === "checkbox" ? control.checked : control.type === "range" ? Number(control.value) : control.value;
      const shownValue = $(`[data-gen-val="${name}"]`, root);
      if (shownValue) shownValue.textContent = control.value;
      refresh();
    });
  }
  $("[data-gen-new]", root).addEventListener("click", refresh);
  const copy = $("[data-gen-copy]", root);
  copy.addEventListener("click", async () => {
    try { await navigator.clipboard.writeText(current); copy.textContent = "Copied"; }
    catch { copy.textContent = "Couldn't copy"; }
    setTimeout(() => { copy.textContent = "Copy"; }, 1600);
  });
  refresh();
}

// ---------- A live one-time password (RFC 6238) ----------
function oneTimePassword() {
  const root = $("[data-otp]");
  if (!root || !crypto.subtle) return;
  const BASE32 = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
  const secret = (() => { // "JBSWY3DPEHPK3PXP", the example every authenticator guide uses
    let bits = "";
    for (const char of "JBSWY3DPEHPK3PXP") bits += BASE32.indexOf(char).toString(2).padStart(5, "0");
    return new Uint8Array(bits.match(/.{8}/g).map((byte) => parseInt(byte, 2)));
  })();
  const ring = $("[data-otp-ring]", root);
  const length = 2 * Math.PI * 18;
  let step = -1;

  const code = async (counter) => {
    const message = new DataView(new ArrayBuffer(8));
    message.setUint32(4, counter);
    const key = await crypto.subtle.importKey("raw", secret, { name: "HMAC", hash: "SHA-1" }, false, ["sign"]);
    const mac = new Uint8Array(await crypto.subtle.sign("HMAC", key, message));
    const offset = mac[19] & 15;
    const number = ((mac[offset] & 127) << 24 | mac[offset + 1] << 16 | mac[offset + 2] << 8 | mac[offset + 3]) % 1_000_000;
    return String(number).padStart(6, "0");
  };
  const tick = async () => {
    const now = Date.now() / 1000;
    const left = 30 - Math.floor(now % 30);
    $("[data-otp-left]", root).textContent = left;
    ring.style.strokeDashoffset = length * (1 - left / 30);
    root.querySelector(".otp-ring").toggleAttribute("data-low", left <= 5);
    if (Math.floor(now / 30) !== step) {
      step = Math.floor(now / 30);
      const digits = await code(step);
      $("[data-otp-code]", root).textContent = `${digits.slice(0, 3)} ${digits.slice(3)}`;
    }
  };
  tick();
  setInterval(tick, 1000);
}

// ---------- Watchtower, with the app's own sum ----------
function watchtower() {
  const root = $("[data-wt]");
  if (!root) return;
  const HEALTH = { terrible: 0.1, weak: 0.3, fair: 0.7, good: 0.9, excellent: 1 };
  const fresh = () => [
    { title: "Lumen Streaming", color: "#4b9c6b", strength: "weak", vulnerable: true, reused: true, http: true },
    { title: "Tallgrass Market", color: "#3d8f5f", strength: "weak", vulnerable: true, reused: true, http: false },
  ];
  const STRONG = 10; // the other ten logins have nothing to fix
  let items = fresh();
  let shownScore = 0;

  const score = () => {
    let total = STRONG;
    for (const item of items) {
      let health = HEALTH[item.strength];
      if (item.vulnerable) health *= 0.1;
      if (item.reused) health *= 0.4;
      if (item.http) health *= 0.9;
      total += health;
    }
    return Math.round(total / (STRONG + items.length) * 1000);
  };
  const rating = (value) => value < 250 ? "Terrible" : value < 500 ? "Weak" : value < 700 ? "Fair" : value < 900 ? "Good" : "Fantastic";
  const countTo = (target) => {
    const label = $("[data-wt-score]", root);
    const from = shownScore;
    const started = performance.now();
    const frame = (now) => {
      const progress = reducedMotion() ? 1 : Math.min((now - started) / 900, 1);
      shownScore = Math.round(from + (target - from) * (1 - (1 - progress) ** 3));
      label.textContent = shownScore;
      if (progress < 1) requestAnimationFrame(frame);
    };
    requestAnimationFrame(frame);
  };
  const render = () => {
    const value = score();
    $("[data-wt-arc]", root).style.strokeDashoffset = 1000 - value;
    $("[data-wt-rating]", root).textContent = rating(value);
    countTo(value);

    const weak = items.filter((item) => item.strength === "weak").length;
    $("[data-wt-bar]", root).innerHTML = `<i style="--n:${STRONG + items.length - weak};--c:var(--good)"></i>` + (weak ? `<i style="--n:${weak};--c:var(--warn)"></i>` : "");
    $("[data-wt-legend]", root).innerHTML = `<span style="--c:var(--good)">Fantastic ${STRONG + items.length - weak}</span>` + (weak ? `<span style="--c:var(--warn)">Weak ${weak}</span>` : "");

    $("[data-wt-items]", root).replaceChildren(...items.map((item, index) => {
      const problems = [item.vulnerable && "Vulnerable password", item.reused && "Reused password", item.strength === "weak" && "Weak password", item.http && "Unsecured website"].filter(Boolean);
      const row = document.createElement("li");
      row.innerHTML = `<span class="tile"></span><b></b><div class="wt-tags"></div><div class="wt-fix"></div>`;
      $(".tile", row).textContent = initials(item.title);
      $(".tile", row).style.background = item.color;
      $("b", row).textContent = item.title;
      $(".wt-tags", row).innerHTML = problems.length ? problems.map((problem) => `<span>${problem}</span>`).join("") : `<span class="ok">Nothing to fix</span>`;
      const fixes = $(".wt-fix", row);
      if (item.strength === "weak") fixes.insertAdjacentHTML("beforeend", `<button type="button" class="btn btn-primary btn-small" data-wt-fix="password" data-index="${index}">Change Password</button>`);
      if (item.http) fixes.insertAdjacentHTML("beforeend", `<button type="button" class="btn btn-quiet btn-small" data-wt-fix="https" data-index="${index}">Use HTTPS</button>`);
      return row;
    }));
    $("[data-wt-clear]", root).hidden = items.some((item) => item.strength === "weak" || item.http);
  };

  root.addEventListener("click", (event) => {
    const button = event.target.closest("[data-wt-fix]");
    if (button) {
      const item = items[Number(button.dataset.index)];
      if (button.dataset.wtFix === "https") item.http = false;
      else {
        Object.assign(item, { strength: "excellent", vulnerable: false, reused: false });
        for (const other of items) other.reused = false; // the two no longer share a password
      }
      render();
    } else if (event.target.closest("[data-wt-reset]")) {
      items = fresh();
      render();
    }
  });

  // Start when it comes into view, so the dial is seen filling up.
  const observer = new IntersectionObserver((entries) => {
    if (!entries.some((entry) => entry.isIntersecting)) return;
    observer.disconnect();
    render();
  }, { threshold: 0.35 });
  observer.observe(root);
}

// ---------- The 22 types of items ----------
function itemTypes() {
  const list = $("[data-types]");
  if (!list) return;
  const TYPES = ["Login", "Password", "Secure Note", "Credit Card", "Bank Account", "Identity", "Passport", "Driver License", "Social Security Number",
    "Document", "Medical Record", "Membership", "Reward Program", "Outdoor License", "Email Account", "Wireless Router", "Software License",
    "Crypto Wallet", "Server", "Database", "API Credential", "SSH Key"];
  list.replaceChildren(...TYPES.map((name, index) => {
    const row = document.createElement("li");
    const tile = document.createElement("i");
    tile.style.setProperty("--c", `oklch(62% 0.16 ${(264 + index * 49) % 360})`);
    row.append(tile, name);
    return row;
  }));
}

// ---------- A pretend terminal ----------
function terminal() {
  const root = $("[data-term]");
  if (!root) return;
  const body = $("[data-term-body]", root);
  const ask = $("[data-term-ask]", root);
  let busy = false;

  const colored = (password) => [...password].map((char) => /\d/.test(char) ? `<span class="d">${char}</span>` : /[a-z]/i.test(char) ? char : `<span class="s">${char.replace("&", "&amp;").replace("<", "&lt;")}</span>`).join("");
  const SCRIPTS = {
    list: { command: "passwards vault list", output: () => `<span class="out">${crypto.randomUUID().toUpperCase()}\tPersonal\n${crypto.randomUUID().toUpperCase()}\tWork</span>` },
    get: {
      command: `passwards item get "Harbor Bank" --fields username,password`, asks: "Terminal wants to read “Harbor Bank”.",
      output: () => `<span class="out">maya.lindqvist@fastmail.example\n${colored("Vq7#tulip-Marlin-52-oboe")}</span>`,
      denied: `<span class="no">Not approved.</span> <span class="out">(exit code 7)</span>`,
    },
    read: {
      command: `passwards read "op://Personal/Harbor Bank/password"`, asks: "Terminal wants to read “Harbor Bank”.",
      output: () => `<span class="out">${colored("Vq7#tulip-Marlin-52-oboe")}</span>`,
      denied: `<span class="no">Not approved.</span> <span class="out">(exit code 7)</span>`,
    },
    generate: {
      command: "passwards generate --length 24",
      output: () => `<span class="out">${colored(Array.from({ length: 24 }, () => pick("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!@#$%^&*()_+-=[]{};:,.<>?")).join(""))}</span>`,
    },
    push: {
      command: "git push origin main", asks: "Terminal wants to use the SSH key “GitHub”.",
      output: () => `<span class="out">To github.com:maya/garden-notes.git\n   3f2a91c..8b1d4e0  main -> main</span>`,
      denied: `<span class="no">sign_and_send_pubkey: signing failed: agent refused operation\nPermission denied (publickey).</span>`,
    },
  };

  const prompt = () => { body.insertAdjacentHTML("beforeend", `<div class="cmd"><span data-typing></span><span class="caret"></span></div>`); body.scrollTop = body.scrollHeight; };
  const print = (html) => { body.insertAdjacentHTML("beforeend", `<div>${html}</div>`); body.scrollTop = body.scrollHeight; };
  const answer = (text) => new Promise((resolve) => {
    $("[data-term-ask-text]", root).textContent = text;
    ask.hidden = false;
    $("[data-term-approve]", root).focus({ preventScroll: true });
    const done = (approved) => () => { ask.hidden = true; resolve(approved); };
    $("[data-term-approve]", root).onclick = done(true);
    $("[data-term-deny]", root).onclick = done(false);
  });

  const run = async (name) => {
    if (busy) return;
    busy = true;
    const script = SCRIPTS[name];
    const line = $("[data-typing]", body);
    for (const char of script.command) {
      line.textContent += char;
      if (!reducedMotion()) await wait(14);
    }
    line.removeAttribute("data-typing");
    $(".caret", body)?.remove();
    const approved = script.asks ? await answer(script.asks) : true;
    if (script.asks && approved) print(`<span class="ok">Approved with Touch ID.</span>`);
    print(approved ? script.output() : script.denied);
    prompt();
    busy = false;
  };
  for (const button of $$("[data-term-run]")) button.addEventListener("click", () => run(button.dataset.termRun));
  prompt();
}

// ---------- The picture of an Emergency Kit ----------
function emergencyKit() {
  const key = $("[data-kit-key]");
  const code = $("[data-kit-code]");
  if (key) key.textContent = makeSecretKey();
  if (!code) return;
  // Only decoration: random squares that no camera can read.
  for (let index = 0; index < 81; index++) {
    const square = document.createElement("i");
    if (randomBelow(2)) square.className = "o";
    code.append(square);
  }
}
