// Runs the extension's scripts without a browser. No packages needed:
//   node --test BrowserExtension/tests/*.test.js
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const EXTENSION = "chrome-extension://passwards/";
const { subtle } = crypto;
const bytes = (text) => new TextEncoder().encode(text);
const b64 = (data) => Buffer.from(data).toString("base64");
const unb64 = (text) => new Uint8Array(Buffer.from(text, "base64"));
const plain = (value) => (value === undefined ? undefined : JSON.parse(JSON.stringify(value)));

async function newKey() {
  const pair = await subtle.generateKey({ name: "X25519" }, true, ["deriveBits"]);
  return { pair, raw: new Uint8Array(await subtle.exportKey("raw", pair.publicKey)) };
}
async function shared(key, peer) {
  const other = await subtle.importKey("raw", peer, { name: "X25519" }, true, []);
  return new Uint8Array(await subtle.deriveBits({ name: "X25519", public: other }, key.pair.privateKey, 256));
}
async function hkdf(ikm, salt, info, length) {
  const key = await subtle.importKey("raw", ikm, "HKDF", false, ["deriveBits"]);
  return new Uint8Array(await subtle.deriveBits({ name: "HKDF", hash: "SHA-256", salt, info }, key, length * 8));
}

function frame(direction, seq) {
  const iv = Buffer.alloc(12);
  iv.writeUInt32BE(direction);
  iv.writeBigUInt64BE(BigInt(seq), 4);
  return { name: "AES-GCM", iv, additionalData: bytes(`2pw-enc-${direction}-${seq}`) };
}
async function openRequest(session, message) {
  if (message.seq !== session.seq) throw new Error("bad sequence");
  const key = await subtle.importKey("raw", session.receive, "AES-GCM", false, ["decrypt"]);
  return JSON.parse(new TextDecoder().decode(await subtle.decrypt(frame(1, message.seq), key, unb64(message.payload).slice(12))));
}
async function sealReply(session, reply) {
  const key = await subtle.importKey("raw", session.send, "AES-GCM", false, ["encrypt"]);
  const seq = session.seq++;
  const box = await subtle.encrypt(frame(2, seq), key, bytes(JSON.stringify(reply)));
  return { type: "enc", seq, payload: b64(Buffer.concat([frame(2, seq).iv, Buffer.from(box)])) };
}

// The Passwards side of the connection, with the app's real cryptography.
// `answer(method, request)` is what the app replies, or "drop" to break the connection.
function fakeApp(answer) {
  const app = { running: true, launches: 0, requests: [], hellos: [], pairings: new Map(), answer, swapKey: null, approves: true };
  app.connect = () => {
    let session, key, pending;
    return async (message) => {
      if (!app.running) { // what the native host does
        if (message.allowLaunch !== true) return { type: "error", message: "Passwards isn’t running." };
        app.running = true;
        app.launches += 1;
      }
      switch (message.type) {
        case "pair-request":
          key = await newKey();
          return { type: "pair-commit", commitment: b64(await subtle.digest("SHA-256", Buffer.concat([bytes("2pw-pairing-commit-v2"), key.raw]))) };
        case "pair-key": {
          app.hellos.push(message);
          if (app.swapKey) key = await newKey();
          const ext = unb64(message.publicKey);
          const secret = await hkdf(await shared(key, ext), bytes("2pw-browser-pairing-v1"), Buffer.concat([ext, key.raw]), 32);
          pending = [message.publicKey, secret];
          return { type: "pair-response", publicKey: b64(key.raw) };
        }
        case "pair-poll":
          if (!app.approves) return { type: "pair-rejected" };
          app.pairings.set(...pending);
          return { type: "pair-confirmed" };
        case "session-start": {
          app.hellos.push(message);
          const secret = app.pairings.get(message.publicKey);
          if (!secret) return { type: "error", message: "not paired" };
          const eph = await newKey();
          const ext = unb64(message.ephemeralKey);
          const keys = await hkdf(await shared(eph, ext), secret, Buffer.concat([bytes("2pw-browser-session-v1"), ext, eph.raw]), 64);
          session = { receive: keys.slice(0, 32), send: keys.slice(32), seq: 0 };
          return { type: "session-accept", ephemeralKey: b64(eph.raw) };
        }
        case "enc": {
          if (app.refuseNext) { app.refuseNext = false; return { type: "error", message: "no session" }; }
          const request = await openRequest(session, message);
          app.requests.push(request);
          const reply = await app.answer(request.method, request);
          if (reply === "drop") return null;
          return sealReply(session, { id: request.id, ...reply });
        }
      }
    };
  };
  return app;
}

// Loads one script. `modules` come back through its module.exports.
function load(file, globals = {}) {
  const module = { exports: {} };
  const context = vm.createContext({
    module, console, crypto, TextEncoder, TextDecoder, URL, btoa, atob, setTimeout, clearTimeout, ...globals,
  });
  vm.runInContext(fs.readFileSync(path.join(__dirname, "..", file), "utf8"), context, { filename: file });
  return { exports: module.exports, context, run: (code) => vm.runInContext(code, context) };
}

// background.js with `rpc` replaced by `answer(method, params)`, or, given an
// `app`, talking to it over a real encrypted connection.
function background({ answer, app, paired = true } = {}) {
  const store = paired ? { pairingSecret: "x", staticKeyPair: {} } : {};
  const fake = { tabReply: { filled: true }, calls: [], toTabs: [], opened: [], events: [], badge: "", store };
  let onMessage, onCommand;
  const chrome = {
    runtime: {
      getURL: (file) => EXTENSION + file,
      onMessage: { addListener: (f) => { onMessage = f; } },
      sendMessage: async (event) => { fake.events.push(plain(event)); },
      connectNative() {
        const answerTo = app.connect();
        const listeners = { message: new Set(), disconnect: new Set() };
        const event = (set) => ({ addListener: (f) => set.add(f), removeListener: (f) => set.delete(f) });
        return {
          onMessage: event(listeners.message), onDisconnect: event(listeners.disconnect), disconnect() {},
          async postMessage(message) {
            const reply = await answerTo(plain(message));
            for (const f of [...(reply ? listeners.message : listeners.disconnect)]) f(reply);
          },
        };
      },
    },
    storage: { local: {
      get: async (keys) => Object.fromEntries(keys.filter((k) => k in store).map((k) => [k, plain(store[k])])),
      set: async (values) => { Object.assign(store, plain(values)); },
      remove: async (keys) => { for (const key of keys) delete store[key]; },
    } },
    tabs: {
      sendMessage: async (id, message) => { fake.toTabs.push([id, plain(message)]); return fake.tabReply; },
      query: async () => [{ id: 1 }],
      create: async ({ url }) => { fake.opened.push(url); },
      onRemoved: { addListener: (f) => { fake.closeTab = f; } },
    },
    action: { setBadgeText: ({ text }) => { fake.badge = text; }, setBadgeBackgroundColor() {} },
    commands: { onCommand: { addListener: (f) => { onCommand = f; } } },
  };
  const script = load("background.js", { chrome, setTimeout: (f, ms) => setTimeout(f, ms).unref() });
  if (answer) {
    script.context.fakeRPC = async (method, params) => {
      fake.calls.push([method, plain(params ?? {})]);
      return answer(method, params ?? {}) ?? {};
    };
    script.run("rpc = fakeRPC");
  }
  fake.send = (cmd, extra, sender) => new Promise((resolve) => {
    if (!onMessage({ cmd, ...extra }, sender, (reply) => resolve(plain(reply)))) resolve(undefined);
  });
  fake.command = (name, tab) => onCommand(name, tab);
  fake.popup = (cmd, extra = {}) => fake.send(cmd, extra, { url: `${EXTENSION}popup.html` });
  fake.page = (url, cmd, extra = {}, tab = {}) =>
    fake.send(cmd, extra, { url, frameId: 0, tab: { id: 1, active: true, url: "https://already-the-next-page.com/", ...tab } });
  return Object.assign(fake, script);
}

module.exports = { load, background, fakeApp, plain, EXTENSION };
