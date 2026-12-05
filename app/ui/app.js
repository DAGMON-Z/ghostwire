// Ghostwire UI. All work happens in the Rust side; this only shows it.
const invoke = (cmd, args) => window.__TAURI__.core.invoke(cmd, args);
const $ = (id) => document.getElementById(id);

const ROUTES = { hysteria2: "Fast route (Hysteria2)", reality: "Stealth route (Reality)" };
const HELP = {
  auto: "Picks the quickest working route and switches by itself if one gets blocked.",
  hysteria2: "Fastest, built for bad and lossy networks.",
  reality: "Looks like a normal visit to a big website. Use it where UDP is blocked.",
};

let info = null;
let state = "off";
let busy = false;

const mbps = (bytesPerSec) => (bytesPerSec * 8 / 1e6).toFixed(bytesPerSec * 8 / 1e6 < 10 ? 1 : 0);
const size = (b) => b > 1e9 ? (b / 1e9).toFixed(2) + " GB" : b > 1e6 ? (b / 1e6).toFixed(1) + " MB" : Math.round(b / 1e3) + " KB";
const clock = (s) => [Math.floor(s / 3600), Math.floor(s / 60) % 60, s % 60]
  .map((n, i) => (i ? String(n).padStart(2, "0") : n)).join(":");

async function start() {
  info = await invoke("get_info");
  if (info.has_key) showHome();
  else if (info.auto) autoSetup();
  else showSetup();
}

function show(id) {
  for (const s of ["welcome", "setup", "home"]) $(s).hidden = s !== id;
}

// Like any normal VPN: open the app and it's ready. The app quietly gets its own
// access (no sign-up, no sign-in); a key can still be pasted instead.
async function autoSetup() {
  show("welcome");
  try {
    await invoke("auto_setup");
    info = await invoke("get_info");
    showHome();
  } catch (err) {
    showSetup(`Couldn't get access automatically: ${err}`);
  }
}

function showSetup(message = "") {
  show("setup");
  $("setup-error").textContent = message;
  $("retry-auto").hidden = !info.auto;
  $("key").focus();
}

$("retry-auto").addEventListener("click", autoSetup);

function showHome() {
  show("home");
  $("server").textContent = `Server ${info.server}`;
  paintMode(info.mode);
  tick();
}

// ---- setup -------------------------------------------------------------------
$("keyfile").addEventListener("change", async (e) => {
  const file = e.target.files[0];
  if (file) $("key").value = (await file.text()).trim();
});

$("save-key").addEventListener("click", async () => {
  $("setup-error").textContent = "";
  try {
    await invoke("import_key", { text: $("key").value });
    $("key").value = "";
    info = await invoke("get_info");
    showHome();
  } catch (err) {
    $("setup-error").textContent = err;
  }
});

// ---- main screen -------------------------------------------------------------
$("power").addEventListener("click", async () => {
  if (busy) return;
  busy = true;
  $("error").textContent = "";
  try {
    if (state === "off" || state === "error") {
      paint({ state: "connecting" });
      await invoke("connect");
    } else {
      await invoke("disconnect");
    }
  } catch (err) {
    $("error").textContent = err;
  }
  busy = false;
  tick();
});

document.querySelectorAll(".seg button").forEach((b) =>
  b.addEventListener("click", async () => {
    paintMode(b.dataset.mode);
    try { await invoke("set_mode", { mode: b.dataset.mode }); }
    catch (err) { $("error").textContent = err; }
  }));

$("menu").addEventListener("click", (e) => { e.stopPropagation(); $("menu-panel").hidden = !$("menu-panel").hidden; });
document.addEventListener("click", () => { $("menu-panel").hidden = true; });
$("change-key").addEventListener("click", async () => {
  await invoke("forget_key");
  showSetup();
});
$("copy-key").addEventListener("click", async () => {
  const text = await invoke("get_key");
  try { await navigator.clipboard.writeText(text); } catch { /* clipboard blocked */ }
});

function paintMode(mode) {
  document.querySelectorAll(".seg button").forEach((b) =>
    b.setAttribute("aria-checked", String(b.dataset.mode === mode)));
  $("mode-help").textContent = HELP[mode] || "";
}

function paint(s) {
  state = s.state;
  document.querySelector(".hero").dataset.state = s.state;
  const label = { off: "Not protected", connecting: "Connecting…", on: "Protected", error: "Not protected" };
  $("state-label").textContent = label[s.state];
  $("power").setAttribute("aria-label", s.state === "off" || s.state === "error" ? "Connect" : "Disconnect");
  if (s.state === "on") {
    $("state-sub").textContent = `${ROUTES[s.route] || s.route} · ${clock(s.seconds)}`;
  } else if (s.state === "connecting") {
    $("state-sub").textContent = "Finding the best route…";
  } else {
    $("state-sub").textContent = "Tap to connect";
  }
  const live = s.state === "on";
  $("down").textContent = live ? mbps(s.down) : "–";
  $("up").textContent = live ? mbps(s.up) : "–";
  $("ping").textContent = live && s.ping ? s.ping : "–";
  $("usage").textContent = live ? `${size(s.total_down + s.total_up)} this session` : "";
  if (s.state === "error" && s.error) $("error").textContent = s.error;
}

async function tick() {
  if (!$("home").hidden && !busy) {
    try { paint(await invoke("status")); } catch { /* app closing */ }
  }
}
setInterval(tick, 1000);
start();
