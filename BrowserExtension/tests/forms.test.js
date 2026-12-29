// What the content script makes of a page's fields: which is which, what gets
// captured and which buttons count as signing in.
const test = require("node:test");
const assert = require("node:assert/strict");
const { load, plain } = require("./fake-chrome.js");
const forms = load("content.js").exports;

const pw = (name = "", extra = {}) => ({ type: "password", name, ...extra });
const text = (name = "", extra = {}) => ({ type: "text", name, ...extra });
const classify = (fields, hints) => {
  const { kind, username, current, next, confirm, codes } = plain(forms.classify(fields, hints));
  return JSON.parse(JSON.stringify({ kind, username, current, next, confirm, codes }));
};
const captured = (fields, hints) => plain(forms.captured(fields, forms.classify(fields, hints)));

test("a plain sign-in form", () => {
  assert.deepEqual(classify([text("email"), pw("password")]), { kind: "login", username: 0, current: 1 });
  assert.deepEqual(classify([text("q1"), pw()]), { kind: "login", username: 0, current: 1 });
});

test("the username is the marked field, else the likely one, else the nearest before the password", () => {
  assert.equal(classify([text("a", { autocomplete: "username" }), text("email"), pw()]).username, 0);
  assert.equal(classify([text("user"), text("company"), pw()]).username, 0);
  assert.equal(classify([text("a"), text("b"), pw()]).username, 1);
  assert.equal(classify([pw(), text("email")]).username, undefined);
});

test("change-password forms: the new password is captured, never the old or the first one", () => {
  const cases = [
    [pw("old_password", { value: "old" }), pw("new_password", { value: "new" }), pw("confirm_password", { value: "new" })],
    [pw("a", { autocomplete: "current-password", value: "old" }), pw("b", { autocomplete: "new-password", value: "new" }), pw("c", { autocomplete: "new-password", value: "new" })],
    [pw("p1", { value: "old" }), pw("p2", { value: "new" }), pw("p3", { value: "new" })], // nothing to go by
    [pw("p1", { value: "new" }), pw("p2", { value: "new" }), pw("p3", { value: "old" })], // the old one asked last
    [pw("p1", { value: "old" }), pw("p2", { value: "new" })],
    [pw("currentPassword", { value: "old" }), pw("password", { value: "new" })],
    [pw("password", { value: "old" }), pw("newPassword", { value: "new" })],
    [pw("password", { value: "old" }), pw("newPassword", { value: "new" }), pw("newPassword2", { value: "new" })],
  ];
  for (const fields of cases) {
    const result = captured(fields);
    assert.equal(result.password, "new", JSON.stringify(fields));
    assert.equal(result.kind, "change", JSON.stringify(fields));
  }
});

test("sign-up forms", () => {
  assert.deepEqual(classify([text("email"), pw("password"), pw("password_confirm")]), { kind: "signup", username: 0, next: 1, confirm: 2 });
  assert.deepEqual(classify([text("email"), pw("password")], "signup-form /register Create account"), { kind: "signup", username: 0, next: 1 });
  assert.equal(classify([text("email"), pw("password")], "login Sign in Register").kind, "login");
  assert.equal(captured([text("email", { value: " me@x.org " }), pw("p1", { value: "s" }), pw("p2", { value: "s" })]).username, "me@x.org");
  assert.equal(captured([text("email", { value: "me" }), pw("p1", { value: "s" }), pw("p2", { value: "s" })]).password, "s");
});

test("a single password field asks for the saved password unless it says new", () => {
  assert.deepEqual(classify([pw("password", { label: "Confirm your password to continue" })]), { kind: "login", current: 0 });
  assert.deepEqual(classify([text("user"), pw("reenter_password")]), { kind: "login", username: 0, current: 1 });
  assert.deepEqual(classify([pw("newPassword")]), { kind: "signup", next: 0 });
});

test("a bank's passcode is a password, a one-time passcode is a code", () => {
  assert.deepEqual(classify([text("user"), pw("passcode")]), { kind: "login", username: 0, current: 1 });
  assert.equal(classify([pw("x", { label: "One-time passcode" })]).kind, "code");
  assert.equal(classify([text("passcode")]).kind, "code");
});

test("a password shown as text is still the password", () => {
  const fields = [text("user", { value: "me" }), text("x", { autocomplete: "current-password", value: "s" })];
  assert.deepEqual(captured(fields), { username: "me", password: "s", kind: "login" });
});

test("nothing is captured from an empty password", () => {
  assert.equal(captured([text("email", { value: "me" }), pw("password", { value: "" })]), null);
  assert.equal(captured([text("email", { value: "me" })], "login"), null);
});

test("one-time code fields", () => {
  assert.deepEqual(classify([text("x", { autocomplete: "one-time-code" })]), { kind: "code", codes: [0] });
  assert.deepEqual(classify([text("otpCode")]), { kind: "code", codes: [0] });
  assert.deepEqual(classify([pw("totp")]), { kind: "code", codes: [0] });
  const digits = Array.from({ length: 6 }, (_, i) => text(`d${i}`, { maxLength: 1 }));
  assert.deepEqual(classify([{ ...digits[0], autocomplete: "one-time-code" }, ...digits.slice(1)]).codes, [0, 1, 2, 3, 4, 5]);
  assert.deepEqual(classify(digits, "two-factor verify").codes, [0, 1, 2, 3, 4, 5]);
  for (const name of ["zipcode", "promo_code", "country-code", "cardSecurityCode", "discount"]) {
    assert.notEqual(classify([text(name)]).kind, "code", name);
  }
});

test("a code beside a password does not hide the sign-in", () => {
  assert.equal(classify([text("user"), pw("password"), text("otp")]).kind, "login");
});

test("the first step of a two-step sign-in, but not every email field", () => {
  assert.deepEqual(classify([text("x", { autocomplete: "username" })]), { kind: "username", username: 0 });
  assert.deepEqual(classify([{ type: "email", name: "email" }], "/login Next"), { kind: "username", username: 0 });
  assert.equal(classify([{ type: "email", name: "email" }], "newsletter Subscribe").kind, null);
  assert.equal(classify([text("search")]).kind, null);
  assert.equal(classify([]).kind, null);
});

test("a show-password button does not count as signing in", () => {
  for (const label of ["Show password", "Hide", "Toggle password visibility", "Reveal", "eye icon", "", "Forgot password?", "Cancel", "Back", "Copy", "Close"]) {
    assert.equal(forms.isSubmit({ type: "submit", label }), false, label);
    assert.equal(forms.isSubmit({ type: "button", label }), false, label);
  }
  for (const label of ["Sign in", "Log In", "Continue", "Next", "Save changes", "Change password", "Create account", "Reset password"]) {
    assert.equal(forms.isSubmit({ type: "submit", label }), true, label);
  }
  assert.equal(forms.isSubmit({ type: "button", label: "Sign in" }), true);
  assert.equal(forms.isSubmit({ type: "submit", label: "Anmelden" }), true); // a submit button in any language
  assert.equal(forms.isSubmit({ type: "button", label: "Add to cart" }), false);
  assert.equal(forms.isSubmit({ type: "reset", label: "Sign in" }), false);
});

test("codes over several boxes", () => {
  assert.deepEqual(plain(forms.splitCode("123456", 1)), ["123456"]);
  assert.deepEqual(plain(forms.splitCode("123456", 6)), ["1", "2", "3", "4", "5", "6"]);
  assert.equal(forms.splitCode("123456", 4), null);
});

test("logins to choose from can be told apart", () => {
  const vaults = [{ id: "p", name: "Personal" }, { id: "w", name: "Work" }];
  const names = (...candidates) => plain(forms.loginNames(candidates, vaults));
  const bank = (username, vaultID) => ({ title: "Bank", username, vaultID });
  assert.deepEqual(names(bank("me", "p"), bank("you", "w"), bank("", "w")), ["Bank (me)", "Bank (you)", "Bank"]);
  assert.deepEqual(names(bank("me", "p"), bank("me", "w"), bank("you", "w")),
    ["Bank (me), Personal", "Bank (me), Work", "Bank (you)"]);
  // An app from before this fix doesn't say which vault.
  assert.deepEqual(names(bank("me"), bank("me")), ["Bank (me)", "Bank (me)"]);
});

test("names for new logins", () => {
  assert.equal(forms.siteName("github.com", "GitHub"), "GitHub");
  assert.equal(forms.siteName("www.example.com"), "Example");
  assert.equal(forms.siteName("login.shop.co.uk", ""), "Shop");
  assert.equal(forms.siteName("accounts.example.org", "A very long slogan that is not a name at all"), "Example");
  assert.equal(forms.siteName("localhost"), "localhost");
  assert.equal(forms.siteName("192.168.1.1"), "192.168.1.1");
});
