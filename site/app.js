// Ghostwire download page. No trackers, no third-party scripts: only GitHub's public
// releases API (for download links) and your own access service (for phone setup).
"use strict";

const CFG = Object.assign(
  { access: "https://ghostwire-access.dagmon.workers.dev", repo: "DAGMON-Z/ghostwire" },
  window.GHOSTWIRE || {});
const $ = (id) => document.getElementById(id);
const store = {
  get(k) { try { return localStorage.getItem(k); } catch { return null; } },
  set(k, v) { try { localStorage.setItem(k, v); } catch { /* private mode */ } },
};

// ---- words that change with the device or the download state ----------------------------
const EN = {
  phone_title_here: "Set up this phone",
  copy: "Copy", copied: "Copied",
  dl_windows: "Download for Windows", dl_ubuntu: "Download for Ubuntu and Debian", dl_fedora: "Download for Fedora", dl_linux: "Download for Linux",
  setup_phone: "Set up this phone", setup_mac: "Set up this Mac", see_all: "See all devices",
  n_windows: "Windows 10 and 11, 64-bit", n_linux: "Or choose your distribution below", n_apple: "In beta on Apple devices",
  version: "Version", rel_building: "The first release is being built right now. Check back soon.",
  rel_github: "Downloads are on GitHub Releases.",
  checking: "Getting your connection ready...", opening: "Opening sing-box... If nothing happens, install sing-box first (step 1).",
  link_copied: "Copied. In sing-box: Profiles, New profile, Remote, then paste the link.",
  net_error: "Couldn't reach the Ghostwire service. Check your internet and try again.",
};
const t = (k) => EN[k] ?? k;

// ---- the wall and the wire ------------------------------------------------------------
(function drawWall() {
  const svg = $("wall");
  const NS = "http://www.w3.org/2000/svg";
  const el = (name, attrs) => {
    const e = document.createElementNS(NS, name);
    for (const [k, v] of Object.entries(attrs)) e.setAttribute(k, v);
    return e;
  };
  const defs = el("defs", {});
  const grad = el("linearGradient", { id: "wireGrad", x1: "0", x2: "1", y1: "0", y2: "0" });
  grad.append(el("stop", { offset: "0", "stop-color": "#7C93FF" }), el("stop", { offset: "1", "stop-color": "#3EDBC6" }));
  const glow = el("filter", { id: "glow", x: "-10%", y: "-50%", width: "120%", height: "200%" });
  glow.append(el("feGaussianBlur", { stdDeviation: "3", result: "b" }));
  const merge = el("feMerge", {});
  merge.append(el("feMergeNode", { in: "b" }), el("feMergeNode", { in: "SourceGraphic" }));
  glow.append(merge);
  defs.append(grad, glow);
  svg.append(defs);

  const W = 74, H = 26, G = 6;
  const hole = (x, row) => x > 700 && x < 860 && (row === 1 || row === 2);
  for (let row = 0; row < 4; row++) {
    const y = 4 + row * (H + G);
    for (let x = row % 2 ? -W / 2 : 0; x < 1200; x += W + G) {
      svg.append(el("rect", { class: hole(x, row) ? "gap" : "b", x, y, width: W, height: H, rx: 3 }));
    }
  }
  // The wire comes in low, rises, slips through the missing bricks and out the other side.
  const wire = el("path", {
    class: "wire draw",
    d: "M -20 122 C 180 122, 320 84, 520 80 S 700 66, 780 66 S 900 54, 1000 40 S 1140 18, 1230 18",
  });
  svg.append(wire);
  wire.style.setProperty("--len", Math.ceil(wire.getTotalLength()));
})();

// ---- which device is this? ------------------------------------------------------------
const ua = navigator.userAgent;
const plat = (navigator.userAgentData && navigator.userAgentData.platform) || navigator.platform || "";
const DEVICE =
  /android|CrOS/i.test(ua) ? "android" :
  /iPhone|iPad|iPod/.test(ua) || (/Mac/.test(plat) && navigator.maxTouchPoints > 1) ? "ios" :
  /Win/i.test(plat) || /Windows/.test(ua) ? "windows" :
  /Mac/i.test(plat) ? "mac" :
  /Linux|X11/i.test(plat + ua) ? "linux" : "other";
const DISTRO = /Ubuntu|Debian|Mint/i.test(ua) ? "deb" : /Fedora|Red Hat/i.test(ua) ? "rpm" : "";
const isPhone = DEVICE === "android" || DEVICE === "ios";
document.body.classList.toggle("is-phone", isPhone);
const row = { windows: "dev-windows", linux: "dev-linux", android: "dev-android", ios: "dev-apple", mac: "dev-apple" }[DEVICE];
if (row) $(row).classList.add("here");

let platform = DEVICE === "android" ? "android" : DEVICE === "ios" || DEVICE === "mac" ? "apple" : "both";
function paintStores() {
  document.querySelectorAll("[data-store]").forEach((a) => {
    a.hidden = platform !== "both" && a.dataset.store !== platform;
  });
}
document.querySelectorAll("[data-platform]").forEach((a) =>
  a.addEventListener("click", () => { platform = a.dataset.platform; paintStores(); }));
paintStores();

// ---- downloads from the latest GitHub release -----------------------------------------
const releasesPage = `https://github.com/${CFG.repo}/releases`;
let release = null;      // {version, assets: {suffix: url}} or {missing: true} or {error: true}
function assetUrl(suffix) {
  return release && release.assets ? release.assets[suffix] || releasesPage : releasesPage;
}
function paintRelease() {
  document.querySelectorAll("[data-asset]").forEach((a) => { a.href = assetUrl(a.dataset.asset); });
  const note = $("release");
  if (!release) note.textContent = "";
  else if (release.version) note.textContent = `${t("version")} ${release.version}`;
  else note.textContent = release.missing ? t("rel_building") : t("rel_github");
  paintPrimary();
}
fetch(`https://api.github.com/repos/${CFG.repo}/releases/latest`, { headers: { accept: "application/vnd.github+json" } })
  .then(async (r) => {
    if (r.status === 404) { release = { missing: true }; return; }
    if (!r.ok) throw new Error(r.status);
    const data = await r.json();
    const assets = {};
    for (const a of data.assets || []) {
      for (const suffix of ["setup.exe", ".deb", ".rpm", "linux-x86_64.tar.gz"]) {
        if (a.name.endsWith(suffix)) assets[suffix] = a.browser_download_url;
      }
    }
    release = { version: (data.tag_name || "").replace(/^v/, ""), assets };
  })
  .catch(() => { release = { error: true }; })
  .finally(paintRelease);

// ---- the big button: the right thing for this device ----------------------------------
function paintPrimary() {
  const a = $("primary"), label = $("primary-label"), note = $("primary-note");
  let text = t("see_all"), href = "#devices", sub = "";
  if (DEVICE === "windows") { text = t("dl_windows"); href = assetUrl("setup.exe"); sub = t("n_windows"); }
  else if (DEVICE === "linux" && DISTRO === "deb") { text = t("dl_ubuntu"); href = assetUrl(".deb"); sub = t("n_linux"); }
  else if (DEVICE === "linux" && DISTRO === "rpm") { text = t("dl_fedora"); href = assetUrl(".rpm"); sub = t("n_linux"); }
  else if (DEVICE === "linux") { text = t("dl_linux"); href = "#dev-linux"; sub = t("n_linux"); }
  else if (DEVICE === "android") { text = t("setup_phone"); href = "#phone"; }
  else if (DEVICE === "ios") { text = t("setup_phone"); href = "#phone"; sub = t("n_apple"); }
  else if (DEVICE === "mac") { text = t("setup_mac"); href = "#phone"; sub = t("n_apple"); }
  label.textContent = text;
  a.href = href;
  note.textContent = sub;
}
$("primary").addEventListener("click", () => {
  if (DEVICE === "linux" && !DISTRO) openLinuxCommand(true);
});

// ---- Linux: the any-distro command ----------------------------------------------------
function openLinuxCommand(open) {
  $("linux-cmd").hidden = !open;
  $("any-linux").setAttribute("aria-expanded", String(open));
}
$("any-linux").addEventListener("click", () => openLinuxCommand($("linux-cmd").hidden));
document.querySelectorAll("[data-copy]").forEach((b) =>
  b.addEventListener("click", async () => {
    try {
      await navigator.clipboard.writeText($(b.dataset.copy).textContent);
      b.textContent = t("copied");
      setTimeout(() => { b.textContent = t("copy"); }, 1600);
    } catch { /* clipboard blocked: the text is selectable */ }
  }));

// ---- phones and Macs: one-tap import into sing-box ------------------------------------
function deviceId() {
  let id = store.get("gw_device");
  if (!id || !/^[0-9a-f]{32}$/.test(id)) {
    const b = new Uint8Array(16);
    crypto.getRandomValues(b);
    id = [...b].map((x) => x.toString(16).padStart(2, "0")).join("");
    store.set("gw_device", id);
  }
  return id;
}
const profileUrl = () => `${CFG.access.replace(/\/$/, "")}/v1/profile/${deviceId()}.json`;

async function checkProfile() {
  // Gets (or re-gets) this device's own access before handing the link to sing-box,
  // so a full server or a network problem shows up here, in words, not as an app error.
  try {
    const r = await fetch(profileUrl(), { cache: "no-store" });
    if (r.ok) return null;
    const body = await r.json().catch(() => ({}));
    return body.error || t("net_error");
  } catch {
    return t("net_error");
  }
}

$("add").addEventListener("click", async (e) => {
  e.preventDefault();
  const status = $("add-status");
  status.textContent = t("checking");
  const problem = await checkProfile();
  if (problem) { status.textContent = problem; return; }
  status.textContent = t("opening");
  window.location.href = `sing-box://import-remote-profile?url=${encodeURIComponent(profileUrl())}#Ghostwire`;
});
$("copy-link").addEventListener("click", async () => {
  const status = $("add-status");
  const problem = await checkProfile();
  if (problem) { status.textContent = problem; return; }
  try { await navigator.clipboard.writeText(profileUrl()); status.textContent = t("link_copied"); }
  catch { status.textContent = profileUrl(); }
});

// ---- QR: opens this page on a phone, which then gets its own access --------------------
(function drawQR() {
  if (isPhone || typeof qrcode !== "function") return;
  const url = location.protocol.startsWith("http") ? `${location.origin}${location.pathname}#phone` : "https://github.com/" + CFG.repo;
  const qr = qrcode(0, "M");
  qr.addData(url);
  qr.make();
  const canvas = $("qr"), ctx = canvas.getContext("2d");
  const n = qr.getModuleCount(), cell = Math.floor(canvas.width / n), off = Math.floor((canvas.width - cell * n) / 2);
  ctx.fillStyle = "#fff"; ctx.fillRect(0, 0, canvas.width, canvas.height);
  ctx.fillStyle = "#0E1230";
  for (let r = 0; r < n; r++) for (let c = 0; c < n; c++) if (qr.isDark(r, c)) ctx.fillRect(off + c * cell, off + r * cell, cell, cell);
})();

if (isPhone) $("phone-title").textContent = t("phone_title_here");
paintPrimary();
