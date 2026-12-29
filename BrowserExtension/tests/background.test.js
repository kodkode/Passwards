// Who may ask for what, where a captured login belongs, and the connection to the app.
const test = require("node:test");
const assert = require("node:assert/strict");
const { background, fakeApp, plain, EXTENSION } = require("./fake-chrome.js");

const login = { itemID: "i", title: "Bank", username: "me" };
const captured = { username: "me", password: "typed-secret", kind: "login", title: "Bank" };

// An unlocked app with one login; `over` replaces single answers.
const app = (over = {}) => (method, params) => {
  if (method in over) return typeof over[method] === "function" ? over[method](params) : over[method];
  return {
    "status": { locked: false, version: 2 },
    "credentials.query": { matches: [login] },
    "credentials.fill": { username: "me", password: "saved-secret" },
    "login.check": { matches: [], candidates: [], vaults: [{ id: "v", name: "Personal" }] },
    "login.save": { savedItemID: "new" },
    "code.fill": { code: "123456" },
    "password.generate": { generated: "generated-secret", strength: 4 },
    "item.icons": { icons: {} },
  }[method] ?? {};
};
const callsTo = (bg, method) => bg.calls.filter(([m]) => m === method).map(([, params]) => params);

test("a page only gets page commands, for its own address", async () => {
  const bg = background({ answer: app() });
  for (const cmd of ["query", "items", "copy-password", "copy-code", "fill-tab", "copy-generated", "lock-app", "open-app", "pair", "state", "toString"]) {
    assert.equal((await bg.page("https://a.com/", cmd, { itemID: "i", url: "https://bank.com/" })).error, "not allowed", cmd);
  }
  assert.equal(bg.calls.length, 0);

  await bg.page("https://a.com/x", "page-logins", { url: "https://bank.com/" });
  assert.deepEqual(callsTo(bg, "credentials.query"), [{ url: "https://a.com/x" }]);
  await bg.page("https://a.com/x", "fill-item", { itemID: "i", url: "https://bank.com/" });
  assert.deepEqual(callsTo(bg, "credentials.fill"), [{ url: "https://a.com/x", itemID: "i" }]);
});

test("frames, other schemes and unknown senders get nothing", async () => {
  const bg = background({ answer: app() });
  const tab = { id: 1, active: true };
  for (const sender of [
    { url: "https://a.com/", frameId: 3, tab },
    { url: "file:///x.html", frameId: 0, tab },
    { frameId: 0, tab },
    { url: "https://a.com/" },
    { url: "https://a.com/", origin: "null", frameId: 0, tab }, // sandboxed
    { url: "chrome-extension://another/popup.html", frameId: 0, tab },
  ]) {
    for (const cmd of ["page-logins", "items"]) assert.equal((await bg.send(cmd, {}, sender)).error, "not allowed", JSON.stringify(sender));
  }
  assert.equal(bg.calls.length, 0);
  // The pairing page is the extension's own, although it runs in a tab.
  assert.deepEqual(await bg.send("state", {}, { url: `${EXTENSION}pairing.html`, frameId: 0, tab }), { paired: true, locked: false, version: 2 });
});

test("a tab in the background can't ask for a fill", async () => {
  const bg = background({ answer: app() });
  for (const cmd of ["fill-item", "fill-item-code", "pending-fill"]) {
    const reply = await bg.page("https://a.com/", cmd, { itemID: "i" }, { active: false });
    assert(!reply.password && !reply.code);
  }
  assert.equal(bg.calls.length, 0);
});

test("a captured login stays with the page it was typed on", async () => {
  const bg = background({ answer: app() });
  // The tab has already moved on when the message arrives.
  await bg.page("https://bank.com/login", "capture", { captured }, { url: "https://next.com/" });
  const { offer } = await bg.page("https://next.com/home", "save-offer", { showsLoginForm: false });
  assert.equal(offer.site, "bank.com");
  assert.equal(callsTo(bg, "login.check")[0].url, "https://bank.com/login");

  await bg.page("https://next.com/home", "save-login", { mode: "new", title: "Bank", username: "me", vaultID: "v" });
  assert.deepEqual(callsTo(bg, "login.save"), [{
    url: "https://bank.com/login", password: "typed-secret", title: "Bank", username: "me", createNew: true, vaultID: "v",
  }]);
  assert.deepEqual(await bg.page("https://next.com/home", "save-offer", {}), {}); // done with it
});

test("no page is ever sent the password that was typed", async () => {
  const bg = background({ answer: app({ "login.check": { matches: [login], unchanged: false, candidates: [login], vaults: [] } }) });
  const replies = [await bg.page("https://bank.com/", "capture", { captured })];
  for (const cmd of ["has-capture", "save-offer", "page-logins", "save-login", "dismiss-offer"]) {
    replies.push(await bg.page("https://bank.com/", cmd, { mode: "update", itemID: "i" }));
  }
  assert(!JSON.stringify([replies, bg.toTabs, bg.events]).includes("typed-secret"));
});

test("nothing to save: same password, app locked, failed sign-in, another tab, hidden site", async () => {
  const offered = async (over, page = "https://bank.com/home", showsLoginForm = false, tab = {}) => {
    const bg = background({ answer: app(over) });
    await bg.page("https://bank.com/login", "capture", { captured });
    return (await bg.page(page, "save-offer", { showsLoginForm }, tab)).offer;
  };
  assert(await offered({}));
  assert.equal(await offered({ "login.check": { matches: [login], unchanged: true } }), undefined);
  assert.equal(await offered({ "status": { locked: true, version: 2 } }), undefined);
  assert.equal(await offered({ "login.check": { error: "too many requests" } }), undefined);
  assert.equal(await offered({}, "https://bank.com/login", true), undefined);
  assert(await offered({}, "https://other.com/", true)); // another site's own sign-in form
  assert.equal(await offered({}, "https://bank.com/home", false, { id: 2 }), undefined);

  const bg = background({ answer: app() });
  await bg.page("https://bank.com/", "hide-site");
  await bg.page("https://bank.com/login", "capture", { captured });
  assert.deepEqual(await bg.page("https://bank.com/", "has-capture"), { captured: false });
  assert.deepEqual(await bg.page("https://bank.com/", "page-logins"), { hidden: true });
});

test("captures expire, and an ignored offer isn't repeated", () => {
  const { createCaptures, CAPTURE_TTL, OFFER_SEEN } = background({ answer: app() }).exports;
  let now = 0;
  const captures = createCaptures(() => now);
  captures.add(1, "https://a.com/", captured);
  const entry = captures.forPage(1, "https://a.com/home", false);
  captures.markOffered(entry);
  now = OFFER_SEEN - 1;
  assert(captures.forPage(1, "https://a.com/2", false)); // a quick redirect shows it again
  now = OFFER_SEEN + 1;
  assert.equal(captures.forPage(1, "https://a.com/3", false), undefined);
  captures.add(1, "https://a.com/", captured);
  now += CAPTURE_TTL + 1;
  assert.equal(captures.get(1), undefined);
  // A change-password page still showing its form is not a failed sign-in.
  captures.add(1, "https://a.com/", { ...captured, kind: "change" });
  assert(captures.forPage(1, "https://a.com/", true));
});

test("locking forgets what was typed", async () => {
  const bg = background({ answer: app() });
  await bg.page("https://bank.com/login", "capture", { captured });
  await bg.popup("lock-app");
  assert.deepEqual(await bg.page("https://bank.com/", "has-capture"), { captured: false });
});

test("new or update: what the dialog starts with", () => {
  const { saveOffer } = background({ answer: app() }).exports;
  const other = { itemID: "j", title: "Bank 2", username: "you" };
  const entry = { url: "https://bank.com/x", username: "me", password: "12345", title: "Bank", kind: "login" };
  const offer = (e, check, last) => plain(saveOffer({ ...entry, ...e }, check, last));
  const all = { matches: [], candidates: [login, other], vaults: [] };

  assert.deepEqual([offer({}, { ...all, matches: [login] }).mode, offer({}, { ...all, matches: [login] }).itemID], ["update", "i"]);
  assert.equal(offer({ username: "new one" }, all).mode, "new");
  // No username on the page: the login filled just before, or else the user has to
  // choose, so that no other login's password gets replaced.
  assert.equal(offer({ username: "", kind: "change" }, all, "j").itemID, "j");
  const open = offer({ username: "", kind: "change" }, all);
  assert.deepEqual([open.mode, open.itemID], ["update", null]);
  assert.equal(offer({ username: "", kind: "change" }, { ...all, candidates: [] }).mode, "new");
  assert.equal(offer({ username: "someone else", kind: "change" }, all).mode, "new");
  assert.equal(offer({ username: "someone else", kind: "change" }, all, "j").itemID, "j");
  assert.equal(offer({ username: "" }, all).mode, "new");
  assert.equal(offer({}, all).passwordLength, 5);
  // An app from before version 2 sends no candidates and leaves no choice.
  assert.equal(offer({}, { matches: [login] }).canChoose, false);
  assert.equal(offer({}, { locked: true }), null);
});

test("several logins with the same username: only the one just filled may be preselected", () => {
  const { saveOffer } = background({ answer: app() }).exports;
  const entry = { url: "https://bank.com/x", username: "me", password: "12345", title: "Bank", kind: "login" };
  const offer = (usernames, last, e = {}) => {
    const candidates = usernames.map((username, n) => ({ itemID: `${n}`, title: "Bank", username, vaultID: `v${n}` }));
    const check = (matches) => plain(saveOffer({ ...entry, ...e }, { matches, candidates, vaults: [] }, last));
    // An app from before this fix names the first one as the match, a newer one names none.
    const [before, now] = [check(candidates.slice(0, 1)), check([])];
    assert.deepEqual(before, now);
    return [now.mode, now.itemID];
  };
  for (const kind of ["login", "change"]) {
    assert.deepEqual(offer(["me", "me"], undefined, { kind }), ["update", null]);
    assert.deepEqual(offer(["me", "me"], "1", { kind }), ["update", "1"]);
    assert.deepEqual(offer(["me", "me", "you"], "2", { kind }), ["update", null]); // filled, but not this username
    assert.deepEqual(offer(["me", "me"], "gone", { kind }), ["update", null]);
    assert.deepEqual(offer(["Me", "ME"], undefined, { kind }), ["update", null]);
    assert.deepEqual(offer(["Me", "ME"], "1", { kind }), ["update", "1"]);
    // Several, and the page didn't say whose password it is: not the one that has no username either.
    assert.deepEqual(offer(["", "you"], undefined, { kind, username: "" }), ["update", null]);
    assert.deepEqual(offer(["", "you"], "1", { kind, username: "" }), ["update", "1"]);
    // No doubt.
    assert.deepEqual(offer(["me"], undefined, { kind }), ["update", "0"]);
    assert.deepEqual(offer(["ME", "me"], undefined, { kind }), ["update", "1"]);
    assert.deepEqual(offer(["you", "Me"], "0", { kind }), ["update", "1"]);
    assert.deepEqual(offer(["you"], undefined, { kind, username: "" }), ["update", "0"]);
  }
});

test("of two logins with the same username, the one filled on this site gets the new password", async () => {
  const twin = { ...login, itemID: "j" };
  const save = async (fillOn) => {
    const bg = background({ answer: app({ "login.check": { matches: [], candidates: [login, twin], vaults: [] } }) });
    await bg.page(fillOn, "fill-item", { itemID: "j" });
    await bg.page("https://bank.com/login", "capture", { captured });
    const { offer } = await bg.page("https://bank.com/home", "save-offer", {});
    await bg.page("https://bank.com/home", "save-login", { mode: offer.mode, itemID: offer.itemID ?? "" });
    return [offer.itemID, callsTo(bg, "login.save")[0].itemID, callsTo(bg, "login.save")[0].createNew];
  };
  assert.deepEqual(await save("https://bank.com/login"), ["j", "j", undefined]);
  // Nothing chosen: the app refuses an empty ID, instead of picking one.
  assert.deepEqual(await save("https://other.com/login"), [null, "", undefined]);
});

// Two logins with the same username. The steps happen in one tab; the result is what the
// save dialog of the last one starts with.
async function signIns({ username = "me" } = {}) {
  const twin = { ...login, itemID: "j", username };
  let approval, list; // of a fill, if the user takes a while; the list of logins, if it does
  const bg = background({ answer: app({
    "credentials.query": async () => { await list; return { matches: [login, twin] }; },
    "credentials.fill": async ({ itemID }) => {
      await approval;
      return { username: itemID === "j" ? username : "me", password: "saved-secret" };
    },
    "login.check": ({ password }) => ({ matches: [], candidates: [login, twin], vaults: [], unchanged: password === "saved-secret" }),
  }) });
  const at = (path, cmd, extra) => bg.page(`https://bank.com/${path}`, cmd, extra);
  return {
    bg, at,
    load: (path) => at(path, "pending-fill"), // what every page sends first
    pick: (itemID = "j") => at("login", "picked-login", { itemID }),
    next: (username = "me", path = "login") => at(path, "remember-username", { username }), // step one sent
    listWaits() { let answer; list = new Promise((resolve) => { answer = resolve; }); return answer; },
    waits() { let approve; approval = new Promise((resolve) => { approve = resolve; }); return approve; },
    fill: (itemID = "j") => at("login", "fill-item", { itemID }),
    submit: (password, extra = {}, path = "login") => at(path, "capture", { captured: { ...captured, password, ...extra } }),
    async offered(path = "home") {
      const { offer } = await at(path, "save-offer", {});
      return offer && [offer.mode, offer.itemID];
    },
  };
}
const CHOOSE = ["update", null], FILLED = ["update", "j"];

test("a filled login counts for one sign-in only", async () => {
  // Dismissed, then signed in by hand (PW-06A).
  let tab = await signIns();
  await tab.fill();
  await tab.submit("typed 1");
  assert.deepEqual(await tab.offered(), FILLED);
  await tab.at("home", "dismiss-offer");
  await tab.submit("typed 2");
  assert.deepEqual(await tab.offered(), CHOOSE);

  // The same after an offer that was ignored, or without one because nothing had changed.
  for (const first of ["typed 1", "saved-secret"]) {
    tab = await signIns();
    await tab.fill();
    await tab.submit(first);
    await tab.offered();
    await tab.submit("typed 2");
    assert.deepEqual(await tab.offered(), CHOOSE, first);
  }

  // The first attempt failed on a page that stayed.
  tab = await signIns();
  await tab.fill();
  await tab.submit("typed 1");
  await tab.submit("typed 2");
  assert.deepEqual(await tab.offered(), CHOOSE);

  // Filling again makes it certain again.
  await tab.at("home", "dismiss-offer");
  await tab.fill();
  await tab.submit("typed 3");
  assert.deepEqual(await tab.offered(), FILLED);
});

test("a filled login is forgotten with the page it was filled on", async () => {
  let tab = await signIns();
  await tab.fill();
  await tab.load("login");
  await tab.submit("typed");
  assert.deepEqual(await tab.offered(), CHOOSE);

  tab = await signIns();
  await tab.fill();
  tab.bg.closeTab(1);
  await tab.submit("typed");
  assert.deepEqual(await tab.offered(), CHOOSE);

  // A fill that didn't reach the page.
  tab = await signIns();
  tab.bg.tabReply = { filled: false };
  await tab.bg.popup("fill-tab", { tabId: 1, url: "https://bank.com/login", itemID: "j" });
  await tab.submit("typed");
  assert.deepEqual(await tab.offered(), CHOOSE);
});

test("a name picked for step one is forgotten when that sign-in is abandoned (PW-06C)", async () => {
  const after = async (...steps) => {
    const tab = await signIns();
    await tab.pick();
    for (const step of steps) await step(tab);
    await tab.submit("typed");
    return tab.offered();
  };
  const next = (username, path) => (tab) => tab.next(username, path);
  const load = (path) => (tab) => tab.load(path);
  const elsewhere = (tab) => tab.bg.page("https://unrelated.com/", "pending-fill");

  assert.deepEqual(await after(elsewhere, load("login")), CHOOSE);
  assert.deepEqual(await after(load("about"), load("login")), CHOOSE); // the same site
  assert.deepEqual(await after(load("login")), CHOOSE); // reloaded
  assert.deepEqual(await after(next(), elsewhere, load("login")), CHOOSE); // left at step two
  // Step one again, by hand.
  assert.deepEqual(await after(next(), load("password"), load("login"), next(), load("password")), CHOOSE);
  assert.deepEqual(await after(next(), next("ME")), CHOOSE); // corrected on the same page
});

test("step two still belongs to the name picked in step one", async () => {
  const after = async (...steps) => {
    const tab = await signIns();
    const answer = tab.listWaits(), picked = tab.pick();
    for (const step of steps) if (step === "answer") { answer(); await picked; } else await step(tab);
    answer(); await picked;
    await tab.submit("typed", { username: "" }, "password");
    return tab.offered();
  };
  const next = (tab) => tab.next(), load = (path) => (tab) => tab.load(path);
  assert.deepEqual(await after("answer", next, load("password")), FILLED);
  assert.deepEqual(await after("answer", next, next, load("wait"), load("password")), FILLED); // double click, redirect
  assert.deepEqual(await after("answer", next), FILLED); // both steps on one page
  // The app was slower than the page.
  assert.deepEqual(await after(next, load("password"), "answer"), FILLED);
  assert.deepEqual(await after(load("password"), "answer"), ["new", null]); // step one wasn't sent
});

test("only a login of this site can be picked", async () => {
  const tab = await signIns();
  await tab.pick();
  await tab.pick("another site's");
  await tab.submit("typed");
  assert.deepEqual(await tab.offered(), FILLED); // the one before
  await tab.at("home", "dismiss-offer");
  const answer = tab.listWaits(), picked = tab.pick("another site's");
  await tab.load("login");
  answer(); await picked;
  await tab.submit("typed");
  assert.deepEqual(await tab.offered(), CHOOSE);

  const late = await signIns();
  await late.pick();
  const answerLate = late.listWaits(), pickedLate = late.pick("another site's");
  await late.next();
  await late.load("password");
  answerLate(); await pickedLate;
  await late.submit("typed", {}, "password");
  assert.deepEqual(await late.offered(), CHOOSE); // nor the one before, on this page
});

const change = { username: "", kind: "change" }, hidden = { username: "" };
const elsewhere = (tab) => tab.bg.page("https://unrelated.com/", "pending-fill");

test("the name of an abandoned sign-in isn't used for a change-password page (PW-06D)", async () => {
  const after = async (...steps) => {
    const tab = await signIns({ username: "you" });
    for (const step of steps) await step(tab);
    await tab.submit("new", change, "settings");
    return tab.offered();
  };
  const pick = (tab) => tab.pick("i"), next = (tab) => tab.next(), load = (path) => (tab) => tab.load(path);
  for (const start of [[pick, next], [next]]) { // picked, or typed by hand
    assert.deepEqual(await after(...start, elsewhere, load("settings")), CHOOSE);
    assert.deepEqual(await after(...start, load("password"), elsewhere, load("settings")), CHOOSE);
    assert.deepEqual(await after(...start, load("password"), load("settings")), CHOOSE); // the same site
    // Then signed in as someone else, on a page that shows both fields.
    assert.deepEqual(await after(...start, load("login"), (tab) => tab.submit("saved-secret", { username: "you" }),
      load("home"), (tab) => tab.offered(), load("settings")), CHOOSE);
  }
});

// Fills from the page's menu, or from the popup.
const fillsFrom = [(tab, itemID) => tab.fill(itemID),
  (tab, itemID) => tab.bg.popup("fill-tab", { tabId: 1, url: "https://bank.com/login", itemID })];

test("a login filled on a change-password form counts more than who signed in before (PW-06E)", async () => {
  for (const fill of fillsFrom) {
    for (const username of ["you", "me", ""]) {
      const tab = await signIns({ username });
      await tab.pick("i");
      await tab.next();
      await tab.load("password");
      await tab.submit("saved-secret", hidden, "password");
      await tab.load("settings");
      assert.equal(await tab.offered("settings"), undefined);
      await fill(tab, "j");
      await tab.submit("new", change, "settings");
      const { offer } = await tab.at("home", "save-offer", {});
      assert.deepEqual([offer.mode, offer.itemID], FILLED, username);
      await tab.at("home", "save-login", { mode: offer.mode, itemID: offer.itemID });
      assert.equal(callsTo(tab.bg, "login.save")[0].itemID, "j");
    }

    // The form shows another name than the filled login has.
    const tab = await signIns({ username: "you" });
    await fill(tab, "j");
    await tab.submit("new", { username: "me", kind: "change" }, "settings");
    assert.deepEqual(await tab.offered(), CHOOSE);
  }
  // Only picked for another sign-in, not sent.
  const tab = await signIns({ username: "you" });
  await tab.next();
  await tab.submit("saved-secret", hidden);
  assert.equal(await tab.offered(), undefined);
  await tab.pick("j");
  await tab.submit("new", change, "login");
  assert.deepEqual(await tab.offered(), CHOOSE);
});

test("a site that rewrites the name never switches to another login (PW-06E)", async () => {
  const shown = { username: "me" }, shownChange = { username: "me", kind: "change" };
  // Saved are "me" and "ME"; "ME" is picked, or typed, and step two shows "me".
  const start = async (picks) => {
    const tab = await signIns({ username: "ME" });
    if (picks) await tab.pick("j");
    await tab.next("ME");
    await tab.load("password");
    return tab;
  };
  for (const picks of [true, false]) {
    let tab = await start(picks);
    await tab.submit("typed", shown, "password");
    await tab.submit("typed", shown, "password"); // a double click
    assert.deepEqual(await tab.offered(), CHOOSE, `picked: ${picks}`);
    await tab.at("home", "dismiss-offer");
    await tab.submit("new", shownChange, "settings");
    assert.deepEqual(await tab.offered(), CHOOSE, `picked: ${picks}`);

    // Signed in with the saved password, then sent to change it.
    for (const form of [shownChange, change]) {
      tab = await start(picks);
      await tab.submit("saved-secret", shown, "password");
      await tab.load("expired");
      assert.equal(await tab.offered("expired"), undefined);
      await tab.submit("new", form, "expired");
      assert.deepEqual(await tab.offered(), CHOOSE, `picked: ${picks}, shows "${form.username}"`);
    }
  }
  // The same with both fields on one page.
  for (const fill of fillsFrom) {
    const tab = await signIns({ username: "ME" });
    await fill(tab, "j");
    await tab.submit("typed", shown);
    assert.deepEqual(await tab.offered(), CHOOSE);
    await tab.at("home", "dismiss-offer");
    await tab.submit("new", shownChange, "settings");
    assert.deepEqual(await tab.offered(), CHOOSE);
  }
});

test("a login without a username, and a name rewritten in step one", async () => {
  // The user fills it and types the name: it could also be the login called like that.
  let tab = await signIns({ username: "" });
  await tab.fill();
  await tab.submit("typed");
  assert.deepEqual(await tab.offered(), CHOOSE);
  // Once signed in with it, it is known.
  tab = await signIns({ username: "" });
  await tab.fill();
  await tab.submit("saved-secret");
  await tab.load("settings");
  assert.equal(await tab.offered("settings"), undefined);
  await tab.submit("new", change, "settings");
  assert.deepEqual(await tab.offered(), FILLED);

  // Step one comes back with the other spelling, and is sent again.
  tab = await signIns({ username: "ME" });
  await tab.next("ME");
  await tab.load("login");
  await tab.next("me");
  await tab.load("password");
  await tab.submit("typed", hidden, "password");
  assert.deepEqual(await tab.offered(), CHOOSE);
  // Another name altogether is a correction.
  tab = await signIns({ username: "you" });
  await tab.next("me");
  await tab.load("login");
  await tab.next("you");
  await tab.load("password");
  await tab.submit("typed", hidden, "password");
  assert.deepEqual(await tab.offered(), FILLED);
});

test("a login filled in step two, for another name than was sent", async () => {
  for (const wrongFirst of [false, true]) {
    let tab = await signIns({ username: "you" });
    await tab.next("me");
    await tab.load("password");
    if (wrongFirst) await tab.submit("wrong", hidden, "password");
    await tab.fill("j");
    await tab.submit("typed", hidden, "password");
    assert.deepEqual(await tab.offered(), CHOOSE, `${wrongFirst}`);
  }
  // Both fields filled on another page: that is the login, whoever signed in before.
  for (const password of ["saved-secret", undefined]) {
    const tab = await signIns({ username: "you" });
    await tab.next("me");
    if (password) {
      await tab.submit(password, hidden);
      assert.equal(await tab.offered(), undefined);
    }
    await tab.load("login");
    await tab.fill("j");
    await tab.submit("typed", { username: "you" });
    assert.deepEqual(await tab.offered(), FILLED);
  }
});

test("the name of a picked login counts, however late the app says it", async () => {
  for (const waits of [false, true]) {
    const tab = await signIns({ username: "ME" });
    const answer = waits ? tab.listWaits() : () => {};
    const picked = tab.pick("j");
    if (!waits) await picked;
    // Both steps on one page, and nobody saw the first one being sent.
    await tab.submit("typed", { username: "me" });
    answer();
    await picked;
    assert.deepEqual(await tab.offered(), CHOOSE);
  }
});

test("which names belong to the same sign-in (PW-06E)", async () => {
  const run = async (username, ...steps) => {
    const tab = await signIns({ username });
    for (const step of steps) await step(tab);
    return tab.offered();
  };
  const next = (name) => (tab) => tab.next(name), load = (path) => (tab) => tab.load(path);
  const send = (password, shown = "", path = "password") => (tab) => tab.submit(password, { username: shown }, path);
  const accepted = async (tab) => assert.equal(await tab.offered("login"), undefined);
  const fill = (tab) => tab.fill("j"), pick = (tab) => tab.pick("j");
  const changes = (shown, path = "settings") => (tab) => tab.submit("new", { username: shown, kind: "change" }, path);

  // The page never shows the name, and one saved login has none: the filled one is meant.
  const fillOther = (tab) => tab.fill("i");
  assert.deepEqual(await run("", fillOther, send("typed", "", "login")), ["update", "i"]);
  assert.deepEqual(await run("", fillOther, send("saved-secret", "", "login"), load("expired"), accepted, changes("me")), ["update", "i"]);

  // Another attempt, on the same page or on the next one, is still the same sign-in.
  assert.deepEqual(await run("ME", next("ME"), load("password"), send("wrong"), send("typed", "me")), CHOOSE);
  assert.deepEqual(await run("ME", next("ME"), load("password"), send("wrong", "me"), load("password"), send("typed", "me")), CHOOSE);
  // The name appears only on the page for changing the password.
  assert.deepEqual(await run("ME", next("ME"), load("password"), send("saved-secret"), load("expired"), accepted, changes("me")), CHOOSE);
  // Picked, but another spelling was sent.
  assert.deepEqual(await run("ME", pick, next("me"), load("password"), send("typed", "ME")), CHOOSE);
  // Picked, never sent, and the password was the saved one.
  assert.deepEqual(await run("ME", pick, send("saved-secret", "me", "login"), accepted, changes("")), CHOOSE);

  // A login filled before counts neither for nor against the next sign-in.
  const before = [fill, send("saved-secret", "ME", "login"), accepted, load("login")];
  assert.deepEqual(await run("ME", ...before, send("typed", "me", "login")), ["update", "i"]);
  assert.deepEqual(await run("ME", ...before, next("me"), load("password"), send("typed", "ME")), CHOOSE);

  // Filled after someone else has signed in: on the same page, or on one without the name.
  assert.deepEqual(await run("you", next("me"), send("saved-secret", "", "login"), accepted, fill, changes("", "login")), FILLED);
  assert.deepEqual(await run("you", next("me"), send("saved-secret", "", "login"), accepted, load("password"), fill, send("typed")), FILLED);

  // The site shows something that is no login's name, like a customer number.
  assert.deepEqual(await run("you", fill, changes("customer 5", "login")), FILLED);
  // Typed over with a name that isn't saved: the filled login has nothing to do with it.
  assert.deepEqual(await run("you", fill, send("typed", "someone new", "login"), load("expired"), changes("")), ["new", null]);

  // A late answer about one login says nothing about the one filled since.
  const tab = await signIns({ username: "ME" });
  const answer = tab.listWaits(), picked = tab.pick("j");
  await tab.fill("i");
  answer();
  await picked;
  await tab.submit("typed", { username: "me" });
  assert.deepEqual(await tab.offered(), ["update", "i"]);
});

test("another name in step two is fine if it can't be mistaken", async () => {
  const after = async (typed, shown, { picks, username = "you" } = {}) => {
    const tab = await signIns({ username });
    if (picks) await tab.pick("i");
    await tab.next(typed);
    await tab.load("password");
    await tab.submit("typed", { username: shown }, "password");
    return tab.offered();
  };
  assert.deepEqual(await after("customer 5", "me"), ["update", "i"]); // no login is called like that
  assert.deepEqual(await after("ME", "me"), ["update", "i"]); // the only one, however it is written
  assert.deepEqual(await after("me", "ME", { picks: true }), ["update", "i"]);
  assert.deepEqual(await after("me", "me@bank.com", { picks: true }), ["new", null]);
  // Signed in as "me" before: that is over.
  const tab = await signIns({ username: "you" });
  await tab.next();
  await tab.submit("saved-secret", hidden);
  assert.equal(await tab.offered(), undefined);
  await tab.load("login");
  await tab.submit("typed", { username: "you" });
  assert.deepEqual(await tab.offered(), FILLED);
});

test("changing a password is no sign-in", async () => {
  const tab = await signIns({ username: "you" });
  await tab.next();
  await tab.submit("new", { username: "me", kind: "change" }, "settings"); // a form that shows the name
  assert.deepEqual(await tab.offered(), ["update", "i"]);
  await tab.at("home", "dismiss-offer");
  await tab.submit("new", change, "settings");
  assert.deepEqual(await tab.offered(), CHOOSE);
});

test("a filled login doesn't count if another name was sent", async () => {
  for (const popup of [false, true]) {
    const tab = await signIns({ username: "you" });
    if (popup) await tab.bg.popup("fill-tab", { tabId: 1, url: "https://bank.com/login", itemID: "i" });
    else await tab.fill("i");
    await tab.submit("saved-secret", { username: "you" }); // both fields typed over
    await tab.load("settings");
    assert.equal(await tab.offered("settings"), undefined);
    await tab.submit("new", change, "settings");
    assert.deepEqual(await tab.offered(), CHOOSE, `popup: ${popup}`);
  }
});

test("nor for a sign-in or sign-up after another website", async () => {
  const name = async (kind, ...steps) => {
    const tab = await signIns();
    await tab.next("new@bank.com");
    for (const step of steps) await step(tab);
    await tab.load("password");
    await tab.submit("typed", { username: "", kind }, "password");
    return (await tab.at("home", "save-offer", {})).offer.username;
  };
  for (const kind of ["login", "signup"]) { // a reset link's page counts as a sign-up, too
    assert.equal(await name(kind), "new@bank.com");
    assert.equal(await name(kind, (tab) => tab.load("redirect")), "new@bank.com");
    assert.equal(await name(kind, elsewhere), "");
  }
});

test("a two-step sign-in names the login for a change-password page right after it", async () => {
  for (const picks of [true, false]) {
    const tab = await signIns({ username: "you" });
    if (picks) await tab.pick("i");
    await tab.next();
    await tab.load("password");
    // The first password is wrong: the page asks again, and still knows the name.
    await tab.submit("wrong", hidden, "password");
    await tab.load("password");
    assert.deepEqual(await tab.at("password", "save-offer", { showsLoginForm: true }), {});
    await tab.submit("saved-secret", hidden, "password");
    await elsewhere(tab); // a redirect over another website, after the password
    await tab.load("expired");
    assert.equal(await tab.offered("expired"), undefined);
    await tab.submit("new", change, "expired");
    await tab.submit("newer", change, "expired"); // the site didn't accept the first
    assert.deepEqual(await tab.offered(), ["update", "i"], `picked: ${picks}`);

    // Then someone else, on a page that shows both fields.
    await tab.load("login");
    await tab.submit("saved-secret", { username: "you" });
    await tab.load("settings");
    assert.equal(await tab.offered("settings"), undefined);
    await tab.submit("new", change, "settings");
    assert.deepEqual(await tab.offered(), CHOOSE, `picked: ${picks}`);
  }

  // The offer for the sign-in is still there: the site has accepted it.
  let tab = await signIns({ username: "you" });
  await tab.next();
  await tab.submit("typed", hidden);
  assert.deepEqual(await tab.offered("login"), ["update", "i"]);
  await tab.submit("new", change, "login");
  assert.deepEqual(await tab.offered("login"), ["update", "i"]);

  // Sent before anyone asked about the sign-in, on a page that doesn't show the name.
  tab = await signIns();
  await tab.fill();
  await tab.submit("saved-secret", hidden);
  await tab.load("expired");
  await tab.submit("new", change, "expired");
  assert.deepEqual(await tab.offered(), FILLED);
});

test("the name from step one expires, and goes with its tab", () => {
  const { createFills, CAPTURE_TTL } = background({ answer: app() }).exports;
  let now = 0;
  const fills = createFills(() => now);
  const url = "https://a.com/login";
  fills.usernameSent(1, url, "me");
  now = CAPTURE_TTL;
  assert.equal(fills.username(1, url, "login"), "me");
  assert.equal(fills.username(2, url, "login"), "");
  now += 1;
  assert.equal(fills.username(1, url, "login"), "");
  fills.usernameSent(1, url, "me");
  fills.drop(1);
  assert.equal(fills.username(1, url, "login"), "");
});

test("a change-password form after a sign-in that failed, or may have", async () => {
  // Without a new page: no telling whether the site accepted the password.
  let tab = await signIns();
  await tab.fill();
  await tab.submit("saved-secret");
  await tab.submit("new", change, "login");
  assert.deepEqual(await tab.offered(), CHOOSE);
  // Filled on that form, there is no doubt.
  await tab.at("home", "dismiss-offer");
  await tab.fill();
  await tab.submit("saved-secret");
  await tab.fill();
  await tab.submit("new", change, "login");
  assert.deepEqual(await tab.offered(), FILLED);
  // The sign-in form went away, and there was nothing to save: it was accepted.
  tab = await signIns();
  await tab.fill();
  await tab.submit("saved-secret");
  assert.equal(await tab.offered("login"), undefined);
  await tab.submit("new", change, "login");
  assert.deepEqual(await tab.offered(), FILLED);

  // The same with a name from step one.
  tab = await signIns({ username: "you" });
  await tab.next();
  await tab.submit("wrong", hidden);
  await tab.submit("new", change, "login");
  assert.deepEqual(await tab.offered(), CHOOSE);
  tab = await signIns({ username: "you" });
  await tab.next();
  await tab.submit("wrong", hidden);
  await tab.load("login");
  await tab.at("login", "save-offer", { showsLoginForm: true });
  await tab.submit("new", change, "reset");
  assert.deepEqual(await tab.offered(), CHOOSE);
});

test("a failed sign-in says nothing about who changes a password next", async () => {
  const tab = await signIns();
  await tab.fill();
  await tab.submit("saved-secret");
  await tab.load("login");
  await tab.at("login", "save-offer", { showsLoginForm: true }); // the form again: it failed
  await tab.submit("new", { username: "", kind: "change" }, "reset");
  assert.deepEqual(await tab.offered(), CHOOSE);
});

test("filling another login and sending the same again is no double click", async () => {
  const tab = await signIns();
  await tab.fill("j");
  await tab.submit("typed");
  await tab.fill("i");
  await tab.submit("typed");
  assert.deepEqual(await tab.offered(), ["update", "i"]);
});

test("the same password again on a new page is another sign-in", async () => {
  const tab = await signIns();
  await tab.fill();
  await tab.submit("typed");
  assert.deepEqual(await tab.offered(), FILLED);
  await tab.load("login");
  await tab.submit("typed");
  assert.deepEqual(await tab.offered(), CHOOSE);
});

test("a fill approved after its page is gone is thrown away (PW-06B)", async () => {
  let tab = await signIns(), approve = tab.waits();
  let fill = tab.fill();
  await tab.load("login"); // reloaded while the app asks
  approve();
  assert.deepEqual(await fill, { error: "the page changed" });
  await tab.submit("typed");
  assert.deepEqual(await tab.offered(), CHOOSE);

  // The approval comes when the old page is gone, but the new one hasn't started yet.
  tab = await signIns();
  approve = tab.waits();
  fill = tab.fill();
  approve();
  await fill;
  await tab.load("login");
  await tab.submit("typed");
  assert.deepEqual(await tab.offered(), CHOOSE);

  // A page that comes back from the browser's memory doesn't start again.
  tab = await signIns();
  await tab.fill();
  await tab.at("login", "page-shown");
  await tab.submit("typed");
  assert.deepEqual(await tab.offered(), CHOOSE);

  // The page says that it found no fields for it.
  tab = await signIns();
  await tab.fill();
  await tab.at("login", "not-filled", { itemID: "j" });
  await tab.submit("typed");
  assert.deepEqual(await tab.offered(), CHOOSE);
  await tab.at("home", "dismiss-offer");
  await tab.fill();
  await tab.at("login", "not-filled", { itemID: "i" }); // an earlier one
  await tab.submit("typed");
  assert.deepEqual(await tab.offered(), FILLED);
});

test("a fill from the popup goes to the page that is there after the approval", async () => {
  const fillTab = async (duringFill) => {
    const tab = await signIns(), approve = tab.waits();
    const fill = tab.bg.popup("fill-tab", { tabId: 1, url: "https://bank.com/login", itemID: "j" });
    await tab.load("login");
    if (duringFill) Object.defineProperty(tab.bg, "tabReply", { get() { tab.load("login"); return { filled: true }; } });
    approve();
    assert.equal((await fill).filled, true);
    await tab.submit("typed");
    return tab.offered();
  };
  assert.deepEqual(await fillTab(false), FILLED);
  assert.deepEqual(await fillTab(true), CHOOSE); // that page is gone already
});

test("a filled login expires, and belongs to one tab and site", () => {
  const { createFills, CAPTURE_TTL } = background({ answer: app() }).exports;
  let now = 0;
  const fills = createFills(() => now);
  const url = "https://a.com/login";
  fills.add(1, url, "j", true);
  now = CAPTURE_TTL;
  assert.equal(fills.get(1, "https://a.com/password"), "j");
  assert.equal(fills.take(2, url, "login"), undefined);
  assert.equal(fills.take(1, "https://b.com/", "login"), undefined);
  now += 1;
  assert.equal(fills.take(1, url, "login"), undefined);
  // For a new password, the time starts with the sign-in.
  fills.add(1, url, "j");
  now += CAPTURE_TTL;
  assert.equal(fills.take(1, url, "login"), "j");
  now += CAPTURE_TTL;
  assert.equal(fills.take(1, url, "change"), "j");
  now += 1;
  assert.equal(fills.take(1, url, "change"), undefined);
});

test("one sign-in: sent twice, over several pages, and with redirects", async () => {
  let tab = await signIns();
  await tab.fill();
  await tab.submit("typed");
  await tab.submit("typed"); // a double click
  await tab.load("redirect");
  assert.deepEqual(await tab.offered("redirect"), FILLED);
  await tab.load("home");
  assert.deepEqual(await tab.offered(), FILLED);

  // Step one took only the name, from the menu on the page or from the popup.
  for (const popup of [false, true]) {
    tab = await signIns();
    tab.bg.tabReply = { filled: true, onlyUsername: true };
    if (popup) await tab.bg.popup("fill-tab", { tabId: 1, url: "https://bank.com/login", itemID: "j" });
    else await tab.at("login", "picked-login", { itemID: "j" });
    await tab.at("login", "remember-username", { username: "me" });
    await tab.load("password");
    await tab.submit("typed", { username: "" }, "password");
    await tab.load("home");
    assert.deepEqual(await tab.offered(), FILLED, `popup: ${popup}`);
  }
});

test("a change-password page belongs to the login that signed in just before", async () => {
  const change = { username: "", kind: "change" };
  // Signed in with the saved password, then sent to a page that asks for a new one.
  let tab = await signIns();
  await tab.fill();
  await tab.submit("saved-secret");
  await tab.load("expired");
  assert.equal(await tab.offered("expired"), undefined);
  await tab.submit("new", change, "expired");
  assert.deepEqual(await tab.offered("expired"), FILLED);
  await tab.submit("newer", change, "expired"); // the site didn't accept the first
  assert.deepEqual(await tab.offered(), FILLED);

  // Not if someone signed in by hand since, or with a password that isn't the saved one.
  for (const passwords of [["saved-secret", "typed"], ["typed"]]) {
    tab = await signIns();
    await tab.fill();
    for (const password of passwords) {
      await tab.submit(password);
      await tab.offered();
      await tab.at("home", "dismiss-offer");
    }
    await tab.submit("new", change, "settings");
    assert.deepEqual(await tab.offered(), CHOOSE, `${passwords}`);
  }
});

test("the username of a two-step sign-in is remembered for the same site only", async () => {
  const saved = async (stepURL) => {
    const bg = background({ answer: app() });
    await bg.page(stepURL, "remember-username", { username: "me@bank.com" });
    await bg.page("https://bank.com/password", "capture", { captured: { ...captured, username: "" } });
    return (await bg.page("https://bank.com/", "save-offer", {})).offer.username;
  };
  assert.equal(await saved("https://bank.com/login"), "me@bank.com");
  assert.equal(await saved("https://elsewhere.com/login"), "");
});

test("step two of a sign-in lists the login picked in step one first", async () => {
  const other = { itemID: "j", title: "Bank 2", username: "you" };
  const bg = background({ answer: app({ "credentials.query": () => ({ matches: [login, other] }) }) });
  const order = async (url) => (await bg.page(url, "page-logins")).matches.map((m) => m.itemID).join("");
  assert.deepEqual(await bg.page("https://bank.com/login", "picked-login", { itemID: "j" }), {});
  assert.equal(await order("https://bank.com/password"), "ji");
  assert.equal(await order("https://elsewhere.com/"), "ij");
  await bg.page("https://bank.com/login", "picked-login", { itemID: "not one of its logins" });
  assert.equal(await order("https://bank.com/password"), "ji");
  assert.equal(callsTo(bg, "credentials.fill").length, 0);
});

test("Open & Fill opens the website only after the app agreed, and sees no secret", async () => {
  let reply = { locked: false };
  const bg = background({ answer: app({ "app.open": () => reply }) });
  assert.deepEqual(await bg.popup("open-fill", { itemID: "i", url: "https://bank.com/" }), { filled: true });
  assert.deepEqual(bg.calls, [["app.open", { action: "fill", itemID: "i", url: "https://bank.com/" }]]);
  assert.deepEqual(bg.opened, ["https://bank.com/"]);
  for (reply of [{ error: "not approved in Passwards" }, { locked: true }]) {
    await bg.popup("open-fill", { itemID: "i", url: "https://bank.com/" });
    assert.equal(bg.badge, "!");
  }
  assert.equal(bg.opened.length, 1);
  for (const cmd of ["open-fill", "set-favorite", "hidden-sites", "show-all-sites"]) {
    assert.equal((await bg.page("https://a.com/", cmd, { itemID: "i", url: "https://bank.com/" })).error, "not allowed");
  }
});

test("hidden websites can be listed and shown again", async () => {
  const bg = background({ answer: app() });
  for (const site of ["https://a.com/x", "https://b.com/"]) await bg.page(site, "hide-site");
  assert.deepEqual(await bg.popup("hidden-sites"), { sites: ["https://a.com", "https://b.com"] });
  await bg.popup("set-site-hidden", { url: "https://a.com", hidden: false });
  assert.deepEqual(await bg.popup("hidden-sites"), { sites: ["https://b.com"] });
  await bg.popup("show-all-sites");
  assert.deepEqual(await bg.popup("hidden-sites"), { sites: [] });
});

test("the popup's fill goes to the tab with the origin that was approved", async () => {
  const bg = background({ answer: app({ "credentials.fill": ({ itemID }) => (itemID === "i" ? { username: "me", password: "p" } : { error: "not approved in Passwards" }) }) });
  assert((await bg.popup("fill-tab", { tabId: 7, url: "https://a.com/x?y", itemID: "i" })).filled);
  assert.deepEqual(bg.toTabs, [[7, { cmd: "fill-form", origin: "https://a.com", username: "me", password: "p" }]]);
  assert.equal(bg.badge, "");
  assert.equal((await bg.popup("fill-tab", { tabId: 7, url: "https://a.com/x", itemID: "no" })).error, "not approved in Passwards");
  assert.equal(bg.toTabs.length, 1);
  assert.equal(bg.badge, "!");
});

test("copies are made by the app: no secret comes back", async () => {
  const bg = background({ answer: app({ "credentials.copy": {}, "code.copy": {} }) });
  assert.deepEqual(await bg.popup("copy-password", { itemID: "i" }), {});
  assert.deepEqual(await bg.popup("copy-code", { itemID: "i" }), {});
  assert.deepEqual(bg.calls, [["credentials.copy", { itemID: "i" }], ["code.copy", { itemID: "i" }]]);
});

test("the fill shortcut says so when there was nothing to fill", async () => {
  const bg = background({ answer: app() });
  await bg.command("fill-login", { id: 5 });
  assert.deepEqual([bg.toTabs, bg.badge], [[[5, { cmd: "shortcut-fill" }]], ""]);
  bg.tabReply = false;
  await bg.command("fill-login", { id: 5 });
  assert.equal(bg.badge, "!");
});

test("a generated password counts as used only if the page took it", async () => {
  const bg = background({ answer: app({ status: { locked: false, version: 3 } }) });
  await bg.popup("state");
  const fill = () => bg.popup("fill-generated", { tabId: 5, url: "https://a.com/", password: "generated-secret" });
  bg.tabReply = { filled: false, reason: "no new-password field on this page" };
  await fill();
  assert.deepEqual(callsTo(bg, "password.used"), []);
  bg.tabReply = { filled: true };
  await fill();
  assert.deepEqual(callsTo(bg, "password.used"), [{ password: "generated-secret" }]);
});

test("suggested passwords follow the saved settings and the page's limit, but are never PINs", async () => {
  const bg = background({ answer: app() });
  bg.store.recipe = { kind: "pin", length: 6 };
  assert.deepEqual(await bg.page("https://a.com/", "suggest-password", { maxLength: 16 }), { password: "generated-secret" });
  assert.deepEqual(callsTo(bg, "password.generate"), [{ recipe: { kind: "smart", maxLength: 16 } }]);
});

test("the popup reads the whole list, page by page", async () => {
  const bg = background({ answer: app({ "credentials.query": ({ offset }) => (offset === 0
    ? { matches: [{ itemID: "1" }], next: 1, vaults: [{ id: "v", name: "P" }] } : { matches: [{ itemID: "2" }], vaults: [{ id: "v", name: "P" }] }) }) });
  await bg.popup("state");
  assert.deepEqual((await bg.popup("items")).matches.map((m) => m.itemID), ["1", "2"]);
});

test("an app from before version 2 is only asked what it knows", async () => {
  const bg = background({ answer: app({ status: { locked: false } }) });
  assert.equal((await bg.popup("state")).version, 1);
  await bg.popup("items");
  await bg.page("https://bank.com/", "page-logins");
  await bg.page("https://bank.com/login", "capture", { captured });
  await bg.page("https://bank.com/", "save-offer", {});
  await bg.page("https://bank.com/", "save-login", { mode: "update", itemID: "i" });
  const known = ["status", "credentials.query", "credentials.fill", "credentials.copy", "login.check", "login.save", "fill.pending"];
  assert.deepEqual(bg.calls.map(([m]) => m).filter((m) => !known.includes(m)), []);
  assert.equal(callsTo(bg, "login.save")[0].itemID, undefined);
});

test("not paired: pages stay quiet", async () => {
  const bg = background({ answer: app(), paired: false });
  assert.deepEqual(await bg.page("https://a.com/", "page-logins"), { paired: false });
  assert.deepEqual(await bg.page("https://a.com/", "pending-fill"), {});
  assert.equal(bg.calls.length, 0);
});

test("browser names", () => {
  const { browserName } = background({ answer: app() }).exports;
  const brands = (...names) => ({ brands: names.map((brand) => ({ brand })) });
  assert.equal(browserName(brands("Not;A=Brand", "Chromium", "Google Chrome")), "Google Chrome");
  assert.equal(browserName(brands("Brave", "Chromium")), "Brave");
  assert.equal(browserName(brands("Microsoft Edge", "Chromium")), "Microsoft Edge");
  assert.equal(browserName(brands("Chromium")), "Chromium");
  assert.equal(browserName({ userAgent: "Mozilla/5.0 (Macintosh) Version/18.4 Safari/605.1.15" }), "Safari");
  assert.equal(browserName({ userAgent: "Mozilla/5.0 Chrome/140 Safari/537" }), undefined);
  assert.equal(browserName(), undefined);
});

// ------------------------------------------------- over a real connection

test("the pairing commitment matches the app's", async () => {
  const bg = background({ app: fakeApp() });
  assert.equal(await bg.run("pairingCommitment(new Uint8Array(32).fill(1))"), "H0AtgopWokI+HiuOxmhJ8UkRMfQKL8tp2UD42uIpXBE=");
});

test("pair, talk, get disconnected in the app, pair again", async () => {
  const passwards = fakeApp(app());
  const bg = background({ app: passwards, paired: false });
  assert.deepEqual(await bg.popup("state"), { paired: false });
  assert.deepEqual(await bg.popup("pair"), { ok: true });
  assert.match(bg.events[0].code, /^\d{6}$/);
  assert.deepEqual(await bg.popup("state"), { paired: true, locked: false, version: 2 });
  assert.deepEqual((await bg.popup("query", { url: "https://a.com/" })).matches, [login]);

  passwards.pairings.clear(); // "Disconnect" in Settings
  passwards.refuseNext = true;
  assert.deepEqual(await bg.popup("state"), { paired: false });
  assert.equal(bg.store.pairingSecret, undefined);
  assert.deepEqual(await bg.popup("pair"), { ok: true });
  assert.equal((await bg.popup("state")).paired, true);
});

test("pairing fails when the app's key isn't the one it committed to, or the user declines", async () => {
  for (const [setting, error] of [["swapKey", /tampered/], ["approves", /rejected/]]) {
    const passwards = Object.assign(fakeApp(app()), { swapKey: null, [setting]: setting === "swapKey" });
    const bg = background({ app: passwards, paired: false });
    assert.match((await bg.popup("pair")).error, error);
    assert.equal(bg.store.pairingSecret, undefined);
    if (setting === "swapKey") assert.equal(bg.events.length, 0); // no code to compare
  }
});

test("two requests at once share one session and stay in order", async () => {
  const passwards = fakeApp(app());
  const bg = background({ app: passwards, paired: false });
  await bg.popup("pair");
  passwards.hellos.length = 0;
  const replies = await Promise.all([bg.popup("state"), bg.popup("query", { url: "https://a.com/" }), bg.popup("copy-code", { itemID: "i" })]);
  assert(replies.every((reply) => !reply.error));
  assert.equal(passwards.hellos.length, 1);
});

test("a refused request is repeated, one that may have been carried out is not", async () => {
  const passwards = fakeApp(app());
  const bg = background({ app: passwards, paired: false });
  await bg.popup("pair");
  await bg.popup("state");

  passwards.refuseNext = true; // the app never saw it
  assert.equal((await bg.popup("fill-tab", { tabId: 1, url: "https://a.com/", itemID: "i" })).filled, true);

  let drops = 0;
  passwards.answer = (method, request) => (method === "credentials.fill" ? (drops += 1, "drop") : app()(method, request));
  assert((await bg.popup("fill-tab", { tabId: 1, url: "https://a.com/", itemID: "i" })).error);
  assert.equal(drops, 1); // Touch ID must not be asked a second time
  assert.equal((await bg.popup("state")).paired, true); // and the next request works
});

// A paired extension whose app isn't running.
async function closedApp() {
  const passwards = fakeApp(app());
  const bg = background({ app: passwards, paired: false });
  assert.deepEqual(await bg.popup("pair"), { ok: true });
  passwards.running = false;
  return { passwards, bg };
}

test("a page never opens the app by itself, only a click does", async () => {
  const clicked = ["fill-item", "fill-item-code", "save-login", "unlock"];
  const { bg: any } = await closedApp();
  for (const cmd of any.run("Object.keys(PAGE_COMMANDS)").filter((cmd) => !clicked.includes(cmd))) {
    const { passwards, bg } = await closedApp();
    bg.run("appVersion = 3");
    if (cmd === "save-offer") await bg.page("https://a.com/", "capture", { captured });
    await bg.page("https://a.com/", cmd, { itemID: "i", password: "x", captured });
    await new Promise((resolve) => setTimeout(resolve, 5));
    assert.equal(passwards.launches, 0, cmd);
  }
  for (const cmd of ["fill-item", "unlock"]) {
    const { passwards, bg } = await closedApp();
    await bg.page("https://a.com/", cmd, { itemID: "i" });
    assert.equal(passwards.launches, 1, cmd);
  }
});

test("the popup opens the app, but locking it doesn't", async () => {
  const { passwards, bg } = await closedApp();
  await bg.popup("lock-app");
  assert.equal(passwards.launches, 0);
  assert.equal((await bg.popup("state")).paired, true);
  assert.equal(passwards.launches, 1);
});

test("a click opens the app even while a page is asking in vain", async () => {
  const { passwards, bg } = await closedApp();
  const page = bg.run('rpc("status", {}, PASSIVE).then(() => "", (error) => error.message)');
  assert(bg.run("starting && !starting.launch")); // the page's is under way
  const popup = await bg.popup("state");
  assert.match(await page, /running/);
  assert.equal(popup.paired, true);
  assert.equal(passwards.launches, 1);
});
