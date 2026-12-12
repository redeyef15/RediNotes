import { idb } from "./db.js";
import { FolderFS, LocalFS } from "./fs.js";
import { Store, shelfColors, folderSymbols, newID, looksHeic, heicToJpeg } from "./store.js";
import { Search, highlight } from "./search.js";
import { thumbnail, isPDF, isImage } from "./media.js";
import { autoSync, syncWith, readBundle, hasLocalChanges, SYNC_NAME } from "./sync.js";

// ================================================================ helpers

const $ = (sel, el = document) => el.querySelector(sel);
const esc = (s) => String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const view = $("#view");
const isTouch = matchMedia("(pointer: coarse)").matches;

const APP_VERSION = 16;
let fs, store, search;

// Show unexpected problems instead of silently doing nothing.
addEventListener("error", (e) => toast("Something went wrong: " + (e.message || "unknown error"), 6000));
addEventListener("unhandledrejection", (e) => toast("Something went wrong: " + (e.reason?.message || (typeof e.reason === "string" ? e.reason : "unknown error")), 6000));
let route = { name: "home" };
let mode = null;

function toast(text, ms = 2500) {
  const t = $("#toast");
  t.textContent = text;
  t.hidden = false;
  clearTimeout(toast.timer);
  toast.timer = setTimeout(() => (t.hidden = true), ms);
}

function folderIcon(color) {
  return `<svg viewBox="0 0 64 52" aria-hidden="true"><path d="M2 8a4 4 0 0 1 4-4h18l6 6h28a4 4 0 0 1 4 4v4H2z" fill="${color}" opacity=".75"/><rect x="2" y="14" width="60" height="36" rx="4" fill="${color}"/><rect x="8" y="20" width="22" height="3" rx="1.5" fill="#fff" opacity=".55"/></svg>`;
}

// ---------------------------------------------------------------- dialogs

function modal(html, setup) {
  return new Promise((resolve) => {
    const back = document.createElement("div");
    back.className = "modal-back";
    back.innerHTML = `<div class="modal" role="dialog">${html}</div>`;
    document.body.append(back);
    const done = (v) => { back.remove(); resolve(v); };
    back.addEventListener("click", (e) => { if (e.target === back) done(null); });
    back.addEventListener("keydown", (e) => { if (e.key === "Escape") done(null); });
    setup(back.firstElementChild, done);
  });
}

function ask(title, value = "", okLabel = "OK", placeholder = "") {
  return modal(
    `<h3>${esc(title)}</h3><input class="field" value="${esc(value)}" placeholder="${esc(placeholder)}"><div class="row"><button class="btn" data-x>Cancel</button><button class="btn primary" data-ok>${esc(okLabel)}</button></div>`,
    (m, done) => {
      const inp = $("input", m);
      setTimeout(() => { inp.focus(); inp.select(); }, 30);
      const ok = () => done(inp.value.trim() || null);
      $("[data-ok]", m).onclick = ok;
      $("[data-x]", m).onclick = () => done(null);
      inp.addEventListener("keydown", (e) => e.key === "Enter" && ok());
    });
}

function confirmBox(text, okLabel = "Delete") {
  return modal(
    `<p>${esc(text)}</p><div class="row"><button class="btn" data-x>Cancel</button><button class="btn danger" data-ok>${esc(okLabel)}</button></div>`,
    (m, done) => {
      $("[data-ok]", m).onclick = () => done(true);
      $("[data-x]", m).onclick = () => done(false);
    });
}

function menu(title, items) {
  return modal(
    `<h3>${esc(title)}</h3><div class="menu">${items.map((it, i) => `<button class="btn ${it.danger ? "danger" : ""}" data-i="${i}">${esc(it.label)}</button>`).join("")}</div><div class="row"><button class="btn" data-x>Cancel</button></div>`,
    (m, done) => {
      m.addEventListener("click", (e) => {
        const b = e.target.closest("[data-i]");
        if (b) { done(null); items[+b.dataset.i].action(); }
      });
      $("[data-x]", m).onclick = () => done(null);
    });
}

// ================================================================ starting up

async function boot() {
  $("#appver").textContent = `App version ${APP_VERSION}`;
  if ("serviceWorker" in navigator) navigator.serviceWorker.register("sw.js").catch(() => {});
  mode = await idb.get("kv", "mode");
  if (mode === "folder") {
    const handle = await idb.get("kv", "dirHandle");
    if (handle && (await handle.queryPermission({ mode: "readwrite" })) === "granted") return start(new FolderFS(handle));
    if (handle) return showReconnect(handle);
    mode = null;
  }
  if (mode === "local") return start(new LocalFS());
  if (window.showDirectoryPicker) return showSetup();
  await idb.put("kv", "local", "mode");
  mode = "local";
  start(new LocalFS());
}

function showSetup() {
  $("#app").classList.add("bare");
  view.innerHTML = `<div class="setup">
    <h2>Welcome to RediNotes</h2>
    <p>Pick your <b>RediNotes</b> folder (in your <b>Documents</b> folder). Everything you do here is saved straight into it, so iCloud keeps it synced.</p>
    <button class="btn primary big" id="pick">Choose RediNotes folder…</button>
    <p class="muted">Chrome will ask to let this site view and edit the folder. Choose <b>Allow on every visit</b> if it offers it.</p>
    <hr><p class="muted">On a device without that option? <a href="#" id="localmode">Keep notes in this browser and sync with the sync file</a>.</p>
  </div>`;
  $("#pick").onclick = pickFolder;
  $("#localmode").onclick = async (e) => {
    e.preventDefault();
    await idb.put("kv", "local", "mode");
    mode = "local";
    start(new LocalFS());
  };
}

async function pickFolder() {
  let handle;
  try {
    handle = await window.showDirectoryPicker({ id: "redinotes", mode: "readwrite", startIn: "documents" });
  } catch { return; }
  if (handle.name !== "RediNotes" && !(await askYes(`The folder you picked is called “${handle.name}”, not “RediNotes”. Use it anyway?`))) return;
  await idb.put("kv", handle, "dirHandle");
  await idb.put("kv", "folder", "mode");
  mode = "folder";
  start(new FolderFS(handle));
}
const askYes = (t) => confirmBox(t, "Use it");

function showReconnect(handle) {
  $("#app").classList.add("bare");
  view.innerHTML = `<div class="setup"><h2>RediNotes</h2><p>Chrome needs your OK to open the <b>${esc(handle.name)}</b> folder again.</p>
    <button class="btn primary big" id="again">Open my notes</button>
    <p class="muted"><a href="#" id="other">Choose a different folder</a></p></div>`;
  $("#again").onclick = async () => {
    if ((await handle.requestPermission({ mode: "readwrite" })) === "granted") start(new FolderFS(handle));
  };
  $("#other").onclick = (e) => { e.preventDefault(); pickFolder(); };
}

async function start(theFS) {
  fs = theFS;
  store = new Store(fs);
  search = new Search(store);
  search.onUpdate = () => route.name === "search" && runSearch();
  $("#app").classList.remove("bare");
  if (mode === "local" && navigator.storage?.persist) navigator.storage.persist().catch(() => {});
  await store.reload();
  setupSyncButton();
  go(route.name === "home" ? { name: "home" } : route);
  if (mode === "folder") macSync();
}

// ================================================================ navigation

function go(r) {
  if (route.name === "folder" && r.name !== "folder") flushPage();
  route = r;
  if (r.name !== "search") $("#search").value = "";
  renderNav();
  if (r.name === "home") renderHome();
  else if (r.name === "shelf") renderShelf(r.shelf);
  else if (r.name === "folder") renderFolder(r.shelf, r.folder, r.flash);
  else if (r.name === "search") runSearch();
  view.scrollTop = 0;
}

function renderNav() {
  const cur = route.shelf;
  $("#shelfnav").innerHTML =
    `<button class="navbtn ${route.name === "home" ? "on" : ""}" data-home>🏠 All shelves</button>` +
    store.shelves.map((s) => `<button class="navbtn ${cur === s.name && route.name !== "search" ? "on" : ""}" data-shelf="${esc(s.name)}"><span class="dot" style="background:${esc(s.color)}"></span>${esc(s.name)}</button>`).join("");
}

$("#shelfnav").addEventListener("click", (e) => {
  const b = e.target.closest("button");
  if (!b) return;
  if (b.dataset.home !== undefined) go({ name: "home" });
  else go({ name: "shelf", shelf: b.dataset.shelf });
});
$("#newshelf").onclick = newShelf;
$("#logo").onclick = () => store && go({ name: "home" });

async function refresh() {
  await store.reload();
  search.invalidate();
  changed();
  go(route);
}

// ================================================================ shelves

function folderTile(sh, f) {
  const icon = f.image
    ? `<img class="ficon" data-img="${esc(sh.name + "/" + f.name + "/.icon.png")}" alt="">`
    : f.symbol && folderSymbols[f.symbol] && f.symbol !== "folder.fill"
      ? `<div class="fsym" style="background:${esc(sh.color)}">${folderSymbols[f.symbol]}</div>`
      : folderIcon(sh.color);
  return `<div class="folder" data-shelf="${esc(sh.name)}" data-folder="${esc(f.name)}" tabindex="0" draggable="true">
    ${icon}<div class="nm">${esc(f.name)}</div><button class="more" data-fmenu title="Folder options">⋯</button></div>`;
}

function shelfBlock(sh) {
  return `<div class="shelf" data-shelf="${esc(sh.name)}">
    <h3><a data-open-shelf>${esc(sh.name)}</a><button class="more inline" data-smenu title="Shelf options">⋯</button></h3>
    <div class="books">${sh.folders.map((f) => folderTile(sh, f)).join("")}
      <div class="folder new" data-newfolder>${folderIcon("#b9b2a5")}<div class="nm">＋ New</div></div></div>
    <div class="plank" style="--c:${esc(sh.color)}"></div></div>`;
}

function renderHome() {
  if (!store.shelves.length) {
    view.innerHTML = mode === "local"
      ? `<div class="setup"><h2>Your notes aren't on this device yet</h2><p>Tap <b>Sync</b> at the top to bring them in from iCloud Drive. Or start fresh with a new shelf.</p>
         <button class="btn primary big" data-sync>Sync now</button> <button class="btn big" data-newshelf>＋ New shelf</button></div>`
      : `<div class="setup"><h2>No shelves yet</h2><p>Shelves hold folders. Make your first one.</p><button class="btn primary big" data-newshelf>＋ New shelf</button></div>`;
    return;
  }
  view.innerHTML = store.shelves.map(shelfBlock).join("") + `<button class="btn" data-newshelf>＋ New shelf</button>`;
  loadFolderImages();
}

function renderShelf(name) {
  const sh = store.shelf(name);
  if (!sh) return go({ name: "home" });
  view.innerHTML = `<div class="crumbs"><a data-home>All shelves</a> › ${esc(sh.name)}</div>` + shelfBlock(sh);
  loadFolderImages();
}

async function loadFolderImages() {
  for (const img of view.querySelectorAll("img[data-img]")) {
    const f = await fs.read(img.dataset.img);
    if (f) img.src = URL.createObjectURL(f);
  }
}

view.addEventListener("click", async (e) => {
  const t = e.target;
  if (t.closest("[data-home]")) return go({ name: "home" });
  if (t.closest("[data-sync]")) return $("#syncfile")?.click();
  if (t.closest("[data-newshelf]")) return newShelf();
  const shelfEl = t.closest(".shelf");
  if (!shelfEl) return;
  const shelf = shelfEl.dataset.shelf;
  if (t.closest("[data-open-shelf]")) return go({ name: "shelf", shelf });
  if (t.closest("[data-smenu]")) return shelfMenu(shelf);
  if (t.closest("[data-newfolder]")) return newFolder(shelf);
  const tile = t.closest(".folder[data-folder]");
  if (!tile) return;
  if (t.closest("[data-fmenu]")) return folderMenu(shelf, tile.dataset.folder);
  go({ name: "folder", shelf, folder: tile.dataset.folder });
});
view.addEventListener("keydown", (e) => {
  const tile = e.target.closest?.(".folder[data-folder]");
  if (tile && e.key === "Enter") go({ name: "folder", shelf: tile.dataset.shelf, folder: tile.dataset.folder });
});
view.addEventListener("contextmenu", (e) => {
  const tile = e.target.closest(".folder[data-folder]");
  if (tile) { e.preventDefault(); folderMenu(tile.dataset.shelf, tile.dataset.folder); }
});

async function newShelf() {
  const name = await ask("New shelf", "", "Add", "Shelf name");
  if (!name) return;
  const made = await store.addShelf(name);
  await store.reload();
  changed();
  go({ name: "shelf", shelf: made });
}

async function newFolder(shelf) {
  const name = await ask(`New folder on ${shelf}`, "", "Add", "Folder name");
  if (!name) return;
  await store.addFolder(shelf, name);
  await refresh();
}

function shelfMenu(shelf) {
  menu(shelf, [
    { label: "Rename shelf", action: async () => {
      const n = await ask("Rename shelf", shelf, "Rename");
      if (!n) return;
      const made = await store.renameShelf(shelf, n);
      if (route.shelf === shelf) route = { name: "shelf", shelf: made };
      await refresh();
    } },
    { label: "Change color", action: () => colorMenu(shelf) },
    { label: "Move up", action: async () => { await store.moveShelf(shelf, -1); await refresh(); } },
    { label: "Move down", action: async () => { await store.moveShelf(shelf, 1); await refresh(); } },
    { label: "Delete shelf…", danger: true, action: async () => {
      if (!(await confirmBox(`Delete the “${shelf}” shelf and every folder on it?${mode === "folder" ? " It goes to the _Deleted folder inside RediNotes." : ""}`))) return;
      await store.deleteShelf(shelf);
      route = { name: "home" };
      await refresh();
    } },
  ]);
}

function colorMenu(shelf) {
  menu("Shelf color", shelfColors.map(([label, hex]) => ({
    label: `● ${label}`,
    action: async () => { await store.setShelfColor(shelf, hex); await refresh(); },
  })));
}

function folderMenu(shelf, folder) {
  menu(folder, [
    { label: "Rename folder", action: async () => {
      const n = await ask("Rename folder", folder, "Rename");
      if (!n) return;
      await store.renameFolder(shelf, folder, n);
      await refresh();
    } },
    { label: "Move to another shelf…", action: () => moveMenu(shelf, folder) },
    { label: "Choose an icon", action: () => iconPicker(shelf, folder) },
    { label: "Use a picture…", action: () => pickFiles("image/*", false, async ([f]) => {
      try {
        toast("Setting the picture…", 20000);
        await store.setFolderImage(shelf, folder, f);
        await refresh();
        toast("Picture set ✓");
      } catch (err) {
        toast("That picture didn't work: " + err.message, 6000);
      }
    }) },
    { label: "Delete folder…", danger: true, action: async () => {
      if (!(await confirmBox(`Delete the “${folder}” folder and everything in it?${mode === "folder" ? " It goes to the _Deleted folder inside RediNotes." : ""}`))) return;
      await store.deleteFolder(shelf, folder);
      await refresh();
    } },
  ]);
}

function moveMenu(shelf, folder) {
  const others = store.shelves.filter((s) => s.name !== shelf);
  if (!others.length) return toast("Make another shelf first.");
  menu(`Move “${folder}” to…`, others.map((s) => ({ label: s.name, action: () => moveFolder(shelf, folder, s.name) })));
}

async function moveFolder(shelf, folder, toShelf, index) {
  if (shelf === toShelf) return;
  toast(`Moving “${folder}”…`, 10000);
  const name = await store.moveFolder(shelf, folder, toShelf, index);
  await refresh();
  toast(`Moved “${name}” to ${toShelf}.`);
}

// Drag a folder onto another shelf to move it there.
let dragFolder = null;
view.addEventListener("dragstart", (e) => {
  const tile = e.target.closest?.(".folder[data-folder]");
  if (!tile) return;
  dragFolder = { shelf: tile.dataset.shelf, folder: tile.dataset.folder };
  e.dataTransfer.effectAllowed = "move";
  e.dataTransfer.setData("text/x-redinotes-folder", tile.dataset.folder);
  tile.classList.add("dragging");
});
function clearDropMarks() {
  view.querySelectorAll(".shelf.droptarget").forEach((s) => s.classList.remove("droptarget"));
  view.querySelectorAll(".drop-before, .drop-after").forEach((t) => t.classList.remove("drop-before", "drop-after"));
}
view.addEventListener("dragend", (e) => {
  e.target.closest?.(".folder")?.classList.remove("dragging");
  clearDropMarks();
  dragFolder = null;
});
const shelfUnder = (e) => (dragFolder ? e.target.closest?.(".shelf") : null);

/** Where on the shelf a drop lands: the index among its folders, and the tile to mark. */
function dropSpot(sh, e) {
  const tiles = [...sh.querySelectorAll(".folder[data-folder]")];
  let best = null, bestD = Infinity;
  for (const [i, t] of tiles.entries()) {
    const r = t.getBoundingClientRect();
    const cy = r.top + r.height / 2;
    const d = Math.hypot(e.clientX - (r.left + r.width / 2), (e.clientY - cy) * 2);
    if (d < bestD) { bestD = d; best = { i, t, after: e.clientX > r.left + r.width / 2 }; }
  }
  if (!best) return { index: 0, tile: null };
  return { index: best.i + (best.after ? 1 : 0), tile: best.t, after: best.after };
}

view.addEventListener("dragover", (e) => {
  const sh = shelfUnder(e);
  if (!sh) return;
  e.preventDefault();
  e.dataTransfer.dropEffect = "move";
  clearDropMarks();
  if (sh.dataset.shelf !== dragFolder.shelf) sh.classList.add("droptarget");
  const spot = dropSpot(sh, e);
  if (spot.tile && spot.tile.dataset.folder !== dragFolder.folder) spot.tile.classList.add(spot.after ? "drop-after" : "drop-before");
});
view.addEventListener("drop", async (e) => {
  const sh = shelfUnder(e);
  if (!sh) return;
  e.preventDefault();
  const { shelf, folder } = dragFolder;
  dragFolder = null;
  const { index } = dropSpot(sh, e);
  clearDropMarks();
  const to = sh.dataset.shelf;
  if (to !== shelf) return moveFolder(shelf, folder, to, index);
  // Same shelf: put it in the new spot. Positions after the folder's old place shift left by one.
  const from = store.folderOrder(shelf).indexOf(folder);
  await store.placeFolder(shelf, folder, index > from ? index - 1 : index);
  await refresh();
});
// Dropping a folder on a shelf name in the sidebar works too.
$("#shelfnav").addEventListener("dragover", (e) => {
  const b = e.target.closest("[data-shelf]");
  if (dragFolder && b) { e.preventDefault(); e.dataTransfer.dropEffect = "move"; }
});
$("#shelfnav").addEventListener("drop", (e) => {
  const b = e.target.closest("[data-shelf]");
  if (!dragFolder || !b) return;
  e.preventDefault();
  const { shelf, folder } = dragFolder;
  dragFolder = null;
  moveFolder(shelf, folder, b.dataset.shelf);
});

function iconPicker(shelf, folder) {
  modal(`<h3>Icon for ${esc(folder)}</h3><div class="icons">${Object.entries(folderSymbols).map(([k, v]) => `<button data-s="${k}">${v}</button>`).join("")}</div><div class="row"><button class="btn" data-x>Cancel</button></div>`,
    (m, done) => {
      m.addEventListener("click", async (e) => {
        const b = e.target.closest("[data-s]");
        if (b) { done(null); await store.setFolderSymbol(shelf, folder, b.dataset.s); await refresh(); }
      });
      $("[data-x]", m).onclick = () => done(null);
    });
}

// The file picker. On the iPad, Safari can drop a picker that isn't on the page before the
// chosen file arrives, so it stays on the page (hidden) until a file comes back.
function pickFiles(accept, multiple, then) {
  document.querySelectorAll("input.picker").forEach((el) => el.remove());
  const inp = document.createElement("input");
  inp.type = "file";
  inp.className = "picker";
  inp.style.cssText = "position:fixed;left:-1000px;top:0;opacity:0;width:1px;height:1px";
  if (accept) inp.accept = accept;
  inp.multiple = multiple;
  let done = false;
  const got = () => {
    if (done || !inp.files?.length) return;
    done = true;
    then([...inp.files]); // the box stays on the page until the next pick, so the files stay readable
  };
  inp.addEventListener("change", got);
  inp.addEventListener("input", got);
  document.body.append(inp);
  inp.click();
}

// ================================================================ folder pages

let page = null;      // { shelf, folder, items }
let saveTimer = null;

function scheduleSave() {
  clearTimeout(saveTimer);
  saveTimer = setTimeout(flushPage, 500);
}
async function flushPage() {
  if (!saveTimer || !page) return;
  clearTimeout(saveTimer);
  saveTimer = null;
  const p = page;
  await store.savePage(p.shelf, p.folder, p);
  search.invalidate();
  changed();
}
addEventListener("pagehide", flushPage);

// Pick up a newer version of the app by itself, so an open window never runs old code.
async function checkForUpdate() {
  if (!navigator.onLine) return;
  try {
    const res = await fetch(`js/app.js?check=${Date.now()}`, { cache: "no-store" });
    const n = +((await res.text()).match(/const APP_VERSION = (\d+)/) || [])[1];
    if (!(n > APP_VERSION)) return;
    const a = document.activeElement;
    if (a && (a.isContentEditable || /INPUT|TEXTAREA/.test(a.tagName)) && !document.hidden) return; // don't interrupt typing
    await flushPage();
    location.reload();
  } catch {}
}
document.addEventListener("visibilitychange", () => !document.hidden && checkForUpdate());
addEventListener("focus", checkForUpdate);
setInterval(checkForUpdate, 5 * 60 * 1000);
document.addEventListener("visibilitychange", () => document.hidden && flushPage());

async function renderFolder(shelf, folder, flash) {
  const sh = store.shelf(shelf);
  if (!sh || !sh.folders.some((f) => f.name === folder)) return go({ name: "home" });
  const data = await store.loadPage(shelf, folder);
  page = { shelf, folder, items: data.items };
  view.innerHTML = `<div class="crumbs"><a data-home>All shelves</a> › <a data-goshelf>${esc(shelf)}</a> › <b>${esc(folder)}</b></div>
    <div class="tools">
      <button class="btn" data-add="text">📝 Text</button>
      <button class="btn" data-add="link">🔗 Link</button>
      <button class="btn" data-add="file">📎 File or photo</button>
      <button class="btn" data-paste>📋 Paste</button>
      <span class="hint">${isTouch ? "Tap empty space to type · Drag items by their top bar" : "Click anywhere to type · Paste or drop files and links · Drag by the top bar"}</span>
    </div>
    <div class="canvas" id="canvas"><div class="board" id="board"></div></div>`;
  $("[data-goshelf]", view).onclick = () => go({ name: "shelf", shelf });
  const board = $("#board");
  for (const it of page.items) board.append(itemEl(it));
  sizeBoard();
  if (flash) {
    const el = board.querySelector(`[data-id="${CSS.escape(flash)}"]`);
    if (el) {
      el.classList.add("flash");
      el.scrollIntoView({ block: "center", inline: "center" });
      setTimeout(() => el.classList.remove("flash"), 2500);
    }
  }
}

function sizeBoard() {
  const board = $("#board");
  if (!board) return;
  let w = 0, h = 0;
  for (const el of board.children) {
    w = Math.max(w, el.offsetLeft + el.offsetWidth);
    h = Math.max(h, el.offsetTop + el.offsetHeight);
  }
  board.style.width = Math.max(1600, w + 400) + "px";
  board.style.height = Math.max(1200, h + 600) + "px";
}

function itemEl(it) {
  const el = document.createElement("div");
  el.className = `card ${it.kind}`;
  el.dataset.id = it.id;
  place(el, it);
  const bar = `<div class="bar"><button class="im" title="Copy, move…">⋯</button><button class="x" title="Remove">✕</button></div>`;
  if (it.kind === "text") {
    el.innerHTML = `${bar}<div class="body"><div class="txt" contenteditable="plaintext-only" spellcheck="true"></div></div><div class="rs" title="Drag to resize"></div>`;
    $(".txt", el).textContent = it.text;
  } else if (it.kind === "link") {
    el.innerHTML = `${bar}<div class="body"><input class="ltitle" value="${esc(it.title)}" placeholder="Name"><a href="${esc(safeURL(it.text))}" target="_blank" rel="noopener">${esc(it.text)}</a></div><div class="rs"></div>`;
  } else {
    const name = it.fileName || "";
    el.innerHTML = `${bar}<div class="thumb" title="Open">${isPDF(name) || isImage(name) ? `<div class="loading">…</div>` : `<div class="ext">${esc(name.split(".").pop().toUpperCase().slice(0, 5))}</div>`}</div>
      <input class="fname" value="${esc(it.title || name.replace(/\.[^.]+$/, ""))}" title="Rename"><div class="rs corner"></div>`;
    loadThumb(el, it);
  }
  return el;
}

function place(el, it) {
  el.style.left = it.x + "px";
  el.style.top = it.y + "px";
  el.style.width = it.width + (it.kind === "file" ? 0 : 20) + "px";
  if (it.kind === "file") {
    const th = el.querySelector(".thumb");
    // Pictures keep their own shape; documents use a page shape.
    const ratio = +el.dataset.ratio || 1.3;
    if (th) th.style.height = Math.round(it.width * ratio) + "px";
  }
}

function safeURL(u) {
  return /^(https?|mailto|tel):/i.test(u) ? u : "https://" + u;
}

async function loadThumb(el, it) {
  const path = `${page.shelf}/${page.folder}/${it.fileName}`;
  const file = await fs.read(path);
  const th = $(".thumb", el);
  if (!file) { th.innerHTML = `<div class="ext">Missing</div>`; return; }
  const pic = await thumbnail(path, file);
  if (pic) {
    th.innerHTML = `<img alt="" src="${URL.createObjectURL(pic)}">`;
    if (isImage(it.fileName)) {
      const img = $("img", th);
      await img.decode().catch(() => {});
      if (img.naturalWidth) el.dataset.ratio = img.naturalHeight / img.naturalWidth;
    }
  }
  else if (th.querySelector(".loading")) th.innerHTML = `<div class="ext">${esc((it.fileName.split(".").pop() || "FILE").toUpperCase())}</div>`;
  place(el, it);
}

const itemOf = (el) => page.items.find((i) => i.id === el.dataset.id);

function boardPoint(e) {
  const r = $("#board").getBoundingClientRect();
  return { x: Math.max(0, e.clientX - r.left), y: Math.max(0, e.clientY - r.top) };
}

function addItem(it, focus) {
  page.items.push(it);
  const el = itemEl(it);
  $("#board").append(el);
  sizeBoard();
  scheduleSave();
  if (focus) $(".txt", el)?.focus();
  return el;
}

// New things go below everything already on the page, and the page scrolls to them.
function freeSpot() {
  const bottom = Math.max(0, ...[...$("#board").children].map((el) => el.offsetTop + el.offsetHeight));
  const spot = { x: 40, y: bottom ? bottom + 30 : 40 };
  const c = $("#canvas");
  c.scrollTo({ left: 0, top: Math.max(0, spot.y - 120), behavior: "smooth" });
  return spot;
}

async function addFiles(files, at) {
  let { x, y } = at || freeSpot();
  for (let f of files) {
    // iPhone/iPad photos are often HEIC, which most browsers can't show: save them as JPEG.
    if (await looksHeic(f).catch(() => false)) {
      try {
        const jpg = await heicToJpeg(f);
        const base = (f.name || "").replace(/\.[^.]*$/, "");
        f = new File([jpg], base ? base + ".jpg" : "", { type: "image/jpeg" });
      } catch {}
    }
    let name = f.name;
    if (!name || name === "image.png" || name === "image.jpeg") {
      const d = new Date();
      name = `Pasted picture ${d.toISOString().slice(0, 10)} at ${d.toTimeString().slice(0, 8).replace(/:/g, ".")}.${(f.type.split("/")[1] || "png").replace("jpeg", "jpg")}`;
    }
    const stored = await store.importFile(f, page.shelf, page.folder, name);
    addItem({ id: newID(), kind: "file", x, y, width: 160, text: "", title: stored.replace(/\.[^.]+$/, ""), fileName: stored });
    x += 180;
  }
}

function addLinkOrText(text, at) {
  const t = text.trim();
  const p = at || freeSpot();
  if (/^https?:\/\/\S+$/i.test(t)) {
    let host = t;
    try { host = new URL(t).hostname.replace(/^www\./, ""); } catch {}
    addItem({ id: newID(), kind: "link", x: p.x, y: p.y, width: 300, text: t, title: host });
  } else {
    addItem({ id: newID(), kind: "text", x: p.x, y: p.y, width: 320, text });
  }
}

// Clicks, typing and dragging on the page
view.addEventListener("click", async (e) => {
  if (!page || route.name !== "folder") return;
  const add = e.target.closest("[data-add]");
  if (add) {
    const k = add.dataset.add;
    if (k === "text") {
      const p = freeSpot();
      addItem({ id: newID(), kind: "text", x: p.x, y: p.y, width: 280, text: "" }, true);
    } else if (k === "link") {
      const u = await ask("Add a link", "", "Add", "https://…");
      if (u) addLinkOrText(/^\w+:/.test(u) ? u : "https://" + u);
    } else {
      pickFiles("", true, (files) => addFiles(files));
    }
    return;
  }
  if (e.target.closest("[data-paste]")) return pasteButton();
  const card = e.target.closest(".card");
  if (card) {
    if (e.target.closest(".x")) return removeItem(card);
    if (e.target.closest(".im")) return itemMenu(card);
    if (e.target.closest(".thumb")) return openFile(itemOf(card));
    return;
  }
  if (e.target.id === "board") {
    const p = boardPoint(e);
    addItem({ id: newID(), kind: "text", x: Math.max(0, p.x - 10), y: Math.max(0, p.y - 18), width: 280, text: "" }, true);
  }
});

view.addEventListener("input", (e) => {
  const card = e.target.closest?.(".card");
  if (!card || !page) return;
  const it = itemOf(card);
  if (e.target.classList.contains("txt")) it.text = e.target.innerText.replace(/\n$/, "");
  else if (e.target.classList.contains("ltitle")) it.title = e.target.value;
  else if (e.target.classList.contains("fname")) it.title = e.target.value;
  scheduleSave();
});

view.addEventListener("focusout", (e) => {
  const card = e.target.closest?.(".card.text");
  if (!card || !page) return;
  const it = itemOf(card);
  if (it && !it.text.trim()) {
    page.items = page.items.filter((i) => i !== it);
    card.remove();
    scheduleSave();
  }
});

view.addEventListener("pointerdown", (e) => {
  if (!page || route.name !== "folder") return;
  const bar = e.target.closest(".bar");
  const rs = e.target.closest(".rs");
  if ((!bar && !rs) || e.target.closest(".x, .im")) return;
  const card = e.target.closest(".card");
  const it = itemOf(card);
  e.preventDefault();
  const sx = e.clientX, sy = e.clientY, ox = it.x, oy = it.y, ow = it.width;
  card.classList.add("lifted");
  const move = (ev) => {
    if (bar) {
      it.x = Math.max(0, Math.round(ox + ev.clientX - sx));
      it.y = Math.max(0, Math.round(oy + ev.clientY - sy));
    } else {
      it.width = Math.min(900, Math.max(90, Math.round(ow + ev.clientX - sx)));
    }
    place(card, it);
  };
  const up = () => {
    removeEventListener("pointermove", move);
    removeEventListener("pointerup", up);
    removeEventListener("pointercancel", up);
    card.classList.remove("lifted");
    sizeBoard();
    scheduleSave();
  };
  addEventListener("pointermove", move);
  addEventListener("pointerup", up);
  addEventListener("pointercancel", up);
});

// ---------------------------------------------------------------- copy, paste and move items

let clip = null; // { item, shelf, folder, marker }

view.addEventListener("contextmenu", (e) => {
  const card = e.target.closest?.(".card");
  if (!card || route.name !== "folder") return;
  // Keep the normal menu when text is selected, so copying part of a note still works.
  if (e.target.closest("[contenteditable], input") && String(getSelection()).trim()) return;
  e.preventDefault();
  itemMenu(card);
});

function itemLabel(it) {
  if (it.kind === "file") return it.title || it.fileName;
  if (it.kind === "link") return it.title || it.text;
  return it.text.split("\n")[0].slice(0, 40) || "Text";
}

function itemMenu(card) {
  const it = itemOf(card);
  menu(itemLabel(it), [
    { label: "Copy", action: () => copyItem(it) },
    { label: "Duplicate", action: () => duplicateItem(it) },
    { label: "Move to another folder…", action: () => pickFolder2(`Move “${itemLabel(it)}” to…`, (sh, f) => sendItem(it, sh, f, true)) },
    { label: "Copy to another folder…", action: () => pickFolder2(`Copy “${itemLabel(it)}” to…`, (sh, f) => sendItem(it, sh, f, false)) },
    { label: "Remove…", danger: true, action: () => removeItem(card) },
  ]);
}

function copyItem(it) {
  const marker = `RediNotes item: ${itemLabel(it)}`;
  clip = { item: { ...it }, shelf: page.shelf, folder: page.folder, marker };
  navigator.clipboard?.writeText(marker).catch(() => {});
  const b = view.querySelector("[data-paste]");
  if (b) b.hidden = false;
  toast("Copied. Open any folder and tap Paste (or press ⌘V).");
}

/** Makes a copy of an item (and its file) in another folder's page, at the given spot. */
async function copyInto(it, fromShelf, fromFolder, toShelf, toFolder, spot, move) {
  const copy = { ...it, id: newID(), ...spot };
  if (it.kind === "file") {
    const from = `${fromShelf}/${fromFolder}/${it.fileName}`;
    if (move) {
      const dest = await store.uniquePath(`${toShelf}/${toFolder}`, it.fileName, true);
      await fs.rename(from, dest);
      copy.fileName = dest.split("/").pop();
    } else {
      const blob = await fs.read(from);
      if (!blob) throw new Error("That file isn't on this device yet.");
      copy.fileName = await store.importFile(blob, toShelf, toFolder, it.fileName);
    }
  }
  return copy;
}

async function pasteClip() {
  if (!clip || !page) return;
  try {
    const copy = await copyInto(clip.item, clip.shelf, clip.folder, page.shelf, page.folder, freeSpot(), false);
    addItem(copy);
  } catch (err) { toast(err.message); }
}

async function duplicateItem(it) {
  const copy = await copyInto(it, page.shelf, page.folder, page.shelf, page.folder, { x: it.x + 30, y: it.y + 30 }, false);
  addItem(copy);
}

async function sendItem(it, toShelf, toFolder, move) {
  if (toShelf === page.shelf && toFolder === page.folder) return move ? null : duplicateItem(it);
  await flushPage();
  try {
    const dest = await store.loadPage(toShelf, toFolder);
    const bottom = Math.max(0, ...dest.items.map((i) => i.y + (i.kind === "file" ? i.width * 1.3 + 40 : 80)));
    const copy = await copyInto(it, page.shelf, page.folder, toShelf, toFolder, { x: 40, y: dest.items.length ? bottom + 30 : 40 }, move);
    dest.items.push(copy);
    await store.savePage(toShelf, toFolder, dest);
    if (move) {
      page.items = page.items.filter((i) => i !== it);
      view.querySelector(`.card[data-id="${CSS.escape(it.id)}"]`)?.remove();
      scheduleSave();
      await flushPage();
    }
    search.invalidate();
    changed();
    toast(`${move ? "Moved" : "Copied"} to ${toShelf} › ${toFolder}.`);
  } catch (err) { toast("That didn't work: " + err.message, 5000); }
}

/** Asks for a shelf, then a folder on it. */
function pickFolder2(title, then) {
  menu(title, store.shelves.map((sh) => ({
    label: `${sh.name} ›`,
    action: () => {
      if (!sh.folders.length) return toast(`The ${sh.name} shelf has no folders yet.`);
      menu(`${title.replace(/…$/, "")} ${sh.name} ›`, sh.folders.map((f) => ({
        label: (sh.name === page.shelf && f.name === page.folder ? "• " : "") + f.name,
        action: () => then(sh.name, f.name),
      })));
    },
  })));
}

async function removeItem(card) {
  const it = itemOf(card);
  if (it.kind === "file") {
    if (!(await confirmBox(`Remove “${it.title || it.fileName}” from this folder?${mode === "folder" ? " The file goes to the _Deleted folder inside RediNotes." : ""}`, "Remove"))) return;
    await store.trashFile(page.shelf, page.folder, it.fileName);
  } else if (it.text.trim() && !(await confirmBox("Remove this " + (it.kind === "link" ? "link" : "text") + "?", "Remove"))) {
    return;
  }
  page.items = page.items.filter((i) => i !== it);
  card.remove();
  scheduleSave();
}

async function openFile(it) {
  const f = await store.fileBlob(page.shelf, page.folder, it.fileName);
  if (!f) return toast("That file isn't here yet. Try syncing.");
  const url = URL.createObjectURL(f.type ? f : new Blob([f], { type: guessType(it.fileName) }));
  const a = document.createElement("a");
  a.href = url;
  a.target = "_blank";
  a.rel = "noopener";
  if (!isPDF(it.fileName) && !isImage(it.fileName) && !/\.(txt|html?)$/i.test(it.fileName)) a.download = it.fileName;
  a.click();
  setTimeout(() => URL.revokeObjectURL(url), 60000);
}
function guessType(n) {
  if (isPDF(n)) return "application/pdf";
  if (/\.png$/i.test(n)) return "image/png";
  if (/\.jpe?g$/i.test(n)) return "image/jpeg";
  return "application/octet-stream";
}

// Paste and drop
/** Pictures and files on the clipboard (Chrome and Safari put them in different places). */
function clipboardFiles(cd) {
  if (!cd) return [];
  let files = [...(cd.items || [])].filter((i) => i.kind === "file").map((i) => i.getAsFile()).filter(Boolean);
  if (!files.length) files = [...(cd.files || [])];
  return files;
}

document.addEventListener("paste", async (e) => {
  if (route.name !== "folder" || !page) return;
  const cd = e.clipboardData;
  const files = clipboardFiles(cd);
  const editing = e.target.closest?.("[contenteditable], input, textarea");
  // A picture is always added to the page, even when a text box has the cursor
  // (on the iPad, Paste only shows up inside a text box).
  if (files.length) {
    e.preventDefault();
    const card = editing?.closest(".card");
    const at = card ? { x: card.offsetLeft, y: card.offsetTop + card.offsetHeight + 20 } : undefined;
    // Drop an empty text box the person only made in order to paste.
    if (card && card.classList.contains("text") && !itemOf(card)?.text.trim()) {
      page.items = page.items.filter((i) => i.id !== card.dataset.id);
      card.remove();
    }
    addFiles(files, at);
    return;
  }
  if (editing) return;
  if (clip && cd?.getData("text/plain") === clip.marker) { e.preventDefault(); pasteClip(); return; }
  // A picture copied from a web page sometimes comes only as a link to it.
  const html = cd?.getData("text/html") || "";
  const src = html.match(/<img[^>]+src="([^"]+)"/i)?.[1];
  const text = cd?.getData("text/plain");
  if (src && !text) {
    e.preventDefault();
    try {
      const res = await fetch(src);
      const blob = await res.blob();
      if (!blob.type.startsWith("image/")) throw new Error();
      addFiles([new File([blob], "", { type: blob.type })]);
    } catch {
      addLinkOrText(src);
    }
    return;
  }
  if (text) { e.preventDefault(); addLinkOrText(text); return; }
  // Nothing usable came with the paste (e.g. a picture from the iPad that Chrome can't see):
  // try the clipboard directly, then explain.
  e.preventDefault();
  pasteButton(true);
});

/** The Paste button: the item copied in RediNotes, or else whatever is on the clipboard. */
async function pasteButton(fromKeys) {
  if (clip && !fromKeys) return pasteClip();
  try {
    const items = await navigator.clipboard.read();
    const files = [];
    let text = "";
    for (const it of items) {
      const img = it.types.find((t) => t.startsWith("image/"));
      if (img) files.push(new File([await it.getType(img)], "", { type: img }));
      else if (it.types.includes("text/plain")) text = await (await it.getType("text/plain")).text();
    }
    if (files.length) return addFiles(files);
    if (text) return addLinkOrText(text);
    throw new Error("empty");
  } catch {
    toast(fromKeys
      ? "That picture didn't come through. Pictures copied on the iPad often can't be pasted on the Mac; use 📎 File or photo instead."
      : isTouch ? "Tap the page, then press and hold and choose Paste." : "Press ⌘V to paste.", 8000);
  }
}
view.addEventListener("dragover", (e) => { if (route.name === "folder") e.preventDefault(); });
view.addEventListener("drop", (e) => {
  if (route.name !== "folder" || !page) return;
  e.preventDefault();
  const at = $("#board") ? boardPoint(e) : undefined;
  if (e.dataTransfer.files.length) return addFiles([...e.dataTransfer.files], at);
  const t = e.dataTransfer.getData("text/uri-list") || e.dataTransfer.getData("text/plain");
  if (t) addLinkOrText(t.split("\n")[0], at);
});

// ================================================================ search

let searchTimer;
$("#search").addEventListener("input", () => {
  clearTimeout(searchTimer);
  searchTimer = setTimeout(() => {
    if (!store) return;
    if ($("#search").value.trim()) { if (route.name !== "search") go({ name: "search" }); else runSearch(); }
    else go({ name: "home" });
  }, 180);
});
$("#search").addEventListener("keydown", (e) => {
  if (e.key === "Escape") { $("#search").value = ""; go({ name: "home" }); }
});
addEventListener("keydown", (e) => {
  if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "f") { e.preventDefault(); $("#search").focus(); }
});

async function runSearch() {
  const q = $("#search").value.trim();
  if (!q) return go({ name: "home" });
  const hits = await search.find(q);
  if ($("#search").value.trim() !== q) return;
  view.innerHTML = `<h2 class="rhead">${hits.length ? `${hits.length} result${hits.length === 1 ? "" : "s"} for “${esc(q)}”` : `Nothing found for “${esc(q)}”. Try another word.`}</h2>` +
    hits.map((h, i) => `<button class="hit" data-hit="${i}"><span class="icon">${h.icon}</span><span><span class="t">${highlight(h.title, q, esc)}</span>
      ${h.snippet && h.snippet !== h.title ? `<span class="s">${highlight(h.snippet, q, esc)}</span>` : ""}
      <span class="where">Found in ${esc(h.shelf)} › ${esc(h.folder)}</span></span></button>`).join("");
  view.onclickHits = hits;
}
view.addEventListener("click", (e) => {
  const b = e.target.closest("[data-hit]");
  if (!b || route.name !== "search") return;
  const h = view.onclickHits[+b.dataset.hit];
  go({ name: "folder", shelf: h.shelf, folder: h.folder, flash: h.id });
});

// ================================================================ sync

let syncBusy = false;
let macTimer = null;

function changed() {
  if (mode === "folder") {
    clearTimeout(macTimer);
    macTimer = setTimeout(macSync, 30000);
  } else {
    lastBundle = null;
    localStorage.setItem("rn-needsave", "1");
    showSaveBar();
  }
}

function setupSyncButton() {
  const b = $("#syncbtn");
  b.hidden = false;
  if (mode === "folder") {
    // On the Mac, Sync just syncs; no file to pick.
    $("#syncfile").remove();
    b.onclick = (e) => { e.preventDefault(); macSync(true); };
    return;
  }
  // iPad/iPhone: tapping Sync opens the file picker straight away.
  const box = $("#syncfile");
  let busy = false;
  const got = async () => {
    const f = box.files?.[0];
    if (!f || busy) return;
    busy = true;
    await quickSync(f);
    busy = false;
  };
  box.addEventListener("change", got);
  box.addEventListener("input", got);
  if (localStorage.getItem("rn-needsave")) showSaveBar();
}

/** iPad/iPhone: merge the picked sync file, no questions. */
async function quickSync(file) {
  const status = $("#syncstatus");
  await flushPage();
  try {
    toast("Syncing…", 60000);
    const data = new Blob([await file.arrayBuffer()]);
    const repair = !(await idb.get("kv", "repairedV10"));
    const r = await syncWith(fs, [await readBundle(data)], deviceName(), (t) => toast(t, 60000), repair);
    if (repair) await idb.put("kv", true, "repairedV10");
    await idb.put("kv", Date.now(), "lastSync");
    lastBundle = r.bundle;
    await store.reload();
    search.invalidate();
    go(route.name === "search" ? { name: "home" } : route);
    toast(r.got || r.removed ? `Synced ✓  ${r.got} updated${r.removed ? `, ${r.removed} removed` : ""}` : "Synced ✓  Everything is up to date");
    status.textContent = "";
    if (r.needSave) { localStorage.setItem("rn-needsave", "1"); showSaveBar(); } else hideSaveBar();
  } catch (err) {
    toast("Sync didn't work: " + err.message, 8000);
  } finally {
    $("#syncfile").value = "";
  }
}

// Only when this device has changes the Mac doesn't: one button to send them.
let lastBundle = null;
function showSaveBar() {
  let bar = $("#savebar");
  if (!bar) {
    bar = document.createElement("div");
    bar.id = "savebar";
    bar.innerHTML = `<span>You have changes on this device.</span><button class="btn primary">Send to iCloud</button>`;
    document.body.append(bar);
    $("button", bar).onclick = sendChanges;
  }
  bar.hidden = false;
}
function hideSaveBar() {
  localStorage.removeItem("rn-needsave");
  const bar = $("#savebar");
  if (bar) bar.hidden = true;
}
async function sendChanges() {
  try {
    if (!lastBundle) {
      // Pack up again (e.g. after the app was reopened).
      lastBundle = (await syncWith(fs, [], deviceName())).bundle;
    }
    const file = new File([lastBundle], SYNC_NAME, { type: "application/octet-stream" });
    if (navigator.canShare?.({ files: [file] })) await navigator.share({ files: [file] });
    else {
      const a = document.createElement("a");
      a.href = URL.createObjectURL(file);
      a.download = SYNC_NAME;
      a.click();
    }
    hideSaveBar();
    toast("Sent ✓");
  } catch (err) {
    if (err.name !== "AbortError") toast("Couldn't send: " + err.message, 6000);
  }
}

async function macSync(showResult) {
  if (syncBusy || mode !== "folder") return;
  syncBusy = true;
  const status = $("#syncstatus");
  try {
    await flushPage();
    const r = await autoSync(fs, (t) => (status.textContent = t));
    status.textContent = "Synced " + new Date().toLocaleTimeString([], { hour: "numeric", minute: "2-digit" });
    if (r && (r.got || r.removed)) {
      toast(`Brought in ${r.got} change${r.got === 1 ? "" : "s"} from your iPad/iPhone.`);
      const keep = route;
      await store.reload();
      search.invalidate();
      if (keep.name !== "folder") go(keep);
      else if (!document.activeElement?.closest?.(".card")) go(keep);
    } else if (showResult) toast("Everything is up to date.");
  } catch (err) {
    status.textContent = "Sync problem";
    console.error(err);
    if (showResult) toast("Sync didn't finish: " + err.message, 5000);
  } finally {
    syncBusy = false;
  }
}
document.addEventListener("visibilitychange", () => !document.hidden && mode === "folder" && macSync());
setInterval(() => mode === "folder" && !document.hidden && macSync(), 120000);

async function openSync() {
  if (!fs) return;
  if (mode === "folder") return macSync(true);
  await flushPage();
  const last = await idb.get("kv", "lastSync");
  modal(`<h3>Sync with iCloud Drive</h3>
    <p class="muted">${last ? "Last synced " + new Date(last).toLocaleString() : "This device hasn't synced yet."}</p>
    <div class="step" id="s1"><b>1.</b> Open the sync file: <i>iCloud Drive › Documents › RediNotes › _sync › ${SYNC_NAME}</i>
      <div class="row left"><label class="btn primary filebtn">Open sync file…<input type="file" id="openfile"></label><button class="btn" id="skip">There isn't one yet</button></div>
      <label class="fresh"><input type="checkbox" id="fresh"> Start fresh: replace everything on this device with what's in the sync file</label></div>
    <div class="step" id="s2" hidden><b>2.</b> <span id="sum"></span><br>Now save it back: tap <b>Save sync file</b>, choose <b>Save to Files</b>, go to <i>RediNotes › _sync</i>, tap <b>Save</b>, then <b>Replace</b>.
      <div class="row left"><button class="btn primary" id="save">Save sync file…</button></div></div>
    <p id="prog" class="muted"></p>
    <p class="muted small">App version ${APP_VERSION}</p>
    <div class="row"><button class="btn" data-x>Close</button></div>`,
  (m, done) => {
    let result = null;
    let fileSize = 0;
    const prog = $("#prog", m);
    $("[data-x]", m).onclick = () => done(null);
    const run = async (file) => {
      try {
        $("#s1", m).classList.add("off");
        prog.textContent = file ? `Reading ${file.name}…` : "Packing up your notes…";
        fileSize = file ? file.size : 0;
        // Copy the file into memory first, so it's safe even if iOS lets go of the picked file.
        if (file) file = new Blob([await file.arrayBuffer()]);
        if (file && $("#fresh", m).checked) {
          prog.textContent = "Clearing this device's copy…";
          await fs.wipe();
        }
        const bundles = file ? [await readBundle(file)] : [];
        result = await syncWith(fs, bundles, deviceName(), (t) => (prog.textContent = t));
        prog.textContent = "";
        await store.reload();
        search.invalidate();
        $("#sum", m).textContent = file
          ? `Done (from a ${(fileSize / 1048576).toFixed(1)} MB sync file): ${result.got} file${result.got === 1 ? "" : "s"} brought in${result.removed ? `, ${result.removed} removed` : ""}. Your changes are ready to send.`
          : "Your notes are packed up.";
        $("#s2", m).hidden = false;
        go(route.name === "folder" ? route : { name: route.name === "search" ? "home" : route.name, shelf: route.shelf });
      } catch (err) {
        $("#s1", m).classList.remove("off");
        prog.textContent = "That didn't work: " + err.message;
      }
    };
    // A real file box the person taps directly: the most reliable way on iPad.
    const box = $("#openfile", m);
    // Don't clear the box while reading: on the iPad that can throw the chosen file away.
    let busy = false;
    const got = async () => {
      const f = box.files?.[0];
      if (!f || busy) return;
      busy = true;
      await run(f);
      busy = false;
    };
    box.addEventListener("change", got);
    box.addEventListener("input", got);
    $("#skip", m).onclick = () => run(null);
    $("#save", m).onclick = async () => {
      const file = new File([result.bundle], SYNC_NAME, { type: "application/octet-stream" });
      try {
        if (navigator.canShare?.({ files: [file] })) {
          await navigator.share({ files: [file] });
        } else {
          const a = document.createElement("a");
          a.href = URL.createObjectURL(file);
          a.download = SYNC_NAME;
          a.click();
        }
        await idb.put("kv", Date.now(), "lastSync");
        $("#syncbtn").classList.remove("pending");
        prog.textContent = "Saved. You're all synced.";
      } catch (err) {
        if (err.name !== "AbortError") prog.textContent = "Couldn't save: " + err.message;
      }
    };
  });
}

function deviceName() {
  const ua = navigator.userAgent;
  if (/iPhone/.test(ua)) return "iPhone";
  if (/iPad/.test(ua) || (/Macintosh/.test(ua) && navigator.maxTouchPoints > 1)) return "iPad";
  return "Browser";
}

boot();
