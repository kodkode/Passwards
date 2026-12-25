// The popup's list, addresses and generator settings.
const test = require("node:test");
const assert = require("node:assert/strict");
const { load, plain } = require("./fake-chrome.js");
const popup = load("popup.js").exports;

const items = [
  { itemID: "a", title: "Apple", username: "me@x.org", favorite: true, vaultID: "v1", urls: ["apple.com"] },
  { itemID: "b", title: "Bank", username: "me", vaultID: "v2", urls: ["https://bank.example"] },
  { itemID: "g", title: "Grape Shop", username: "apple-fan", vaultID: "v1" }, // no urls, as from an old app
];
const shown = (suggested, options) => plain(popup.sections(items, new Set(suggested), options))
  .map((section) => [section.heading, section.items.map((item) => item.itemID).join("")]);

test("the current site's logins come first and aren't repeated", () => {
  assert.deepEqual(shown(["b"]).map(([, ids]) => ids), ["b", "ag"]);
  assert.deepEqual(shown([]), [[null, "abg"]]);
});

test("favorites and vaults", () => {
  assert.deepEqual(shown(["b"], { filter: "favorites" }), [[null, "a"]]);
  assert.deepEqual(shown(["b"], { filter: "v1" }), [[null, "ag"]]);
});

test("search covers titles, usernames and websites, best first", () => {
  assert.deepEqual(shown(["b"], { search: " APPLE " }), [[null, "ag"]]);
  assert.deepEqual(shown([], { search: "bank.ex" }), [[null, "b"]]);
  assert.deepEqual(shown([], { search: "shop" }), [[null, "g"]]);
  assert.deepEqual(shown([], { search: "nothing" }), [[null, ""]]);
});

test("only web addresses are opened", () => {
  assert.equal(popup.webAddress("httpbin.org").href, "https://httpbin.org/");
  assert.equal(popup.webAddress("http://router.local").href, "http://router.local/");
  assert.equal(popup.webAddress("example.com:8080/x").href, "https://example.com:8080/x");
  for (const bad of ["file:///etc/passwd", "javascript://x/%0aalert(1)", "chrome://settings", ""]) {
    assert.equal(popup.webAddress(bad), null, bad);
  }
  // Without "//" it is taken for a host name, never run.
  assert.notEqual(popup.webAddress("javascript:alert(1)")?.protocol, "javascript:");
});

test("generator settings stay in range", () => {
  assert.deepEqual([popup.normalRecipe().kind, popup.normalRecipe().length], ["smart", undefined]);
  assert.equal(popup.normalRecipe({ kind: "random" }).length, 20);
  assert.equal(popup.normalRecipe({ kind: "pin", length: 40 }).length, 12);
  assert.equal(popup.normalRecipe({ kind: "random", length: "3" }).length, 8);
  assert.equal(popup.normalRecipe({ kind: "memorable", length: undefined }).length, 4);
  assert.equal(popup.normalRecipe({ kind: "nonsense", length: 5 }).kind, "smart");
});
