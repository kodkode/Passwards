// Tests the browser extension for real: Chromium with a throwaway profile, the
// unpacked extension, and the running "Passwards Test" app. The user's own browsers
// and their settings are not touched, and no request leaves the Mac.
//   scripts/build-test-app.sh <out>
//   open -n "<out>/Passwards Test.app" --args -testReset YES -testSeed YES -testApproval allow
//   NODE_PATH=<folder with playwright> CHROMIUM=<browser binary> node scripts/test-browser-extension.cjs <out>
// Screenshots go to <out>/browser. The save card is in a closed shadow root, so its
// buttons are pressed by position.
const { chromium } = require("playwright");
const fs = require("fs"), path = require("path"), { execFileSync } = require("child_process");
const OUT = path.resolve(process.argv[2]), D = `${OUT}/drive`, SHOTS = `${OUT}/browser`;
const EXT = path.resolve(__dirname, "../BrowserExtension");
const HOST = `${OUT}/Passwards Test.app/Contents/MacOS/Passwards`;
const EXE = process.env.CHROMIUM;
fs.mkdirSync(SHOTS, { recursive: true });
const drive = (...a) => { try { return execFileSync(D, a, { encoding: "utf8" }); } catch (e) { return `${e.stdout ?? ""}`; } };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
let bad = 0; const check = (name, ok, extra = "") => { if (!ok) bad++; console.log(ok ? "ok  " : "BAD ", name, ok ? "" : extra); };
const page1 = `<!doctype html><title>Login</title><form onsubmit="event.preventDefault();document.title='sent '+u.value+' '+p.value.length"><input id=u name=username autocomplete=username><input id=p type=password name=password autocomplete=current-password><button>Log in</button></form>`;
(async () => {
  const profile = fs.mkdtempSync(`${SHOTS}/profile-`);
  fs.mkdirSync(`${profile}/NativeMessagingHosts`, { recursive: true });
  const ctx = await chromium.launchPersistentContext(profile, { executablePath: EXE, headless: false, viewport: { width: 1100, height: 720 },
    args: [`--disable-extensions-except=${EXT}`, `--load-extension=${EXT}`, "--no-first-run"], ignoreDefaultArgs: ["--disable-extensions"] });
  try {
    await ctx.route(/example\.(com|org)|other-site\.test/, (r) => r.fulfill({ contentType: "text/html", body: r.request().url().includes("/welcome") ? "<!doctype html><title>Welcome</title><h1>Welcome</h1>" : r.request().url().startsWith("https://new.") ? page1.replace(/onsubmit="[^"]*"/, 'action="/welcome" method="post"') : page1 }));
    let sw = ctx.serviceWorkers()[0] ?? await ctx.waitForEvent("serviceworker", { timeout: 15000 });
    const extID = new URL(sw.url()).host; console.log("extension", extID);
    fs.writeFileSync(`${profile}/NativeMessagingHosts/com.michael.passwards.json`, JSON.stringify({ name: "com.michael.passwards", description: "test", path: HOST, type: "stdio", allowed_origins: [`chrome-extension://${extID}/`] }));
    const ext = await ctx.newPage(); await ext.goto(`chrome-extension://${extID}/pairing.html`);
    await ext.click("#start"); await sleep(2500);
    const shown = (await ext.textContent("#code")).replace(/\D/g, ""), tree = drive("tree");
    await ext.screenshot({ path: `${SHOTS}/pair.png` });
    check("pairing asks in the app", /Connect Browser Extension/.test(tree), shown);
    check("same code on both sides", shown.length === 6 && tree.replace(/\s/g, "").includes(shown), "code length " + shown.length);
    drive("press", "Connect"); await sleep(1200);
    check("paired", await ext.textContent("#heading") === "Connected", await ext.textContent("body"));
    const send = (m) => ext.evaluate((m) => chrome.runtime.sendMessage(m), m);
    await send({ cmd: "state" }); const all = await send({ cmd: "items" });
    const login = all.matches?.find((m) => m.title === "Sample Login"); check("logins listed", !!login, JSON.stringify(Object.keys(all)));
    const url = login.urls[0]; console.log("sample login site", url);
    await ext.setViewportSize({ width: 760, height: 560 }); await ext.goto(`chrome-extension://${extID}/popup.html`); await sleep(1500); await ext.screenshot({ path: `${SHOTS}/popup.png` });
    const web = await ctx.newPage(); await web.goto(url); await sleep(800); await web.click("#u"); await sleep(900); await web.screenshot({ path: `${SHOTS}/inline.png` });
    await web.keyboard.press("ArrowDown"); await web.keyboard.press("Enter"); await sleep(2000);
    check("inline fill", (await web.inputValue("#p")).length > 0 && (await web.inputValue("#u")) === login.username, `user ${(await web.inputValue("#u")).length}`);
    await web.screenshot({ path: `${SHOTS}/filled.png` });
    const other = await ctx.newPage(); await other.goto("https://other-site.test/"); await other.click("#u"); await sleep(900); await other.keyboard.press("ArrowDown"); await other.keyboard.press("Enter"); await sleep(900);
    check("another site gets nothing", !(await other.inputValue("#p")));
    const plain = await ctx.newPage(); await plain.goto(url.replace("https:", "http:")); await plain.click("#u"); await sleep(900); await plain.keyboard.press("ArrowDown"); await plain.keyboard.press("Enter"); await sleep(900);
    check("http page gets nothing", !(await plain.inputValue("#p")));
    const nw = await ctx.newPage(); await nw.goto("https://new.example.org/"); await nw.fill("#u", "new.person@example.org"); await nw.click("#p"); await nw.keyboard.type("Made-Up-For-Test-91"); await nw.click("button"); await sleep(1800); await nw.screenshot({ path: `${SHOTS}/save.png` });
    await nw.mouse.click(1038, 375); await sleep(1800); await nw.screenshot({ path: `${SHOTS}/saved.png` });
    const after = await send({ cmd: "items" }); check("saved from the page", !!after.matches?.some((m) => m.username === "new.person@example.org"));
    const again = await ctx.newPage(); await again.goto("https://new.example.org/"); await again.fill("#u", "new.person@example.org"); await again.click("#p"); await again.keyboard.type("Changed-For-Test-92"); await again.click("button"); await sleep(1800); await again.screenshot({ path: `${SHOTS}/update.png` }); await again.mouse.click(1031, 292); await sleep(1800); await again.screenshot({ path: `${SHOTS}/updated.png` });
    const third = await ctx.newPage(); await third.goto("https://new.example.org/"); await third.click("#u"); await sleep(900); await third.keyboard.press("ArrowDown"); await third.keyboard.press("Enter"); await sleep(1500); check("the changed password is filled", (await third.inputValue("#p")) === "Changed-For-Test-92", String((await third.inputValue("#p")).length));
    drive("menu", "Passwards Test", "Lock Passwards"); await sleep(1000);
    const locked = await send({ cmd: "items" }); check("nothing while locked", !!locked.locked && !locked.matches, JSON.stringify(locked).slice(0, 80));
    await ext.reload(); await sleep(1200); await ext.screenshot({ path: `${SHOTS}/locked.png` });
  } catch (e) { bad++; console.log("BAD ", e.message.slice(0, 600)); }
  await ctx.close(); fs.rmSync(profile, { recursive: true, force: true });
  console.log(bad ? `${bad} failed` : "All passed");
  process.exit(bad ? 1 : 0);
})();
