// The library: shelves are folders, each shelf's folders are subfolders, and a folder's
// page layout is ".page.json" next to its files. Same layout as the Mac app.

import { isHiddenDir } from "./fs.js";

export const shelfColors = [
  ["Green", "#3b7d4f"], ["Blue", "#2f6fde"], ["Orange", "#b5562b"], ["Purple", "#8e44ad"],
  ["Red", "#c0392b"], ["Gold", "#b8860b"], ["Gray", "#7f8c8d"],
];

// The Mac app saves icon names from Apple's symbol set; the web app shows each as an emoji.
export const folderSymbols = {
  "folder.fill": "📁", "house.fill": "🏠", "building.columns.fill": "🏛️", "car.fill": "🚗",
  "bus.fill": "🚌", "airplane": "✈️", "tent.fill": "⛺", "map.fill": "🗺️",
  "dollarsign.circle.fill": "💲", "creditcard.fill": "💳", "banknote.fill": "💵", "cart.fill": "🛒",
  "heart.fill": "❤️", "cross.case.fill": "🩺", "pills.fill": "💊", "fork.knife": "🍴",
  "cup.and.saucer.fill": "☕", "gift.fill": "🎁", "wrench.and.screwdriver.fill": "🛠️", "hammer.fill": "🔨",
  "bolt.fill": "⚡", "drop.fill": "💧", "leaf.fill": "🍃", "pawprint.fill": "🐾",
  "person.2.fill": "👥", "phone.fill": "📞", "envelope.fill": "✉️", "doc.text.fill": "📄",
  "book.fill": "📕", "graduationcap.fill": "🎓", "briefcase.fill": "💼", "calendar": "📅",
  "camera.fill": "📷", "photo.fill": "🖼️", "music.note": "🎵", "gamecontroller.fill": "🎮",
  "star.fill": "⭐", "lock.fill": "🔒", "key.fill": "🔑", "shield.fill": "🛡️",
  "flag.fill": "🚩", "tv.fill": "📺", "desktopcomputer": "🖥️", "wifi": "📶",
};

const enc = (obj) => new Blob([JSON.stringify(obj, null, 2)], { type: "application/json" });

async function readJSON(fs, path, fallback) {
  const f = await fs.read(path);
  if (!f) return fallback;
  try { return { ...fallback, ...JSON.parse(await f.text()) }; } catch { return fallback; }
}

export function cleanName(name) {
  const n = name.replace(/[/:\\]/g, "-").trim().replace(/^[._]+/, "");
  return n || "Untitled";
}

export function newID() {
  return (crypto.randomUUID ? crypto.randomUUID() : fallbackUUID()).toUpperCase();
}
function fallbackUUID() {
  const b = crypto.getRandomValues(new Uint8Array(16));
  b[6] = (b[6] & 15) | 64; b[8] = (b[8] & 63) | 128;
  const h = [...b].map((x) => x.toString(16).padStart(2, "0")).join("");
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20)}`;
}

export class Store {
  constructor(fs) {
    this.fs = fs;
    this.shelves = [];
  }

  async uniquePath(dir, name, keepExt) {
    const join = (n) => (dir ? `${dir}/${n}` : n);
    if (!(await this.fs.exists(join(name)))) return join(name);
    let base = name, ext = "";
    const dot = name.lastIndexOf(".");
    if (keepExt && dot > 0) { base = name.slice(0, dot); ext = name.slice(dot); }
    for (let n = 2; ; n++) {
      const p = join(`${base} ${n}${ext}`);
      if (!(await this.fs.exists(p))) return p;
    }
  }

  // -------------------------------------------------- shelves and folders

  async reload() {
    const shelves = [];
    for (const e of await this.fs.list("")) {
      if (!e.dir || isHiddenDir(e.name)) continue;
      const meta = await readJSON(this.fs, `${e.name}/.shelf.json`, { color: "#3b7d4f", order: 0 });
      const folders = [];
      for (const f of await this.fs.list(e.name)) {
        if (!f.dir || isHiddenDir(f.name)) continue;
        const dir = `${e.name}/${f.name}`;
        const fm = await readJSON(this.fs, `${dir}/.folder.json`, { symbol: null, hasImage: false });
        folders.push({ name: f.name, symbol: fm.symbol, image: fm.hasImage ? `${dir}/.icon.png` : null });
      }
      // Folders keep the order you dragged them into ("folders" in .shelf.json); new ones go at the end.
      const order = Array.isArray(meta.folders) ? meta.folders : [];
      const rank = (n) => { const i = order.indexOf(n); return i < 0 ? 1e9 : i; };
      folders.sort((a, b) => rank(a.name) - rank(b.name) ||
        a.name.localeCompare(b.name, undefined, { numeric: true, sensitivity: "base" }));
      shelves.push({ name: e.name, color: meta.color, order: meta.order, folders });
    }
    shelves.sort((a, b) => a.order - b.order || a.name.localeCompare(b.name));
    this.shelves = shelves;
    return shelves;
  }

  shelf(name) {
    return this.shelves.find((s) => s.name === name);
  }

  async saveShelfMeta(name, patch) {
    const meta = await readJSON(this.fs, `${name}/.shelf.json`, { color: "#3b7d4f", order: 0 });
    await this.fs.write(`${name}/.shelf.json`, enc({ ...meta, ...patch }));
  }

  async addShelf(name) {
    const path = await this.uniquePath("", cleanName(name), false);
    const order = Math.max(0, ...this.shelves.map((s) => s.order)) + 1;
    await this.fs.mkdir(path);
    await this.fs.write(`${path}/.shelf.json`, enc({ color: "#3b7d4f", order }));
    return path;
  }

  async renameShelf(old, name) {
    if (cleanName(name) === old) return old;
    const path = await this.uniquePath("", cleanName(name), false);
    await this.fs.rename(old, path);
    return path;
  }

  setShelfColor(name, color) {
    return this.saveShelfMeta(name, { color });
  }

  async moveShelf(name, delta) {
    const list = this.shelves.map((s) => s.name);
    const i = list.indexOf(name), j = i + delta;
    if (i < 0 || j < 0 || j >= list.length) return;
    [list[i], list[j]] = [list[j], list[i]];
    for (const [k, n] of list.entries()) await this.saveShelfMeta(n, { order: k });
  }

  deleteShelf(name) {
    return this.fs.remove(name);
  }

  async addFolder(shelf, name) {
    const path = await this.uniquePath(shelf, cleanName(name), false);
    await this.fs.mkdir(path);
    await this.fs.write(`${path}/.page.json`, enc({ items: [] }));
    return path.split("/").pop();
  }

  async renameFolder(shelf, old, name) {
    if (cleanName(name) === old) return old;
    const path = await this.uniquePath(shelf, cleanName(name), false);
    await this.fs.rename(`${shelf}/${old}`, path);
    const made = path.split("/").pop();
    const list = this.folderOrder(shelf).map((n) => (n === old ? made : n));
    await this.saveShelfMeta(shelf, { folders: list });
    return made;
  }

  /** The shelf's folder names in their current order. */
  folderOrder(shelf) {
    return (this.shelf(shelf)?.folders || []).map((f) => f.name);
  }

  /** Puts a folder at position `index` on its shelf (before whatever is there now). */
  async placeFolder(shelf, name, index) {
    const list = this.folderOrder(shelf).filter((n) => n !== name);
    list.splice(Math.max(0, Math.min(index, list.length)), 0, name);
    await this.saveShelfMeta(shelf, { folders: list });
  }

  /** Moves a folder (with everything in it) to another shelf. Returns its new name. */
  async moveFolder(shelf, name, toShelf, index) {
    if (shelf === toShelf) return name;
    const path = await this.uniquePath(toShelf, name, false);
    await this.fs.rename(`${shelf}/${name}`, path);
    const made = path.split("/").pop();
    await this.saveShelfMeta(shelf, { folders: this.folderOrder(shelf).filter((n) => n !== name) });
    const list = this.folderOrder(toShelf).filter((n) => n !== made);
    list.splice(index ?? list.length, 0, made);
    await this.saveShelfMeta(toShelf, { folders: list });
    return made;
  }

  deleteFolder(shelf, name) {
    return this.fs.remove(`${shelf}/${name}`);
  }

  async setFolderSymbol(shelf, name, symbol) {
    const dir = `${shelf}/${name}`;
    await this.fs.remove(`${dir}/.icon.png`);
    await this.fs.write(`${dir}/.folder.json`, enc({ symbol, hasImage: false }));
  }

  async setFolderImage(shelf, name, file) {
    const dir = `${shelf}/${name}`;
    const png = await toPng(file, 256);
    await this.fs.write(`${dir}/.icon.png`, png);
    await this.fs.write(`${dir}/.folder.json`, enc({ symbol: null, hasImage: true }));
  }

  // -------------------------------------------------- pages and files

  async loadPage(shelf, folder) {
    const page = await readJSON(this.fs, `${shelf}/${folder}/.page.json`, { items: [] });
    page.items = (page.items || []).map((it) => ({
      id: it.id || newID(), kind: it.kind || "text", x: +it.x || 0, y: +it.y || 0,
      width: +it.width || 280, text: it.text || "", title: it.title || "",
      ...(it.fileName ? { fileName: it.fileName } : {}),
    }));
    return page;
  }

  savePage(shelf, folder, page) {
    return this.fs.write(`${shelf}/${folder}/.page.json`, enc({ items: page.items }));
  }

  /** Copies a file into the folder and returns its stored name. */
  async importFile(file, shelf, folder, name) {
    const path = await this.uniquePath(`${shelf}/${folder}`, cleanName(name || file.name || "File"), true);
    await this.fs.write(path, file);
    return path.split("/").pop();
  }

  trashFile(shelf, folder, name) {
    return this.fs.remove(`${shelf}/${folder}/${name}`);
  }

  fileBlob(shelf, folder, name) {
    return this.fs.read(`${shelf}/${folder}/${name}`);
  }
}

function loadImage(blob) {
  const url = URL.createObjectURL(blob);
  return new Promise((res, rej) => {
    const i = new Image();
    i.onload = () => res(i);
    i.onerror = () => rej(new Error("couldn't read that picture"));
    i.src = url;
  }).finally(() => setTimeout(() => URL.revokeObjectURL(url), 1000));
}

// iPhone photos are often HEIC, which Chrome can't open. Convert those with a helper
// that is only downloaded when it's needed.
let heicLib;
export async function heicToJpeg(file) {
  if (!heicLib) {
    heicLib = new Promise((res, rej) => {
      const s = document.createElement("script");
      s.src = new URL("../vendor/heic2any.min.js", import.meta.url).href;
      s.onload = () => res(window.heic2any);
      s.onerror = () => rej(new Error("couldn't load the photo converter"));
      document.head.append(s);
    });
  }
  const out = await (await heicLib)({ blob: file, toType: "image/jpeg", quality: 0.9 });
  return Array.isArray(out) ? out[0] : out;
}

// Is this an HEIC/HEIF photo? Look inside the file, since names and types can't be trusted.
export async function looksHeic(file) {
  const head = new Uint8Array(await file.slice(0, 32).arrayBuffer());
  const text = String.fromCharCode(...head);
  return text.slice(4, 8) === "ftyp" && /heic|heix|hevc|heim|heis|mif1|msf1|avif/.test(text.slice(8));
}

async function toPng(file, size) {
  if (!file || !file.size) throw new Error("the picture came through empty. If it's in iCloud, open it in Photos first so it downloads, then try again");
  let img = null;
  const tries = [
    async () => (window.createImageBitmap ? await createImageBitmap(file) : null),
    () => loadImage(file),
    async () => ((await looksHeic(file)) || /hei[cf]/i.test(file.type + file.name) ? loadImage(await heicToJpeg(file)) : null),
  ];
  for (const t of tries) {
    try { img = await t(); } catch {}
    if (img) break;
  }
  if (!img) {
    const kind = file.type || (file.name || "").split(".").pop() || "unknown";
    throw new Error(`couldn't read that picture (${kind}, ${(file.size / 1048576).toFixed(1)} MB). Try a screenshot or a JPEG/PNG`);
  }
  {
    const scale = Math.min(1, size / Math.max(img.width, img.height));
    const c = document.createElement("canvas");
    c.width = Math.round(img.width * scale);
    c.height = Math.round(img.height * scale);
    c.getContext("2d").drawImage(img, 0, 0, c.width, c.height);
    return await new Promise((res) => c.toBlob(res, "image/png"));
  }
}
