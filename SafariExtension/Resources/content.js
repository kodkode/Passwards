// Passwards content script: fills sign-in forms, shows the Passwards menu in their
// fields and offers to save what was typed.
//
// The first part decides which field is what and what gets captured. It has no DOM
// access, works on plain descriptions of fields, and is tested in tests/.

const PasswardsForms = (() => {
  // A field: { type, name, id, autocomplete, label, placeholder, maxLength,
  //            value, editable, visible }
  const text = (f) => [f.name, f.id, f.label, f.placeholder].filter(Boolean).join(" ").toLowerCase();
  const tokens = (f) => (f.autocomplete ?? "").toLowerCase().split(/\s+/);

  const CONFIRM = /confirm|repeat|retype|re-?enter|re-?type|verif|again|(password|passwd|pwd)[-_]?2\b/;
  const CURRENT = /current|old[-_ ]?p|\bold\b|existing|previous/;
  const NEW = /new|create|choose/;
  const CODE = /one[-_ ]?time|\botp\b|otp[-_]?code|totp|\b2fa\b|\bmfa\b|two[-_ ]?factor|authenticator|(verification|security|auth|login|sign-?in|access)[-_ ]?code|passcode/;
  const NOT_CODE = /zip|postal|country|promo|coupon|gift|area|captcha|cvv|cvc|card/;
  const USERNAME = /user|login|e-?mail|account|identifier|phone|member|nickname/;
  const NOT_USERNAME = /search|query|coupon|promo|first[-_ ]?name|last[-_ ]?name|full[-_ ]?name|address|city|captcha|newsletter|subscribe/;

  // What one field is by itself: "current" | "new" | "confirm" | "password" (can't
  // tell) | "code" | "username" | "text" | null
  function role(field) {
    const auto = tokens(field);
    const words = text(field);
    if (auto.includes("one-time-code")) return "code";
    // "Show password" turns the field into a text field.
    if (field.type === "password" || auto.includes("current-password") || auto.includes("new-password")) {
      if (auto.includes("current-password")) return "current";
      if (auto.includes("new-password")) return CONFIRM.test(words) ? "confirm" : "new";
      // Banks call their password "passcode", so here that word alone says nothing.
      if (CODE.test(words.replaceAll("passcode", "")) && !/password|passwd|pwd/.test(words)) return "code";
      if (CONFIRM.test(words)) return "confirm";
      if (CURRENT.test(words)) return "current";
      if (NEW.test(words)) return "new";
      return "password";
    }
    if (!["text", "email", "tel", "number", "", undefined].includes(field.type)) return null;
    if (auto.includes("username") || auto.includes("webauthn")) return "username";
    if (CODE.test(words) && !NOT_CODE.test(words)) return "code";
    if (field.type === "number") return null;
    if (auto.includes("email") || field.type === "email") return "username";
    if (NOT_USERNAME.test(words)) return null;
    return USERNAME.test(words) ? "username" : "text";
  }

  const SIGN_UP = /sign[-_ ]?up|register|registration|create[-_ ]?(an[-_ ]?)?account|join/;
  const SIGN_IN = /log[-_ ]?in|log[-_ ]?on|sign[-_ ]?in|signin|auth|identifier/;

  // What a form is for, given its visible fields in page order. Fields are returned
  // as indexes. `hints` is the form's own wording: id, action, button.
  // kind: "login" | "signup" | "change" | "username" | "code" | null
  function classify(fields, hints = "") {
    const roles = fields.map(role);
    const at = (name) => roles.flatMap((r, i) => (r === name ? [i] : []));
    const passwords = roles.flatMap((r, i) => (["current", "new", "confirm", "password"].includes(r) ? [i] : []));
    const wording = hints.toLowerCase();

    if (!passwords.length) {
      const codes = at("code");
      // Six boxes for one digit each: only the first says what they are, if any.
      const digits = fields.flatMap((f, i) => (f.maxLength === 1 && role(f) !== null ? [i] : []));
      if (digits.length >= 4 && digits.length <= 8 && (codes.length || CODE.test(wording))) return { kind: "code", codes: digits };
      if (codes.length) return { kind: "code", codes: [codes[0]] };
      const names = at("username");
      const sure = names.find((i) => tokens(fields[i]).includes("username"));
      if (sure !== undefined) return { kind: "username", username: sure };
      if (names.length === 1 && SIGN_IN.test(wording) && !SIGN_UP.test(wording)) return { kind: "username", username: names[0] };
      return { kind: null };
    }

    const { current, next, confirm } = sortPasswords(passwords, roles, fields, wording);
    const first = Math.min(...passwords);
    const before = roles.flatMap((r, i) => (i < first && (r === "username" || r === "text") ? [i] : []));
    const username = before.findLast((i) => tokens(fields[i]).includes("username"))
      ?? before.findLast((i) => roles[i] === "username") ?? before.at(-1);
    const kind = next === undefined ? "login" : current === undefined ? "signup" : "change";
    return { kind, username, current, next, confirm };
  }

  function sortPasswords(passwords, roles, fields, wording) {
    const named = (name) => passwords.find((i) => roles[i] === name);
    let current = named("current"), next = named("new"), confirm = named("confirm");
    const rest = passwords.filter((i) => roles[i] === "password");
    const value = (i) => fields[i].value ?? "";

    if (passwords.length === 1) {
      const [only] = passwords;
      if (roles[only] === "password") return SIGN_UP.test(wording) && !SIGN_IN.test(wording) ? { next: only } : { current: only };
      // "Confirm your password" alone asks for the one you have.
      return roles[only] === "new" ? { next: only } : { current: only };
    }
    if (rest.length === passwords.length) {
      // No labels to go by. Equal values are a new password and its repetition.
      const pair = passwords.find((i, n) => n > 0 && value(i) && value(i) === value(passwords[n - 1]));
      if (pair !== undefined) {
        const n = passwords.indexOf(pair);
        return { current: passwords.find((i) => i !== pair && i !== passwords[n - 1]), next: passwords[n - 1], confirm: pair };
      }
      if (passwords.length === 2) {
        return value(rest[0]) && value(rest[1]) ? { current: rest[0], next: rest[1] } : { next: rest[0], confirm: rest[1] };
      }
      return { current: rest[0], next: rest[1], confirm: rest[2] };
    }
    // Some are labeled: the others take the free places in the usual order.
    if (current === undefined && rest.length && (next !== undefined || (confirm !== undefined && rest.length > 1))) current = rest.shift();
    if (next === undefined && rest.length) next = rest.shift();
    if (confirm === undefined && rest.length) confirm = rest.shift();
    if (next === undefined && confirm !== undefined) { next = confirm; confirm = undefined; }
    return { current, next, confirm };
  }

  // The password that counts after submitting: the new one if there is one.
  function captured(fields, form) {
    const index = form.kind === "login" ? form.current : form.next;
    const password = index === undefined ? "" : fields[index].value ?? "";
    if (!password) return null;
    const username = form.username === undefined ? "" : (fields[form.username].value ?? "").trim();
    return { username, password, kind: form.kind };
  }

  // Whether a click on this control can send the form. A show-password or cancel
  // button must not count as signing in.
  const REVEAL = /show|hide|reveal|toggle|visib|peek|\beye\b/;
  const SUBMIT = /log ?in|log ?on|sign ?in|sign ?up|register|create|continue|next|submit|save|change|update|confirm|join|\benter|\bgo\b/;
  const OTHER = /cancel|close|back|forgot|clear|generate|copy|help|dismiss|another way/;
  function isSubmit({ type, label = "" }) {
    const words = label.trim().toLowerCase();
    // Without a name it is probably an icon. If it sends the form after all, the
    // form's own submit event tells.
    if (!words || type === "reset" || REVEAL.test(words)) return false;
    if (SUBMIT.test(words)) return true;
    return !OTHER.test(words) && (type === "submit" || type === "image");
  }

  // One code over one or several boxes, or null if it doesn't fit.
  function splitCode(code, boxes) {
    if (boxes === 1) return [code];
    return code.length === boxes ? [...code] : null;
  }

  // A short name for a new login: "GitHub" from the page, else from its address.
  function siteName(host, declared) {
    const name = (declared ?? "").trim();
    if (name && name.length <= 30) return name;
    if (/^[\d.]+$|:/.test(host)) return host;
    const parts = host.replace(/^www\./, "").split(".");
    if (parts.length < 2) return host;
    const shared = parts.length > 2 && /^(co|com|org|net|gov|ac|edu)$/.test(parts.at(-2)) && parts.at(-1).length === 2;
    const label = parts.at(shared ? -3 : -2);
    return label[0].toUpperCase() + label.slice(1);
  }

  // How the save dialog lists the logins of a site.
  function loginNames(candidates, vaults) {
    const names = candidates.map((c) => c.username ? `${c.title} (${c.username})` : c.title);
    return names.map((name, i) => {
      const vault = names.indexOf(name) !== names.lastIndexOf(name) && vaults.find((v) => v.id === candidates[i].vaultID);
      return vault ? `${name}, ${vault.name}` : name;
    });
  }

  return { role, classify, captured, isSubmit, splitCode, siteName, loginNames };
})();

if (typeof module !== "undefined") module.exports = PasswardsForms;

if (typeof window !== "undefined" && window.top === window) (() => {
  const { classify, captured, isSubmit, splitCode, siteName, loginNames } = PasswardsForms;

  const send = async (cmd, extra = {}) => {
    try {
      return (await chrome.runtime.sendMessage({ cmd, ...extra })) ?? {};
    } catch {
      return { error: "Reload this page to use Passwards." }; // the extension was updated
    }
  };

  // ------------------------------------------------------------ reading forms

  function visible(el) {
    const rect = el.getBoundingClientRect();
    if (rect.width < 2 || rect.height < 2) return false;
    return el.checkVisibility ? el.checkVisibility({ checkVisibilityCSS: true, checkOpacity: true, opacityProperty: true, visibilityProperty: true }) : true;
  }

  // Fields that held a password stay password fields after "show password".
  const passwordFields = new WeakSet();
  const isPassword = (input) => {
    if (input.type === "password") passwordFields.add(input);
    return passwordFields.has(input);
  };

  const describe = (input) => ({
    type: isPassword(input) ? "password" : input.type, name: input.name, id: input.id,
    autocomplete: input.getAttribute("autocomplete") ?? "",
    label: input.getAttribute("aria-label") ?? input.labels?.[0]?.textContent?.trim().slice(0, 80) ?? "",
    placeholder: input.placeholder,
    maxLength: input.maxLength > 0 ? input.maxLength : undefined,
    value: input.value,
  });

  // The fields that belong together with `input`: its form, or the formless ones.
  function readForm(scope) {
    const inputs = [...scope.querySelectorAll("input")]
      .filter((input) => (scope.tagName === "FORM" || !input.form) && !input.disabled && visible(input));
    const fields = inputs.map(describe);
    const button = [...scope.querySelectorAll('button, input[type="submit"]')].slice(0, 10)
      .map((b) => b.value || b.textContent.trim().slice(0, 40)).join(" ");
    const hints = scope.tagName === "FORM"
      ? [scope.id, scope.getAttribute("name"), scope.getAttribute("action"), scope.className, button, location.pathname].join(" ")
      : [button, location.pathname].join(" ");
    const form = classify(fields, hints);
    const el = (index) => (index === undefined ? undefined : inputs[index]);
    return {
      ...form, scope, fields, raw: form,
      usernameField: el(form.username), currentField: el(form.current), newField: el(form.next),
      confirmField: el(form.confirm), codeFields: (form.codes ?? []).map(el),
    };
  }

  const formOf = (input) => readForm(input.form ?? input.getRootNode());

  // Every document tree on the page, including open shadow roots.
  function* roots(root = document) {
    yield root;
    for (const el of root.querySelectorAll("*")) if (el.shadowRoot) yield* roots(el.shadowRoot);
  }

  function allForms() {
    const forms = [];
    for (const root of roots()) {
      const scopes = new Set([...root.querySelectorAll("input")].map((input) => input.form ?? root));
      forms.push(...[...scopes].map(readForm));
    }
    return forms;
  }

  // Where a saved login goes: never into a "new password" field, unless it is the
  // form's only password field and may just be mislabeled.
  function signInTarget() {
    const forms = allForms();
    const usable = (f) => f.currentField ?? (f.kind === "signup" && !f.confirmField ? f.newField : undefined);
    for (const kind of ["login", "change", "signup"]) {
      const form = forms.find((f) => f.kind === kind && usable(f));
      if (form) return { username: form.usernameField, password: usable(form), scope: form.scope };
    }
    const step = forms.find((f) => f.kind === "username");
    return step ? { username: step.usernameField, scope: step.scope } : null;
  }

  // ------------------------------------------------------------------ filling

  function setValue(input, value) {
    if (!input || input.readOnly || value == null) return;
    // React/Vue listen for synthetic events; set via the native setter.
    const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value").set;
    setter.call(input, value);
    input.dispatchEvent(new Event("input", { bubbles: true, composed: true }));
    input.dispatchEvent(new Event("change", { bubbles: true, composed: true }));
  }

  function fillLogin(creds, target = signInTarget()) {
    if (!target) return { filled: false, reason: "no sign-in form on this page" };
    if (creds.username) setValue(target.username, creds.username);
    if (target.password && creds.password) setValue(target.password, creds.password);
    return { filled: true, onlyUsername: !target.password };
  }

  function fillCode(code, codeFields = allForms().find((f) => f.kind === "code")?.codeFields) {
    if (!codeFields?.length) return { filled: false, reason: "no code field on this page" };
    const parts = splitCode(code, codeFields.length);
    if (!parts) return { filled: false, reason: "the code doesn’t fit this page" };
    codeFields.forEach((input, i) => setValue(input, parts[i]));
    return { filled: true };
  }

  function fillNewPassword(password, form = allForms().find((f) => f.newField)) {
    if (!form?.newField) return { filled: false, reason: "no new-password field on this page" };
    setValue(form.newField, password);
    setValue(form.confirmField, password);
    // Nobody has seen this password, so offer to save it even if the sending of
    // the form goes unnoticed.
    capture(form.scope);
    return { filled: true };
  }

  chrome.runtime.onMessage.addListener((message, sender, sendResponse) => {
    if (message.cmd === "shortcut-fill") { shortcutFill().then(sendResponse); return true; }
    const fill = {
      "fill-form": () => fillLogin(message),
      "fill-code": () => fillCode(message.code),
      "fill-new-password": () => fillNewPassword(message.password),
    }[message.cmd];
    if (!fill) return;
    // The tab may have moved to another site while the user was approving.
    sendResponse(message.origin === location.origin ? fill() : { filled: false, reason: "the page changed" });
  });

  // ----------------------------------------------------------- open & fill

  // The app may have staged a one-shot fill for this domain ("Open & Fill"
  // clicked in Passwards). Login forms often render late, so retry briefly.
  async function checkPendingFill() {
    const creds = await send("pending-fill");
    if (!creds.password) return;
    const start = Date.now();
    let named = false;
    while (Date.now() < start + 8000) {
      const target = signInTarget();
      if (target?.password) {
        fillLogin(creds, target);
        if (creds.submit) {
          await new Promise((r) => setTimeout(r, 150)); // let framework state settle
          submitLogin(target);
        }
        return;
      }
      // The page asks for the username first; the password field may come after it.
      if (target && !named && Date.now() > start + 1500) {
        named = true;
        if (!target.username.value) setValue(target.username, creds.username);
      }
      await new Promise((r) => setTimeout(r, 250));
    }
  }

  function submitLogin({ scope, password }) {
    const button = scope.querySelector('button[type="submit"], input[type="submit"]')
      ?? [...scope.querySelectorAll("button")].find((b) => isSubmit(controlOf(b)));
    if (button) {
      button.click();
    } else if (scope.tagName === "FORM") {
      scope.requestSubmit();
    } else {
      // Last resort: Enter in the password field.
      for (const type of ["keydown", "keyup"]) {
        password.dispatchEvent(new KeyboardEvent(type, {
          key: "Enter", code: "Enter", keyCode: 13, bubbles: true,
        }));
      }
    }
  }

  // ------------------------------------------------- noticing a sign-in

  const controlOf = (el) => ({
    type: el.tagName === "BUTTON" || el.tagName === "INPUT" ? el.type : "",
    label: [el.getAttribute("aria-label"), el.title, el.value, el.textContent.trim().slice(0, 60)].filter(Boolean).join(" "),
  });

  function capture(scope) {
    let form = readForm(scope);
    if (!form.kind && scope.tagName !== "FORM") {
      // A button outside the form it sends.
      const filled = allForms().filter((f) => captured(f.fields, f.raw));
      if (filled.length === 1) { [form] = filled; scope = form.scope; }
    }
    if (form.kind === "username" && form.usernameField.value) {
      send("remember-username", { username: form.usernameField.value.trim() });
      return;
    }
    const login = captured(form.fields, form.raw);
    if (!login) return;
    login.title = siteName(location.hostname, document.querySelector('meta[property="og:site_name"], meta[name="application-name"]')?.content);
    // On pages that hide the username field, e.g. the second step of a sign-in.
    login.username ||= scope.querySelector('input[autocomplete~="username"]')?.value?.trim() ?? "";
    // Sent right away: once the page unloads it may be too late.
    send("capture", { captured: login });
    watchForm(form.newField ?? form.currentField);
  }

  const scopeFor = (el) => el.form ?? el.closest("form") ?? el.getRootNode();

  document.addEventListener("click", (event) => {
    const control = event.composedPath()[0]?.closest?.('button, input[type="submit"], input[type="image"], [role="button"]');
    if (event.isTrusted && control && isSubmit(controlOf(control))) capture(scopeFor(control));
  }, true);
  document.addEventListener("keydown", (event) => {
    const input = event.composedPath()[0];
    if (event.isTrusted && event.key === "Enter" && input.tagName === "INPUT" && !input.form) capture(scopeFor(input));
  }, true);

  // Pages that sign in without loading a new page take the form away instead. It
  // must really be gone: a show-password button only changes the field's type.
  let watching = null;
  function watchForm(password) {
    watching?.disconnect();
    const until = Date.now() + 60_000;
    let checking = false;
    const isGone = () => !(password.isConnected && visible(password))
      && !allForms().some((form) => ["login", "signup", "change"].includes(form.kind));
    const observer = watching = new MutationObserver(() => {
      if (checking) return;
      checking = true;
      setTimeout(() => {
        checking = false;
        if (watching !== observer) return;
        if (Date.now() > until) return observer.disconnect();
        if (!isGone()) return;
        observer.disconnect();
        watching = null;
        offerToSave();
      }, 400);
    });
    observer.observe(document.documentElement, {
      childList: true, subtree: true, attributes: true, attributeFilter: ["class", "style", "hidden", "open"],
    });
  }

  async function offerToSave() {
    if (!(await send("has-capture")).captured) return;
    const showsLoginForm = allForms().some((form) => form.kind === "login");
    const { offer } = await send("save-offer", { showsLoginForm });
    if (offer) showSaveCard(offer);
  }

  // =============================================================== on-page UI

  // Everything shown on a page lives in a closed shadow root, which the page can't
  // read, in the browser's top layer, which it can't cover by z-index. The page can
  // still move, fade or cover the element itself to trick the user into clicking
  // (clickjacking), so a click only counts when it is a real one, some time after
  // the element appeared, with nothing altered or in front.
  const CLICK_DELAY = 350;

  const CSS = `
    :host { color-scheme: light dark; }
    * { box-sizing: border-box; }
    .panel, .icon {
      --bg: #fff; --raised: #f3f3f3; --line: #ddd; --text: #1f1f1f; --dim: #606060;
      --hover: #e9e9e9; --accent: #0572ec; --label: #5459bf; --error: #c62f2f;
      font: 13px/1.35 -apple-system, BlinkMacSystemFont, system-ui, sans-serif; color: var(--text); text-align: left;
    }
    @media (prefers-color-scheme: dark) {
      .panel, .icon {
        --bg: #262626; --raised: #2c2c2c; --line: #3d3d3d; --text: #f0f0f0; --dim: #bebebe;
        --hover: #3a3a3a; --label: #8f93e8; --error: #ff7b72;
      }
    }
    .icon { display: block; width: 100%; height: 100%; padding: 0; border: 0; background: none; cursor: pointer; }
    .icon svg { display: block; width: 100%; height: 100%; }
    .panel { background: var(--bg); border: 1px solid var(--line); border-radius: 10px; overflow: hidden; box-shadow: 0 4px 16px #0003; }
    .rows { max-height: 264px; overflow-y: auto; padding: 5px; }
    .row { display: flex; align-items: center; gap: 10px; width: 100%; padding: 6px 8px; border: 0; border-radius: 6px;
      background: none; color: inherit; font: inherit; text-align: left; cursor: pointer; }
    .row:hover, .row.on { background: var(--hover); }
    .row .tile { flex: none; width: 28px; height: 28px; border-radius: 7px; }
    .row .names { min-width: 0; flex: 1; }
    .title, .sub { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
    .title { font-weight: 500; }
    .sub { color: var(--dim); font-size: 12px; }
    .password { font: 12px ui-monospace, Menlo, monospace; white-space: normal; overflow-wrap: anywhere; }
    .note { padding: 10px 13px; color: var(--dim); }
    .foot { display: flex; justify-content: space-between; align-items: center; gap: 8px; padding: 6px 8px 6px 13px;
      border-top: 1px solid var(--line); background: var(--raised); color: var(--dim); font-size: 11px; }
    .link { border: 0; background: none; color: inherit; font: inherit; padding: 3px 6px; border-radius: 5px; cursor: pointer; }
    .link:hover { background: var(--hover); color: var(--text); }
    .live { position: absolute; width: 1px; height: 1px; overflow: hidden; clip-path: inset(50%); }

    .card header { display: flex; align-items: center; gap: 8px; padding: 10px 8px 10px 14px; background: var(--raised);
      border-bottom: 1px solid var(--line); font-weight: 600; }
    .card header svg { width: 18px; height: 18px; }
    .card header span { flex: 1; }
    .close { width: 26px; height: 26px; border: 0; border-radius: 6px; background: none; color: var(--dim); font: 16px/1 system-ui; cursor: pointer; }
    .close:hover { background: var(--hover); }
    .body { padding: 14px; display: grid; gap: 12px; }
    .switch { display: grid; grid-template-columns: 1fr 1fr; padding: 2px; border-radius: 8px; background: var(--raised); border: 1px solid var(--line); }
    .switch button { border: 0; border-radius: 6px; background: none; color: inherit; font: inherit; padding: 4px; cursor: pointer; }
    .switch button[aria-checked="true"] { background: var(--accent); color: #fff; font-weight: 500; }
    .fields { border: 1px solid var(--line); border-radius: 8px; background: var(--raised); }
    .fields > * { display: block; padding: 7px 11px; }
    .fields > * + * { border-top: 1px solid var(--line); }
    .fields span { display: block; font-size: 11px; color: var(--label); }
    .fields b { font-weight: 400; letter-spacing: 1px; }
    input, select { width: 100%; border: 0; padding: 1px 0; margin: 0; background: transparent; color: inherit; font: inherit; }
    select { margin-left: -4px; width: calc(100% + 4px); }
    input:focus, select:focus { outline: none; }
    .fields > :focus-within { box-shadow: inset 0 0 0 2px var(--accent); border-radius: 7px; }
    option { background: var(--bg); color: var(--text); }
    .hint { color: var(--dim); font-size: 12px; }
    .error { color: var(--error); font-size: 12px; }
    .actions { display: flex; justify-content: flex-end; gap: 8px; }
    .actions button { border: 1px solid var(--line); border-radius: 7px; padding: 6px 14px; background: var(--raised); color: inherit; font: inherit; cursor: pointer; }
    .actions .primary { border-color: var(--accent); background: var(--accent); color: #fff; font-weight: 500; }
    .actions button:disabled { opacity: .55; cursor: default; }
    button:focus-visible { outline: 2px solid var(--accent); outline-offset: 1px; }
    @media (prefers-contrast: more) { .panel { border-color: currentColor; } }`;

  function make(tag, props = {}, ...children) {
    const el = document.createElement(tag);
    for (const [key, value] of Object.entries(props)) {
      if (key.startsWith("aria-") || key === "role" || key === "for") el.setAttribute(key, value);
      else el[key] = value;
    }
    el.append(...children.filter((child) => child != null));
    return el;
  }

  // Original drawings: [tag, attributes] on a 32-unit square.
  const LOCK_ICON = [
    ["rect", { width: 32, height: 32, rx: 8, fill: "#0572ec" }],
    ["path", { d: "M11 14.5V11a5 5 0 0 1 10 0v3.5", fill: "none", stroke: "#fff", "stroke-width": 2.6 }],
    ["rect", { x: 8, y: 14, width: 16, height: 12, rx: 3, fill: "#fff" }],
    ["path", { d: "M16 17.4a1.9 1.9 0 0 1 1 3.5V23h-2v-2.1a1.9 1.9 0 0 1 1-3.5z", fill: "#0364d3" }],
  ];
  const LOGIN_TILE = [
    ["rect", { width: 32, height: 32, rx: 8, fill: "#1a75eb" }],
    ["rect", { x: 5, y: 8, width: 21, height: 15, rx: 2.6, fill: "#fff" }],
    ["circle", { cx: 10.5, cy: 14.2, r: 2.7, fill: "#1a75eb" }],
    ["path", { d: "M15.5 12.5h7M15.5 16h5", stroke: "#b9c4d3", "stroke-width": 1.7, "stroke-linecap": "round" }],
    ["path", { d: "M20.6 20.2a3.1 3.1 0 1 1 2 2.9l-3.6 3.6h-2.2v-2.2z", fill: "#fcc72e" }],
    ["circle", { cx: 24.4, cy: 19.4, r: 0.9, fill: "#8a6400" }],
  ];
  function drawing(shapes, className = "") {
    const NS = "http://www.w3.org/2000/svg";
    const svg = document.createElementNS(NS, "svg");
    svg.setAttribute("viewBox", "0 0 32 32");
    svg.setAttribute("aria-hidden", "true");
    if (className) svg.setAttribute("class", className);
    for (const [tag, attributes] of shapes) {
      const shape = document.createElementNS(NS, tag);
      for (const [key, value] of Object.entries(attributes)) shape.setAttribute(key, value);
      svg.append(shape);
    }
    return svg;
  }

  // A picture from the app. Drawn on a canvas, since the page's own rules may
  // forbid images from other sources.
  function tile(base64) {
    if (!base64) return drawing(LOGIN_TILE, "tile");
    const canvas = make("canvas", { className: "tile", width: 56, height: 56 });
    const bytes = Uint8Array.from(atob(base64), (c) => c.charCodeAt(0));
    createImageBitmap(new Blob([bytes], { type: "image/png" }))
      .then((image) => canvas.getContext("2d").drawImage(image, 0, 0, 56, 56))
      .catch(() => canvas.replaceWith(drawing(LOGIN_TILE, "tile")));
    return canvas;
  }

  // Outside an open modal dialog nothing can be clicked, so our elements go inside.
  function modalAround(el) {
    for (; el; el = el.parentElement ?? el.getRootNode().host) if (el.matches("dialog:modal")) return el;
  }
  const topModal = () => [...document.querySelectorAll("dialog:modal")].at(-1);

  // An element of ours on the page. `near` is the field it belongs to.
  function overlay(near) {
    const host = document.createElement("div");
    const style = (properties) => {
      for (const [key, value] of Object.entries(properties)) host.style.setProperty(key, value, "important");
    };
    style({
      all: "initial", position: "fixed", inset: "auto", margin: "0", padding: "0", border: "0",
      background: "transparent", overflow: "visible", "z-index": "2147483647", display: "block",
    });
    const shadow = host.attachShadow({ mode: "closed" });
    const sheet = new CSSStyleSheet();
    sheet.replaceSync(CSS);
    shadow.adoptedStyleSheets = [sheet];

    const show = (parent) => { parent.append(host); host.showPopover(); };
    host.popover = "manual";
    const modal = modalAround(near) ?? topModal();
    show(modal ?? document.documentElement);
    // The save card has nothing to do with the dialog it had to go into.
    if (modal && !near) modal.addEventListener("close", () => { if (host.isConnected) show(topModal() ?? document.documentElement); }, { once: true });

    // Chrome and Edge can tell whether anything covers or alters the element.
    let clear;
    const shownAt = Date.now();
    let watcher;
    try {
      watcher = new IntersectionObserver((entries) => { clear = entries.at(-1).isVisible; },
        { threshold: [0, 0.5, 1], trackVisibility: true, delay: 100 });
      watcher.observe(host);
    } catch {} // others: the checks below only

    const intact = (x, y) => {
      // Taken out of the top layer, e.g. by moving it into another element.
      if (clear === false || !host.matches(":popover-open")) return false;
      // While it is there, the elements around it, like a dialog, don't affect it.
      for (const el of [host, document.documentElement]) {
        const css = getComputedStyle(el);
        if (css.opacity !== "1" || css.filter !== "none" || css.transform !== "none" || css.scale !== "none" || css.rotate !== "none"
          || css.translate !== "none" || css.clipPath !== "none" || css.maskImage !== "none" || css.mixBlendMode !== "normal"
          || css.visibility !== "visible" || (css.zoom && css.zoom !== "1")) return false;
      }
      return x === undefined || host.getRootNode().elementFromPoint(x, y) === host;
    };

    return {
      host, shadow, style,
      // Runs `action` for a genuine click or key press on something we show.
      on(el, action) {
        el.addEventListener("click", (event) => {
          event.preventDefault();
          event.stopPropagation();
          if (!event.isTrusted) return;
          this.run(action, ...(event.detail === 0 ? [] : [event.clientX, event.clientY])); // 0: pressed by key
        });
        return el;
      },
      run(action, x, y) {
        if (Date.now() - shownAt < CLICK_DELAY) return;
        if (intact(x, y)) return action();
        shadow.replaceChildren(make("div", { className: "panel" }, make("div", { className: "note", role: "alert",
          textContent: "Something on this page covers or changes this box, so it was turned off. Use the Passwards button in the toolbar instead." })));
        setTimeout(() => this.remove(), 6000);
      },
      remove() { watcher?.disconnect(); host.remove(); },
    };
  }

  // -------------------------------------------------------- icon in the field

  let field = null; // the focused sign-in field
  let icon = null;
  let menu = null;
  let selfFocus = false;
  let placing;

  const menuFor = (input) => {
    const form = formOf(input);
    if (form.codeFields.includes(input)) return { type: "code", form };
    if (input === form.newField || input === form.confirmField) return { type: "new", form };
    if (input === form.usernameField || input === form.currentField) return { type: "login", form };
    return null;
  };

  // The answer is kept for a few seconds, so moving between fields doesn't ask the
  // app again; not longer, or a lock would go unnoticed.
  let logins = null;
  function pageLogins() {
    if (!logins || Date.now() - logins.at > 5000) logins = { at: Date.now(), value: send("page-logins") };
    return logins.value;
  }

  const relevant = (type, matches = []) => (type === "code" ? matches.filter((m) => m.hasCode) : matches);

  // For the document and for each shadow tree the user works in: a form sent there,
  // or the focus moving inside, isn't reported outside of it.
  const watched = new WeakSet();
  function watch(root) {
    if (watched.has(root)) return;
    watched.add(root);
    root.addEventListener("submit", (event) => {
      if (event.isTrusted && event.target.tagName === "FORM") capture(event.target);
    }, true);
    root.addEventListener("focusin", (event) => {
      const input = event.composedPath()[0];
      if (input?.tagName !== "INPUT") return;
      isPassword(input);
      if (input === field || selfFocus) return;
      enter(input, false);
    }, true);
    root.addEventListener("focusout", () => {
      // Clicks in the menu don't take the focus, so this really is leaving.
      setTimeout(() => { if (field && field.getRootNode().activeElement !== field) leave(); }, 150);
    }, true);
  }
  watch(document);
  document.addEventListener("click", (event) => {
    const input = event.composedPath()[0];
    if (!event.isTrusted || input?.tagName !== "INPUT") return;
    if (input !== field) enter(input, false); // it had the focus before we could notice
    else if (!menu) openMenu({ auto: true });
  }, true);

  async function enter(input, open) {
    leave();
    const kind = menuFor(input);
    if (!kind || input.readOnly) return;
    const since = Date.now() - 800;
    field = input;
    const state = await pageLogins();
    if (field !== input) return;
    if (!state.paired || state.hidden) { field = null; return; }
    if (kind.type === "new" && !state.locked && state.version < 2) { field = null; return; }
    // Fields that only look like a username (a newsletter form) stay untouched
    // unless there is something to fill.
    if (!state.locked && kind.form.kind === "username" && !state.matches?.length) { field = null; return; }
    showIcon();
    if (open || lastAction > since) await openMenu({ auto: !open }); // clicked just before or meanwhile
  }

  // When the user last clicked or tabbed, to tell that from a page focusing a field
  // by itself.
  let lastAction = 0;
  const noteAction = (event) => {
    for (const target of event.composedPath()) if (target instanceof ShadowRoot) watch(target);
    if (event.isTrusted && (event.type === "pointerdown" || event.key === "Tab")) lastAction = Date.now();
  };
  document.addEventListener("pointerdown", noteAction, true);
  document.addEventListener("keydown", noteAction, true);

  function leave() {
    closeMenu();
    icon?.remove();
    clearInterval(placing);
    icon = field = null;
  }

  function showIcon() {
    icon = overlay(field);
    const button = make("button", { className: "icon", type: "button", tabIndex: -1, title: "Passwards", "aria-label": "Passwards" }, drawing(LOCK_ICON));
    button.addEventListener("mousedown", (event) => event.preventDefault()); // keep the focus in the field
    icon.on(button, () => (menu ? closeMenu() : openMenu({})));
    icon.shadow.append(button);
    place();
    placing = setInterval(place, 400); // the page may move the field at any time
  }

  function place() {
    if (!field || !icon) return;
    const box = field.getBoundingClientRect();
    if (!field.isConnected || !visible(field)) return leave();
    const size = Math.min(20, box.height - 6);
    // Step aside for the page's own button in the field, such as show-password.
    let right = 8;
    const root = field.getRootNode();
    const top = root.elementsFromPoint(box.right - right - size / 2, box.top + box.height / 2).find((el) => el !== icon.host);
    if (top && top !== field && !top.contains(field) && box.width > 160) right += 30;
    icon.style({ left: `${box.right - right - size}px`, top: `${box.top + (box.height - size) / 2}px`, width: `${size}px`, height: `${size}px`,
      display: box.width < 60 ? "none" : "block" }); // no room in a box for one digit
    if (menu) {
      const width = Math.max(260, Math.min(box.width, 380));
      const height = menu.host.offsetHeight;
      const below = box.bottom + 4 + height <= innerHeight || box.top < height;
      menu.style({
        width: `${width}px`,
        left: `${Math.max(4, Math.min(box.left, innerWidth - width - 4))}px`,
        top: `${below ? box.bottom + 4 : box.top - height - 4}px`,
      });
    }
  }
  addEventListener("scroll", place, { capture: true, passive: true });
  addEventListener("resize", place, { passive: true });

  // -------------------------------------------------------------- field menu

  let rows = [];
  let selected = -1;
  let say = () => {}; // for screen readers: the focus stays in the page's field

  function closeMenu() {
    menu?.remove();
    menu = null;
    rows = [];
    selected = -1;
  }

  // `auto`: nobody asked for the menu itself, so only show it if it has something.
  async function openMenu({ auto = false }) {
    const input = field;
    const kind = input && menuFor(input);
    if (!kind) return;
    const state = await pageLogins();
    if (field !== input || !icon) return;
    const matches = relevant(kind.type, state.matches);
    if (auto && (state.locked || state.error || input.value || (kind.type !== "new" && !matches.length))) return;
    closeMenu();
    menu = overlay(input);
    const list = make("div", { className: "rows", role: "listbox", "aria-label": "Passwards" });
    const live = make("div", { className: "live", "aria-live": "polite" });
    const panel = make("div", { className: "panel" }, list, footer(), live);
    panel.addEventListener("mousedown", (event) => event.preventDefault());
    menu.shadow.append(panel);
    say = (text) => { live.textContent = text; };

    if (state.error) {
      list.replaceWith(make("div", { className: "note", textContent: state.error }));
    } else if (state.locked) {
      addRow(list, { icon: drawing(LOCK_ICON, "tile"), title: "Passwards is locked", sub: state.version >= 2 ? "Unlock to fill" : "Unlock the app, then try again" },
        async () => { closeMenu(); logins = null; if (state.version >= 2) await send("unlock"); });
    } else if (kind.type === "new" && state.version >= 2) {
      await addSuggestion(list, input, kind.form);
    } else {
      for (const match of matches) {
        addRow(list, { icon: tile(state.icons?.[match.itemID]), title: match.title || "Untitled", sub: match.username || (kind.type === "code" ? "One-time password" : "No username") },
          () => pick(kind, match, list));
      }
      if (!matches.length) {
        list.replaceWith(make("div", { className: "note", textContent: kind.type === "code"
          ? "No one-time password is saved for this site." : `No login is saved for ${location.hostname}.` }));
      }
    }
    if (!menu) return;
    say(rows.length ? `Passwards: ${rows.length} ${rows.length === 1 ? "suggestion" : "suggestions"}. Press the Down Arrow to choose.` : "");
    place();
  }

  function footer() {
    const hide = make("button", { className: "link", type: "button", tabIndex: -1, textContent: "Hide on this site",
      title: "Turn Passwards back on for this site from its toolbar button" });
    menu.on(hide, async () => { leave(); logins = null; await send("hide-site"); });
    return make("div", { className: "foot" }, make("span", { textContent: "Passwards" }), hide);
  }

  function addRow(list, { icon: picture, title, sub, subClass = "sub" }, action) {
    const row = make("button", { className: "row", type: "button", tabIndex: -1, role: "option", "aria-selected": "false" },
      picture, make("div", { className: "names" },
        make("div", { className: "title", textContent: title }), make("div", { className: subClass, textContent: sub })));
    menu.on(row, action);
    row.addEventListener("mousemove", () => select(rows.findIndex((r) => r.row === row)));
    rows.push({ row, action });
    list.append(row);
    return row;
  }

  function select(index) {
    selected = index;
    rows.forEach(({ row }, i) => {
      row.classList.toggle("on", i === index);
      row.setAttribute("aria-selected", String(i === index));
    });
    rows[index]?.row.scrollIntoView({ block: "nearest" });
  }

  function selectByKey(index) {
    select(index);
    say(`${[...rows[index].row.querySelectorAll(".title, .sub")].map((el) => el.textContent).join(", ")}. ${index + 1} of ${rows.length}`);
  }

  async function addSuggestion(list, input, form) {
    const limit = [form.newField, form.confirmField].map((el) => el?.maxLength).filter((n) => n > 0);
    const suggest = () => send("suggest-password", { maxLength: limit.length ? Math.min(...limit) : undefined });
    const mine = menu;
    let { password, error } = await suggest();
    if (menu !== mine) return;
    if (!password) {
      list.replaceWith(make("div", { className: "note", textContent: error ? `No suggestion: ${error}.` : "Passwards is locked." }));
      return;
    }
    const row = addRow(list, { icon: drawing(LOCK_ICON, "tile"), title: "Use a strong password", sub: password, subClass: "sub password" },
      () => { closeMenu(); fillNewPassword(password, formOf(input)); send("used-password", { password }); });
    addRow(list, { icon: null, title: "Suggest another", sub: "" }, async () => {
      const next = await suggest();
      if (menu !== mine || !next.password) return;
      password = next.password;
      row.querySelector(".password").textContent = password;
      place();
    });
  }

  // The names came without a question; the password (or code) needs the user's OK in
  // the app each time.
  async function pick({ type, form }, match, list) {
    const input = field;
    if (type === "login" && form.kind === "username") {
      // Step one of two: only the name, which is already here.
      closeMenu();
      setValue(form.usernameField, match.username);
      logins = null; // step two asks again, with this login first
      await send("picked-login", { itemID: match.itemID });
      return;
    }
    list.replaceWith(make("div", { className: "note", textContent: "Approve in Passwards to fill…" }));
    rows = [];
    place();
    const mine = menu;
    const result = await send(type === "code" ? "fill-item-code" : "fill-item", { itemID: match.itemID });
    if (result.error) {
      if (menu !== mine) return;
      menu.shadow.querySelector(".note").textContent = `Not filled: ${result.error}.`;
      setTimeout(() => { if (menu === mine) closeMenu(); }, 2500);
      return;
    }
    if (menu === mine) closeMenu();
    const now = input.isConnected ? formOf(input) : null;
    const outcome = type === "code"
      ? fillCode(result.code, now?.codeFields.length ? now.codeFields : undefined)
      : fillLogin(result, now?.currentField ? { username: now.usernameField, password: now.currentField } : undefined);
    if (outcome.filled) refocus(input);
    else if (type === "login") send("not-filled", { itemID: match.itemID });
  }

  // Touch ID takes the focus away; put it back so Return signs in.
  function refocus(input) {
    if (!input.isConnected) return;
    selfFocus = true;
    input.focus();
    selfFocus = false;
  }

  addEventListener("keydown", (event) => {
    if (!event.isTrusted || !field || event.composedPath()[0] !== field || event.isComposing) return;
    const handled = () => { event.preventDefault(); event.stopImmediatePropagation(); };
    if (!menu) {
      if (event.key === "ArrowDown" && icon && !event.metaKey && !event.altKey && !event.shiftKey) { handled(); openMenu({}); }
      return;
    }
    if (event.key === "Escape") { handled(); closeMenu(); }
    else if (event.key === "ArrowDown" && rows.length) { handled(); selectByKey((selected + 1) % rows.length); }
    else if (event.key === "ArrowUp" && rows.length) { handled(); selectByKey((selected + rows.length - 1 + (selected < 0)) % rows.length); }
    else if (event.key === "Enter" && selected >= 0) { handled(); menu.run(rows[selected].action); }
    else if (event.key === "Enter" || event.key.length === 1) closeMenu(); // typing by hand
  }, true);

  // The keyboard shortcut: fill if there is just one choice, else show the choices.
  // Returns whether there was anything to show.
  async function shortcutFill() {
    logins = null;
    const active = document.activeElement;
    let input = active?.tagName === "INPUT" && menuFor(active) ? active : null;
    if (!input) {
      const form = allForms().find((f) => ["login", "username", "code", "signup", "change"].includes(f.kind));
      input = form?.usernameField ?? form?.currentField ?? form?.codeFields[0] ?? form?.newField;
    }
    if (!input) return false;
    selfFocus = true;
    input.focus();
    selfFocus = false;
    leave();
    await enter(input, true);
    const kind = menu && menuFor(input);
    if (!kind || kind.type === "new") return !!menu;
    const state = await pageLogins();
    const matches = relevant(kind.type, state.matches);
    if (menu && !state.locked && matches.length === 1) pick(kind, matches[0], menu.shadow.querySelector(".rows"));
    return true;
  }

  // -------------------------------------------------------------- save dialog

  let card = null;
  function showSaveCard(offer) {
    card?.remove();
    const box = overlay();
    card = box;
    box.style({ top: "16px", right: "16px", width: "320px" });
    let mode = offer.mode;
    const done = (tell) => { box.remove(); if (card === box) card = null; if (tell) send("dismiss-offer"); };

    const title = make("input", { type: "text", value: offer.title, maxLength: 200, autocomplete: "off", spellcheck: false });
    const username = make("input", { type: "text", value: offer.username, maxLength: 200, autocomplete: "off", spellcheck: false });
    const vault = make("select", {}, ...offer.vaults.map((v) => make("option", { value: v.id, textContent: v.name })));
    const names = loginNames(offer.candidates, offer.vaults);
    const target = make("select", {}, ...offer.candidates.map((c, i) => make("option", { value: c.itemID, textContent: names[i] })));
    // Several logins and no telling which one was changed: the user has to say.
    if (!offer.itemID) target.prepend(make("option", { value: "", textContent: "Choose a login…", disabled: true }));
    target.value = offer.itemID ?? "";
    target.addEventListener("change", () => { save.disabled = false; });
    const labeled = (name, control) => make("label", {}, make("span", { textContent: name }), control);
    const dots = () => make("div", {}, make("span", { textContent: "password" }),
      make("b", { textContent: "•".repeat(Math.min(offer.passwordLength, 24)), "aria-label": "hidden" }));

    const heading = make("span", { role: "status" });
    const fields = make("div", { className: "fields" });
    const hint = make("div", { className: "hint" });
    const error = make("div", { className: "error", role: "alert", hidden: true });
    const save = make("button", { type: "button", className: "primary" });
    const later = make("button", { type: "button", textContent: "Not now" });
    const modes = { new: "New login", update: "Update existing" };
    const choices = Object.entries(modes).map(([value, name]) =>
      box.on(make("button", { type: "button", role: "radio", textContent: name }), () => { mode = value; render(); }));
    const chooser = offer.canChoose && offer.candidates.length
      ? make("div", { className: "switch", role: "radiogroup", "aria-label": "How to save" }, ...choices) : null;

    function render() {
      heading.textContent = mode === "new" ? "Save login" : "Update login";
      save.textContent = mode === "new" ? "Save" : "Update";
      save.disabled = mode === "update" && offer.canChoose && !target.value;
      choices.forEach((button, i) => button.setAttribute("aria-checked", String(Object.keys(modes)[i] === mode)));
      fields.replaceChildren(...(mode === "new"
        ? [labeled("title", title), labeled("username", username), dots(), offer.vaults.length > 1 ? labeled("vault", vault) : null]
        : [labeled("login", target), dots()]).filter(Boolean));
      hint.textContent = mode === "new" ? `For ${offer.site}`
        : `Replaces the saved password for ${offer.site}. The old one stays in the login’s history.`;
    }
    render();

    async function submit() {
      if (save.disabled) return;
      save.disabled = true;
      const result = await send("save-login", {
        mode, itemID: target.value, title: title.value.trim(), username: username.value.trim(), vaultID: vault.value || undefined,
      });
      if (!result.ok) {
        save.disabled = false;
        error.textContent = result.error ?? "Couldn’t save. Try again.";
        error.hidden = false;
        return;
      }
      logins = null;
      heading.textContent = mode === "new" ? "Saved in Passwards" : "Updated in Passwards";
      panel.querySelector(".body").remove();
      setTimeout(() => done(false), 1800);
    }
    box.on(save, submit);
    box.on(later, () => done(true));
    const close = box.on(make("button", { type: "button", className: "close", textContent: "✕", "aria-label": "Close" }), () => done(true));

    const panel = make("div", { className: "panel card", role: "dialog", "aria-label": "Save to Passwards" },
      make("header", {}, drawing(LOCK_ICON), heading, close),
      make("div", { className: "body" }, chooser, fields, hint, error, make("div", { className: "actions" }, later, save)));
    // What is typed here is none of the page's business.
    for (const type of ["keydown", "keypress", "keyup", "input", "change", "beforeinput", "paste", "copy", "cut"]) {
      panel.addEventListener(type, (event) => {
        event.stopPropagation();
        if (type !== "keydown" || !event.isTrusted) return;
        if (event.key === "Escape") done(true);
        if (event.key === "Enter" && event.target.tagName === "INPUT") box.run(submit);
      });
    }
    box.shadow.append(panel);

    // Goes away by itself unless the user is busy with it.
    let touched = false;
    panel.addEventListener("pointerdown", () => { touched = true; });
    panel.addEventListener("focusin", () => { touched = true; });
    setTimeout(() => { if (!touched) done(false); }, 45_000);
  }

  // ------------------------------------------------------------------- start

  // A page the browser prepares in advance isn't in the tab yet.
  if (document.prerendering) document.addEventListener("prerenderingchange", checkPendingFill, { once: true });
  else checkPendingFill();
  addEventListener("pageshow", (event) => { if (event.persisted) send("page-shown"); });
  // A sign-in on the page before this one. Give a sign-in form time to appear: if
  // it does, the attempt failed and there is nothing worth saving.
  setTimeout(offerToSave, 900);
  const focused = document.activeElement;
  if (focused?.tagName === "INPUT") enter(focused, false);
})();
