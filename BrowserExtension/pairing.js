// Pairing runs in a full tab (not the popup) because the popup is killed the
// moment Passwards takes focus to show its approval alert.

const steps = {
  start: document.getElementById("step-start"),
  code: document.getElementById("step-code"),
  done: document.getElementById("step-done"),
  error: document.getElementById("step-error"),
};

function show(name) {
  for (const [key, el] of Object.entries(steps)) el.hidden = key !== name;
  document.getElementById("heading").textContent = name === "done" ? "Connected" : "Connect to Passwards";
}

chrome.runtime.onMessage.addListener((message) => {
  if (message.event === "pairing-code") {
    document.getElementById("code").textContent = message.code;
  }
});

async function start() {
  document.getElementById("code").textContent = "······";
  show("code");
  const result = await chrome.runtime.sendMessage({ cmd: "pair" });
  if (result?.ok) {
    show("done");
  } else {
    document.getElementById("error-text").textContent =
      `Not connected: ${result?.error ?? "no answer from Passwards"}.`;
    show("error");
  }
}

document.getElementById("start").addEventListener("click", start);
document.getElementById("retry").addEventListener("click", start);

// If we're already paired (e.g. tab reopened), skip straight to done.
chrome.runtime.sendMessage({ cmd: "state" }).then((state) => {
  if (state?.paired) show("done");
});
