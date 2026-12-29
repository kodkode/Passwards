// Passwards background service worker.
//
// Speaks the app's wire protocol over native messaging: one-time X25519
// pairing (user approves a verification code in the app), then per-connection
// session keys (HKDF bound to the pairing secret) sealing every RPC with
// AES-256-GCM. Mirrors BrowserChannelCrypto.swift — labels and byte orders
// are the wire contract.

const HOST = "com.michael.passwards";

// What this extension speaks. The app says its own version in `status`; an app
// that says nothing is version 1, and gets only the requests it knows.
const VERSION = 2;

// chrome.* exists in Chrome/Brave and Safari alike; prefer browser.* when the
// engine defines it. connectNative routes to the native messaging host on
// Chrome and to the embedded app-extension on Safari — the wire protocol below
// is identical, and every message carries a per-port `cid` so the app can
// resume a session even if Safari's relay drops and reopens its socket.
const api = (typeof browser !== "undefined" && browser.runtime) ? browser : chrome;

const enc = new TextEncoder();
const b64 = {
  encode: (bytes) => btoa(String.fromCharCode(...new Uint8Array(bytes))),
  decode: (s) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0)),
};

// ---------------------------------------------------------------- crypto

async function hkdf(ikmBytes, saltBytes, infoBytes, lengthBytes) {
  const key = await crypto.subtle.importKey("raw", ikmBytes, "HKDF", false, ["deriveBits"]);
  const bits = await crypto.subtle.deriveBits(
    { name: "HKDF", hash: "SHA-256", salt: saltBytes, info: infoBytes },
    key,
    lengthBytes * 8
  );
  return new Uint8Array(bits);
}

async function x25519Generate() {
  return crypto.subtle.generateKey({ name: "X25519" }, true, ["deriveBits"]);
}

async function x25519SharedSecret(privateKey, peerPublicRaw) {
  const peer = await crypto.subtle.importKey("raw", peerPublicRaw, { name: "X25519" }, false, []);
  const bits = await crypto.subtle.deriveBits({ name: "X25519", public: peer }, privateKey, 256);
  return new Uint8Array(bits);
}

function concatBytes(...parts) {
  const total = parts.reduce((n, p) => n + p.length, 0);
  const out = new Uint8Array(total);
  let offset = 0;
  for (const p of parts) { out.set(p, offset); offset += p.length; }
  return out;
}

// nonce = 4-byte BE direction + 8-byte BE counter; AAD repeats both.
function nonceFor(direction, seq) {
  const out = new Uint8Array(12);
  const view = new DataView(out.buffer);
  view.setUint32(0, direction);
  view.setBigUint64(4, BigInt(seq));
  return out;
}

async function sealRequest(keyBytes, seq, obj, cid) {
  const key = await crypto.subtle.importKey("raw", keyBytes, "AES-GCM", false, ["encrypt"]);
  const nonce = nonceFor(1, seq); // extension → app
  const box = await crypto.subtle.encrypt(
    { name: "AES-GCM", iv: nonce, additionalData: enc.encode(`2pw-enc-1-${seq}`) },
    key,
    enc.encode(JSON.stringify(obj))
  );
  return { type: "enc", cid, seq, payload: b64.encode(concatBytes(nonce, new Uint8Array(box))) };
}

async function openResponse(keyBytes, expectedSeq, message) {
  if (message.type === "error") {
    throw Object.assign(new Error(message.message || "refused"), { refused: true });
  }
  if (message.type !== "enc" || message.seq !== expectedSeq) throw new Error("bad sequence");
  const combined = b64.decode(message.payload);
  const key = await crypto.subtle.importKey("raw", keyBytes, "AES-GCM", false, ["decrypt"]);
  const plain = await crypto.subtle.decrypt(
    { name: "AES-GCM", iv: combined.slice(0, 12), additionalData: enc.encode(`2pw-enc-2-${expectedSeq}`) },
    key,
    combined.slice(12)
  );
  return JSON.parse(new TextDecoder().decode(plain));
}

async function pairingFromShared(sharedSecret, extPub, appPub) {
  const secret = await hkdf(
    sharedSecret, enc.encode("2pw-browser-pairing-v1"), concatBytes(extPub, appPub), 32);
  const codeBytes = await hkdf(secret, new Uint8Array(0), enc.encode("2pw-verification-code"), 4);
  const code = String(new DataView(codeBytes.buffer).getUint32(0) % 1000000).padStart(6, "0");
  return { secret, code };
}

// The app commits to its key before seeing ours, so nobody in between can search
// for keys that make both 6-digit codes match. Mirrors BrowserChannelCrypto.
async function pairingCommitment(appPub) {
  const input = concatBytes(enc.encode("2pw-pairing-commit-v2"), appPub);
  return b64.encode(await crypto.subtle.digest("SHA-256", input));
}

async function sessionKeysFromShared(sharedSecret, pairingSecret, extEphPub, appEphPub) {
  const material = await hkdf(
    sharedSecret, pairingSecret,
    concatBytes(enc.encode("2pw-browser-session-v1"), extEphPub, appEphPub), 64);
  return { send: material.slice(0, 32), receive: material.slice(32, 64) };
}

// ---------------------------------------------------------------- transport

let session = null; // {port, cid, send, receive, sendSeq, recvSeq, rpcID, busy}
let starting = null; // {launch, done}: the handshake in progress, so two requests share one

// For requests nobody clicked for: they reach the app if it runs, but never open it.
const PASSIVE = { launch: false };

// The name shown for this browser in the app. Only a label.
function browserName({ brands = [], userAgent = "" } = {}) {
  const known = ["Brave", "Microsoft Edge", "Vivaldi", "Opera", "Google Chrome", "Chromium"];
  const names = brands.map((b) => b.brand);
  const brand = known.find((name) => names.includes(name));
  if (brand) return brand;
  return /Safari\//.test(userAgent) && !/Chrome\//.test(userAgent) ? "Safari" : undefined;
}

const client = () => browserName({
  brands: globalThis.navigator?.userAgentData?.brands,
  userAgent: globalThis.navigator?.userAgent,
});

function connectPort() {
  return api.runtime.connectNative(HOST);
}

function postRaw(port, message) {
  port.postMessage(message);
}

// One in-flight wire exchange at a time keeps the seq counters in lockstep.
function nextFromPort(port) {
  return new Promise((resolve, reject) => {
    const onMessage = (m) => { cleanup(); resolve(m); };
    const onDisconnect = () => { cleanup(); reject(new Error(api.runtime.lastError?.message || "disconnected")); };
    const cleanup = () => {
      port.onMessage.removeListener(onMessage);
      port.onDisconnect.removeListener(onDisconnect);
    };
    port.onMessage.addListener(onMessage);
    port.onDisconnect.addListener(onDisconnect);
  });
}

async function getStoredPairing() {
  const data = await chrome.storage.local.get(["staticKeyPair", "pairingSecret"]);
  return data.pairingSecret ? data : null;
}

// Pair with the app. onCode is called with the verification code so the
// popup can display it while the user approves in Passwards.
async function pair(onCode) {
  const keyPair = await x25519Generate();
  const extPub = new Uint8Array(await crypto.subtle.exportKey("raw", keyPair.publicKey));
  const cid = crypto.randomUUID();

  const port = connectPort();
  try {
    postRaw(port, { type: "pair-request", cid, allowLaunch: true });
    const commit = await nextFromPort(port);
    if (commit.type === "error") throw new Error(commit.message);
    if (commit.type !== "pair-commit" || !commit.commitment) throw new Error("unexpected " + commit.type);

    postRaw(port, { type: "pair-key", cid, publicKey: b64.encode(extPub), client: client() });
    const response = await nextFromPort(port);
    if (response.type === "error") throw new Error(response.message);
    if (response.type !== "pair-response") throw new Error("unexpected " + response.type);

    const appPub = b64.decode(response.publicKey);
    if (await pairingCommitment(appPub) !== commit.commitment) throw new Error("the connection was tampered with");
    const shared = await x25519SharedSecret(keyPair.privateKey, appPub);
    const { secret, code } = await pairingFromShared(shared, extPub, appPub);
    onCode?.(code);

    // The app shows the same code and waits for the user. We can't be handed an
    // unsolicited confirmation on Safari, so poll for the verdict.
    for (;;) {
      postRaw(port, { type: "pair-poll", cid });
      const verdict = await nextFromPort(port);
      if (verdict.type === "pair-confirmed") break;
      if (verdict.type === "pair-rejected") throw new Error("pairing rejected");
      if (verdict.type === "error") throw new Error(verdict.message || "pairing failed");
      // pair-pending → wait briefly, then poll again.
      await new Promise((r) => setTimeout(r, 400));
    }

    await chrome.storage.local.set({
      staticKeyPair: {
        privateJwk: await crypto.subtle.exportKey("jwk", keyPair.privateKey),
        publicRaw: b64.encode(extPub),
      },
      pairingSecret: b64.encode(secret),
    });
    session = null; // belongs to the pairing before this one
  } finally {
    port.disconnect();
  }
}

async function startSession(launch) {
  const stored = await getStoredPairing();
  if (!stored) throw new Error("not-paired");

  const eph = await x25519Generate();
  const ephPub = new Uint8Array(await crypto.subtle.exportKey("raw", eph.publicKey));
  const cid = crypto.randomUUID();
  const port = connectPort();
  postRaw(port, {
    type: "session-start",
    cid,
    allowLaunch: launch,
    publicKey: stored.staticKeyPair.publicRaw,
    ephemeralKey: b64.encode(ephPub),
    client: client(),
  });
  const accept = await nextFromPort(port);
  if (accept.type === "error") {
    port.disconnect();
    if (accept.message === "not paired") {
      // The app forgot us (e.g. Keychain reset) — force a fresh pairing.
      await chrome.storage.local.remove(["staticKeyPair", "pairingSecret"]);
      throw new Error("not-paired");
    }
    throw new Error(accept.message);
  }
  if (accept.type !== "session-accept") { port.disconnect(); throw new Error("unexpected " + accept.type); }

  const appEphPub = b64.decode(accept.ephemeralKey);
  const shared = await x25519SharedSecret(eph.privateKey, appEphPub);
  const keys = await sessionKeysFromShared(shared, b64.decode(stored.pairingSecret), ephPub, appEphPub);

  session = { port, cid, send: keys.send, receive: keys.receive, sendSeq: 0, recvSeq: 0, rpcID: 0, busy: Promise.resolve() };
  port.onDisconnect.addListener(() => { if (session?.port === port) session = null; });
  return session;
}

// Asking these twice does no harm. The others change something or put a Touch ID
// question on screen, so they are only repeated when the app refused them unseen.
const REPEATABLE = new Set(["status", "credentials.query", "item.icons", "login.check", "password.generate"]);

async function connect(launch) {
  // A click doesn't share the fate of a passive request that may not open the app.
  if (starting && launch && !starting.launch) await starting.done.catch(() => {});
  if (session) return;
  starting ??= { launch, done: startSession(launch).finally(() => { starting = null; }) };
  await starting.done;
}

async function rpc(method, params = {}, { launch = true } = {}, retried = false) {
  if (!session) await connect(launch);
  const s = session;
  if (!s) throw new Error("disconnected");
  // Serialize exchanges so seq counters match the app's expectations.
  const run = s.busy.then(async () => {
    const request = { id: ++s.rpcID, method, ...params };
    const reply = nextFromPort(s.port);
    postRaw(s.port, await sealRequest(s.send, s.sendSeq, request, s.cid));
    s.sendSeq += 1;
    const opened = await openResponse(s.receive, s.recvSeq, await reply);
    s.recvSeq += 1;
    return opened;
  });
  s.busy = run.catch(() => {});
  try {
    return await run;
  } catch (error) {
    if (session === s) session = null;
    try { s.port.disconnect(); } catch {}
    // The app may have expired or lost this cid's session (Safari relay
    // reconnects, idle TTL, or service-worker suspension). Re-handshake once
    // and retry transparently before surfacing the failure.
    if (!retried && (error.refused || REPEATABLE.has(method))) return rpc(method, params, { launch }, true);
    throw error;
  }
}

// ---------------------------------------------------------------- captured logins

// A login just typed into a page, kept until the user answers "save it?". It
// stays in the worker's memory and never goes back to any page, so it doesn't
// matter where the sign-in redirects to: the offer is always for the page it was
// typed on, and only its site and username are shown.
const CAPTURE_TTL = 3 * 60 * 1000;
// An offer that was on screen this long and got ignored isn't repeated.
const OFFER_SEEN = 15 * 1000;

function createCaptures(now = Date.now) {
  const byTab = new Map();
  return {
    // `url` is the page's own address as the browser reports it, never the tab's:
    // that one may already belong to the next page.
    // `filledID` is the login the user had filled for it, `page` its number,
    // `otherNames` what else the user was called while signing in: see `createFills`.
    add(tabId, url, { username = "", password, kind = "login", title = "" }, filledID, page, otherNames = []) {
      if (!password) return;
      byTab.set(tabId, { url, username, password, kind, title, filledID, page, otherNames, at: now() });
    },
    get(tabId) {
      const entry = byTab.get(tabId);
      if (entry && now() - entry.at > CAPTURE_TTL) { byTab.delete(tabId); return undefined; }
      return entry;
    },
    drop(tabId) { byTab.delete(tabId); },
    clear() { byTab.clear(); },
    // What a page asking "anything to save?" may be offered. The sign-in failed
    // when the same site shows its sign-in form again.
    forPage(tabId, pageUrl, showsLoginForm) {
      const entry = this.get(tabId);
      if (!entry) return undefined;
      const failed = entry.kind === "login" && showsLoginForm && sameOrigin(entry.url, pageUrl);
      const ignored = entry.offeredAt !== undefined && now() - entry.offeredAt > OFFER_SEEN;
      if (failed || ignored) { byTab.delete(tabId); return undefined; }
      return entry;
    },
    markOffered(entry) { entry.offeredAt ??= now(); },
  };
}

function sameOrigin(a, b) {
  try { return new URL(a).origin === new URL(b).origin; } catch { return false; }
}

// The same rule as `BrowserLogins.sameUsername` in the app.
function sameUsername(username, logins) {
  const exact = logins.filter((l) => l.username === username);
  return exact.length ? exact : logins.filter((l) => l.username.toLowerCase() === username.toLowerCase());
}

// What the save dialog starts with, or null when there is nothing to save.
// `check` is the app's answer to login.check.
function saveOffer(entry, check, lastFilledID) {
  if (!check || check.error || !check.matches || check.unchanged) return null;
  const candidates = check.candidates ?? check.matches;
  const isChange = entry.kind === "change";
  // Not simply `check.matches`: apps before the fix of 2026-12-30 put the first of
  // several logins with the same username there.
  const same = sameUsername(entry.username, candidates);
  // Many change-password pages don't say whose password it is.
  const possible = entry.username && (same.length || !isChange) ? same : candidates;
  const only = entry.username ? same : candidates;
  // The site may have rewritten the name into that of another login. If a name used
  // before leads elsewhere, only the user can tell which one it is.
  const others = (entry.otherNames ?? []).flatMap((name) => sameUsername(name, candidates));
  const isUnclear = entry.username && same.length > 0 && others.some((login) => !same.includes(login));
  // Never a guess: the only one there is, or the one the user has just filled.
  const existing = isUnclear ? undefined
    : only.length === 1 ? only[0] : possible.find((c) => c.itemID === lastFilledID);
  return {
    site: new URL(entry.url).hostname,
    title: entry.title,
    username: entry.username,
    passwordLength: [...entry.password].length,
    // An update without an itemID: the user has to choose which login it was.
    mode: existing || same.length || (isChange && !entry.username && candidates.length) ? "update" : "new",
    itemID: existing?.itemID ?? null,
    // An app from before version 2 decides by itself; then there is no choice.
    canChoose: !!check.candidates,
    candidates,
    vaults: check.vaults ?? [],
  };
}

// Who is signing in, in each tab: the login filled last, and the name sent in step one of
// a two-step sign-in. A filled login counts for one sign-in, because the next one may be
// typed by hand for another login with the same username.
function createFills(now = Date.now) {
  const byTab = new Map();
  const pages = new Map(); // how many pages each tab has shown
  // tabId -> { url, username, others, page, at, signedIn }. `others`: different names in
  // the same sign-in, because the site rewrote the name or the user typed over it.
  const names = new Map();
  const nameFor = (tabId, url) => {
    const name = names.get(tabId);
    return name && now() - name.at <= CAPTURE_TTL && sameOrigin(name.url, url) ? name : undefined;
  };
  const namesOf = (fill) => [fill?.username, fill?.sent?.username].filter(Boolean);
  return {
    // To be asked before waiting for something: another number later means that the page
    // it was for is gone.
    page(tabId) { return pages.get(tabId) ?? 0; },
    // `onlyUsername`: step one of a sign-in, so it goes on with the next page. Returns a
    // function that undoes it. `username` is the name that was filled, if it is known.
    add(tabId, url, itemID, onlyUsername = false, page = this.page(tabId), username = undefined) {
      if (page !== this.page(tabId)) return () => {};
      const before = byTab.get(tabId), fill = { url, itemID, onlyUsername, username, at: now() };
      byTab.set(tabId, fill);
      // Newer than who signed in before. On the same page that sign-in may still go on.
      const name = names.get(tabId);
      if (name?.signedIn && name.page !== page) names.delete(tabId);
      else if (name) name.signedIn = false;
      return () => {
        if (byTab.get(tabId) !== fill) return;
        if (before && page === this.page(tabId)) byTab.set(tabId, before);
        else byTab.delete(tabId);
      };
    },
    // The name of a login picked in step one, once the app has said it.
    named(tabId, itemID, username) {
      const fill = byTab.get(tabId);
      if (fill?.itemID === itemID) fill.username ??= username;
    },
    get(tabId, url) {
      const fill = byTab.get(tabId);
      if (fill && now() - fill.at > CAPTURE_TTL) { byTab.delete(tabId); return undefined; }
      return fill && sameOrigin(fill.url, url) ? fill.itemID : undefined;
    },
    // Step one is sent. Once more from another page, or with another name, is another
    // sign-in, typed by hand.
    usernameSent(tabId, url, username) {
      const before = nameFor(tabId, url);
      const isRewritten = before && before.username.toLowerCase() === username.toLowerCase();
      const others = isRewritten ? [before.username, ...before.others].filter((name) => name !== username) : [];
      names.set(tabId, { url, username, others, page: this.page(tabId), at: now() });
      const fill = byTab.get(tabId);
      if (!fill?.onlyUsername || fill.signedIn) return;
      const sent = { username, page: this.page(tabId) };
      if (fill.sent && (fill.sent.username !== sent.username || fill.sent.page !== sent.page)) byTab.delete(tabId);
      else fill.sent = sent;
    },
    // For a page that doesn't show the name. A form for changing a password belongs to
    // whoever has signed in, not to a name for which no password was sent or accepted.
    username(tabId, url, kind) {
      const name = nameFor(tabId, url);
      if (!name || (kind === "change" && !name.signedIn)) return "";
      return name.username;
    },
    // Different names than `username` in the sign-in that a captured password is about.
    otherNames(tabId, url, kind, username) {
      if (!username) return [];
      const fill = this.get(tabId, url) ? byTab.get(tabId) : undefined, name = nameFor(tabId, url);
      // Both fields filled, and nothing typed over: that settles it.
      if (fill && !fill.onlyUsername && !fill.signedIn && fill.username === username) return [];
      const isChange = kind === "change";
      const isOver = !isChange && name?.signedIn && name.page !== this.page(tabId) && name.username !== username;
      const all = [...(fill && (isChange || !fill.signedIn) ? namesOf(fill) : []),
        ...(name && !isOver ? [name.username, ...name.others] : [])];
      return [...new Set(all)].filter((other) => other !== username);
    },
    // The filled fields are gone, unless they were sent. After step one, another website
    // means that the user has given up.
    pageLoaded(tabId, url) {
      pages.set(tabId, this.page(tabId) + 1);
      const fill = byTab.get(tabId);
      if (fill && !fill.signedIn && !(fill.sent && sameOrigin(fill.url, url))) byTab.delete(tabId);
      const name = names.get(tabId);
      if (name && !name.signedIn && !sameOrigin(name.url, url)) names.delete(tabId);
    },
    // Which login a captured password belongs to, if that is known.
    take(tabId, url, kind, username) {
      if (kind !== "change") {
        const others = this.otherNames(tabId, url, kind, username);
        if (others.length || (username && nameFor(tabId, url)?.username === username)) {
          names.set(tabId, { url, username, others, page: this.page(tabId), at: now(), signedIn: true });
        } else names.delete(tabId); // someone else, on a page that shows the name
        // Typed over, or rewritten.
        if (username && namesOf(byTab.get(tabId)).some((name) => name !== username)) byTab.delete(tabId);
      }
      const itemID = this.get(tabId, url), fill = byTab.get(tabId);
      if (!itemID) return undefined;
      // A new password is for whoever has signed in, and can take several attempts.
      if (kind === "change") return fill.onlyUsername && !fill.signedIn ? undefined : itemID;
      if (fill.signedIn) { byTab.delete(tabId); return undefined; }
      Object.assign(fill, { signedIn: true, at: now() });
      return itemID;
    },
    // Filled after the last sign-in.
    isNew(tabId) { return !!byTab.get(tabId) && !byTab.get(tabId).signedIn; },
    // Signed in with another password than the saved one, or not at all: perhaps as someone else.
    doubt(tabId) { if (byTab.get(tabId)?.signedIn) byTab.delete(tabId); },
    // The site didn't accept the password, or that isn't known. The name stays for
    // another attempt.
    refused(tabId) {
      this.doubt(tabId);
      if (names.has(tabId)) names.get(tabId).signedIn = false;
    },
    // The page had no fields for it.
    failed(tabId, itemID) {
      const fill = byTab.get(tabId);
      if (fill?.itemID === itemID && !fill.signedIn) byTab.delete(tabId);
    },
    drop(tabId) { for (const map of [byTab, pages, names]) map.delete(tabId); },
  };
}

const captures = createCaptures();
const fills = createFills();

function forgetTab(tabId) {
  captures.drop(tabId);
  fills.drop(tabId);
}

// ---------------------------------------------------------------- settings (no secrets)

async function hiddenSites() {
  return (await chrome.storage.local.get(["hiddenSites"])).hiddenSites ?? [];
}

async function isHidden(url) {
  return (await hiddenSites()).includes(new URL(url).origin);
}

async function savedRecipe() {
  return (await chrome.storage.local.get(["recipe"])).recipe ?? { kind: "smart" };
}

// ---------------------------------------------------------------- routing

let appVersion = 1;

async function appState(options) {
  if (!(await getStoredPairing())) return { paired: false };
  let status;
  try {
    status = await rpc("status", {}, options);
  } catch (error) {
    // Disconnected from the app's side: the pairing is gone by now.
    if (!(await getStoredPairing())) return { paired: false };
    throw error;
  }
  appVersion = status.version ?? 1;
  if (status.locked) captures.clear(); // nothing typed outlives a lock
  return { paired: true, locked: !!status.locked, version: appVersion };
}

// A short mark on the toolbar button: the popup is usually gone by the time a
// fill or copy it started is done.
function flash(error) {
  chrome.action?.setBadgeBackgroundColor?.({ color: "#d9362f" });
  chrome.action?.setBadgeText?.({ text: error ? "!" : "" });
  if (error) setTimeout(() => chrome.action?.setBadgeText?.({ text: "" }), 4000);
}

async function flashing(work) {
  try {
    const result = await work();
    flash(result?.error || result?.filled === false || result?.locked);
    return result;
  } catch (error) {
    flash(true);
    throw error;
  }
}

// Asked by the popup. The tab may have moved to another site during Touch ID;
// the page refuses the fill unless its origin is still the one approved.
async function fillTab({ tabId, url, itemID }) {
  const creds = await rpc("credentials.fill", { url, itemID });
  if (creds.password == null) return { error: creds.error ?? "Passwards is locked" };
  const page = fills.page(tabId); // the one that is filled, perhaps not the one before Touch ID
  const result = await chrome.tabs.sendMessage(tabId, {
    cmd: "fill-form", origin: new URL(url).origin, username: creds.username, password: creds.password,
  });
  if (result?.filled) fills.add(tabId, url, itemID, result.onlyUsername, page, creds.username);
  return result;
}

// The app asks, then hands the login to the next page of that site, once.
async function openAndFill({ itemID, url }) {
  const reply = await rpc("app.open", { action: "fill", itemID, url });
  if (reply.error || reply.locked) return reply;
  await chrome.tabs.create({ url });
  return { filled: true };
}

// Keeps a generated password the page took in the app's history of them. Filling
// it worked either way, so a failure here is no news for the user.
function noteUsed(password) {
  if (appVersion >= 3) rpc("password.used", { password }, PASSIVE).catch(() => {});
}

async function fillCodeInTab({ tabId, url, itemID }) {
  const result = await rpc("code.fill", { url, itemID });
  if (!result.code) return { error: result.error ?? "Passwards is locked" };
  return chrome.tabs.sendMessage(tabId, { cmd: "fill-code", origin: new URL(url).origin, code: result.code });
}

async function allItems() {
  if (appVersion < 2) return rpc("credentials.query");
  const items = [];
  let page, offset = 0;
  do {
    page = await rpc("credentials.query", { detail: true, offset });
    if (page.error || page.locked) return page;
    items.push(...page.matches);
    offset = page.next;
  } while (offset);
  return { matches: items, vaults: page.vaults };
}

// Content scripts. They run beside pages we can't trust, so they can only ask
// about their own address (`url`, from the browser, not from the message), and
// only get names, except for the one login the user approved in the app.
const PAGE_COMMANDS = {
  async "page-logins"(message, { url, sender }) {
    if (await isHidden(url)) return { hidden: true };
    const state = await appState(PASSIVE);
    if (!state.paired || state.locked) return state;
    const result = await rpc("credentials.query", { url }, PASSIVE);
    const matches = result.matches ?? [];
    const last = fills.get(sender.tab.id, url);
    matches.sort((a, b) => (b.itemID === last) - (a.itemID === last));
    const icons = state.version >= 2 && matches.length
      ? (await rpc("item.icons", { itemIDs: matches.slice(0, 30).map((m) => m.itemID) }, PASSIVE)).icons : {};
    return { ...state, matches, icons };
  },

  // Its name was filled in step one of a sign-in: step two lists it first.
  async "picked-login"({ itemID }, { url, sender }) {
    // At once: step one may be sent before the app has answered.
    const undo = fills.add(sender.tab.id, url, itemID, true);
    let isKnown = false;
    try {
      const { matches = [] } = await rpc("credentials.query", { url }, PASSIVE);
      const match = matches.find((login) => login.itemID === itemID);
      isKnown = !!match;
      if (match) fills.named(sender.tab.id, itemID, match.username);
    } finally {
      if (!isKnown) undo();
    }
    return {};
  },

  async "fill-item"(message, { url, sender }) {
    if (!sender.tab.active) return { error: "not in front" };
    const page = fills.page(sender.tab.id);
    const creds = await rpc("credentials.fill", { url, itemID: message.itemID });
    if (creds.password == null) return { error: creds.error ?? "Passwards is locked" };
    // Reloaded, or left, while the app asked.
    if (page !== fills.page(sender.tab.id)) return { error: "the page changed" };
    fills.add(sender.tab.id, url, message.itemID, false, page, creds.username);
    return { username: creds.username, password: creds.password };
  },
  async "not-filled"({ itemID }, { sender }) { fills.failed(sender.tab.id, itemID); return {}; },

  async "fill-item-code"(message, { url, sender }) {
    if (!sender.tab.active) return { error: "not in front" };
    const result = await rpc("code.fill", { url, itemID: message.itemID });
    return result.code ? { code: result.code } : { error: result.error ?? "Passwards is locked" };
  },

  async "suggest-password"(message) {
    let recipe = await savedRecipe();
    if (recipe.kind === "pin") recipe = { kind: "smart" }; // too weak for a website
    const result = await rpc("password.generate", { recipe: { ...recipe, maxLength: message.maxLength } }, PASSIVE);
    return { password: result.generated, error: result.error };
  },
  // The app takes only a password it generated itself.
  "used-password"({ password }) { noteUsed(password); return {}; },

  // The page we opened is in front; a background tab didn't ask.
  // Every page sends this first.
  async "pending-fill"(message, { url, sender }) {
    fills.pageLoaded(sender.tab.id, url);
    if (!sender.tab.active) return {};
    // Don't trigger pairing UI from a page load; only ask when paired.
    if (!(await getStoredPairing())) return {};
    return rpc("fill.pending", { url }, PASSIVE);
  },

  // Back from the browser's memory, as it was left; it doesn't start again.
  async "page-shown"(message, { url, sender }) { fills.pageLoaded(sender.tab.id, url); return {}; },

  async "remember-username"(message, { url, sender }) {
    fills.usernameSent(sender.tab.id, url, message.username);
    return {};
  },

  async "capture"(message, { url, sender }) {
    if (await isHidden(url)) return {};
    const { kind } = message.captured;
    const before = captures.get(sender.tab.id), page = fills.page(sender.tab.id);
    // The sign-in form turned into this one on the same page: perhaps because it failed.
    if (kind === "change" && before && before.kind !== "change" && before.page === page && !before.offeredAt) fills.refused(sender.tab.id);
    const login = { ...message.captured, username: message.captured.username || fills.username(sender.tab.id, url, kind) };
    // A double click sends the same sign-in twice, from the same page.
    const isSame = before?.kind === login.kind && before.username === login.username && before.password === login.password
      && before.page === page && !fills.isNew(sender.tab.id);
    const otherNames = isSame ? before.otherNames : fills.otherNames(sender.tab.id, url, kind, login.username);
    const filledID = isSame ? before.filledID : fills.take(sender.tab.id, url, kind, login.username);
    captures.add(sender.tab.id, url, login, filledID, page, otherNames);
    setTimeout(() => captures.get(sender.tab.id), CAPTURE_TTL + 1000); // drops it if it is still there
    return {};
  },

  async "has-capture"(message, { sender }) { return { captured: !!captures.get(sender.tab.id) }; },

  // Never answers with the password that was typed.
  async "save-offer"(message, { url, sender }) {
    const before = captures.get(sender.tab.id);
    const entry = captures.forPage(sender.tab.id, url, message.showsLoginForm);
    if (!entry) {
      if (before && message.showsLoginForm) fills.refused(sender.tab.id);
      return {};
    }
    const state = await appState(PASSIVE);
    if (!state.paired || state.locked) { captures.drop(sender.tab.id); return {}; }
    // Redirects ask again; the app limits how often it compares passwords.
    entry.check ??= await rpc("login.check", { url: entry.url, username: entry.username, password: entry.password }, PASSIVE);
    // The app may have named the filled login only now.
    const filled = entry.check.candidates?.find((login) => login.itemID === entry.filledID);
    const otherNames = filled ? [...entry.otherNames, filled.username] : entry.otherNames;
    const offer = saveOffer({ ...entry, otherNames }, entry.check, entry.filledID);
    if (!offer) { captures.drop(sender.tab.id); return {}; }
    if (entry.kind !== "change") fills.doubt(sender.tab.id);
    captures.markOffered(entry);
    return { offer };
  },

  async "save-login"({ mode, itemID, title, username, vaultID }, { sender }) {
    const entry = captures.get(sender.tab.id);
    if (!entry) return { error: "It took too long. Sign in again to save this login." };
    const target = mode === "update" ? { itemID } : { createNew: true, vaultID };
    const result = await rpc("login.save", {
      url: entry.url, password: entry.password, title,
      username: mode === "update" ? entry.username : username,
      ...(appVersion >= 2 ? target : {}),
    });
    if (result.savedItemID) captures.drop(sender.tab.id);
    return result.locked ? { error: "Passwards is locked. Unlock it and try again." } : { ok: !!result.savedItemID, error: result.error };
  },

  async "dismiss-offer"(message, { sender }) { captures.drop(sender.tab.id); return {}; },
  async "unlock"() { return rpc("app.open"); },

  async "hide-site"(message, { url }) {
    const origin = new URL(url).origin;
    await chrome.storage.local.set({ hiddenSites: [...new Set([...(await hiddenSites()), origin])] });
    return {};
  },
};

// The popup and the pairing page.
const EXTENSION_COMMANDS = {
  "state": () => appState(),
  async "pair"() {
    await pair((code) => {
      chrome.runtime.sendMessage({ event: "pairing-code", code }).catch(() => {});
    });
    return { ok: true };
  },
  "query": ({ url }) => rpc("credentials.query", { url }),
  "items": () => allItems(),
  "icons": ({ itemIDs }) => rpc("item.icons", { itemIDs }),
  // These run here because the popup closes as soon as the app asks for Touch ID.
  "fill-tab": (message) => flashing(() => fillTab(message)),
  "open-fill": (message) => flashing(() => openAndFill(message)),
  "fill-code-tab": (message) => flashing(() => fillCodeInTab(message)),
  // The app writes the clipboard; no secret comes back.
  "copy-password": ({ itemID }) => flashing(() => rpc("credentials.copy", { itemID })),
  "copy-code": ({ itemID }) => flashing(() => rpc("code.copy", { itemID })),
  "generate": ({ recipe }) => rpc("password.generate", { recipe }),
  "copy-generated": ({ password }) => rpc("password.copy", { password }),
  async "fill-generated"({ tabId, url, password }) {
    const result = await chrome.tabs.sendMessage(tabId, {
      cmd: "fill-new-password", origin: new URL(url).origin, password,
    });
    if (result?.filled) noteUsed(password);
    return result;
  },
  "open-app": ({ itemID, action }) => rpc("app.open", { itemID, action }),
  "lock-app"() { captures.clear(); return rpc("app.lock", {}, PASSIVE); },
  "set-favorite": ({ itemID, on }) => rpc("app.open", { itemID, action: on ? "favorite" : "unfavorite" }),
  async "hidden-sites"() { return { sites: await hiddenSites() }; },
  async "show-all-sites"() { await chrome.storage.local.remove(["hiddenSites"]); return {}; },
  async "site-hidden"({ url }) { return { hidden: await isHidden(url) }; },
  async "set-site-hidden"({ url, hidden }) {
    const origin = new URL(url).origin;
    const others = (await hiddenSites()).filter((site) => site !== origin);
    await chrome.storage.local.set({ hiddenSites: hidden ? [...others, origin] : others });
    return { hidden };
  },
};

// Which commands a sender may use, and the address it speaks for.
function route(sender, extensionOrigin) {
  if (sender.url ? sender.url.startsWith(extensionOrigin) : !sender.tab) return { commands: EXTENSION_COMMANDS };
  if (!sender.tab) return { commands: {} };
  // The top page only: a frame could belong to anyone. And no sandboxed page, which
  // the browser itself doesn't count as the site in its address.
  if ((sender.frameId !== undefined && sender.frameId !== 0) || sender.origin === "null") return { commands: {} };
  // Prefer the page's own address: the tab's may already be the next page's.
  const url = sender.url;
  if (!/^https?:\/\//.test(url ?? "")) return { commands: {} };
  return { commands: PAGE_COMMANDS, url };
}

chrome.runtime.onMessage.addListener((message, sender, sendResponse) => {
  if (!message?.cmd) return;
  (async () => {
    try {
      const { commands, url } = route(sender, chrome.runtime.getURL(""));
      if (!Object.hasOwn(commands, message.cmd)) return sendResponse({ error: "not allowed" });
      sendResponse(await commands[message.cmd](message, { url, sender }));
    } catch (error) {
      sendResponse({ error: error.message });
    }
  })();
  return true; // keep sendResponse alive across awaits
});

chrome.tabs.onRemoved?.addListener(forgetTab);

chrome.commands?.onCommand?.addListener(async (command, tab) => {
  try {
    if (command === "fill-login") {
      tab ??= (await chrome.tabs.query({ active: true, currentWindow: true }))[0];
      flash(!await chrome.tabs.sendMessage(tab.id, { cmd: "shortcut-fill" }));
    } else if (command === "lock") {
      await EXTENSION_COMMANDS["lock-app"]();
    }
  } catch { flash(true); } // not a web page, or no app
});

// The pairing secret is in storage.local; content scripts have no need to read it.
chrome.storage.local.setAccessLevel?.({ accessLevel: "TRUSTED_CONTEXTS" })?.catch?.(() => {});

if (typeof module !== "undefined") module.exports = { browserName, createCaptures, createFills, saveOffer, route, CAPTURE_TTL, OFFER_SEEN };
