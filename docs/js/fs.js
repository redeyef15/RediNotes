// Two ways of keeping the RediNotes files, with the same set of calls:
//  - FolderFS: the real RediNotes folder on the Mac (Chrome/Edge, File System Access API).
//  - LocalFS:  a copy kept inside the browser (iPad, iPhone, Safari), synced by a sync file.
// Paths are relative to the RediNotes folder and use "/", e.g. "Home/House Info/.page.json".

import { idb } from "./db.js";

export const SYNC_DIR = "_sync";
export const TRASH_DIR = "_Deleted";

/** Names the app never shows or syncs. */
export function isJunk(name) {
  return name === ".DS_Store" || name.endsWith(".icloud") || name.startsWith("~$");
}
/** Shelves and folders starting with "." or "_" are ignored, like the Mac app. */
export function isHiddenDir(name) {
  return name.startsWith(".") || name.startsWith("_");
}

function split(path) {
  return path.split("/").filter(Boolean);
}
function parentAndName(path) {
  const parts = split(path);
  const name = parts.pop();
  return [parts.join("/"), name];
}

// ---------------------------------------------------------------- FolderFS

export class FolderFS {
  constructor(handle) {
    this.handle = handle;
    this.kind = "folder";
  }

  async dir(path, create = false) {
    let h = this.handle;
    for (const part of split(path)) {
      h = await h.getDirectoryHandle(part, { create });
    }
    return h;
  }

  async list(path) {
    let d;
    try { d = await this.dir(path); } catch { return []; }
    const out = [];
    for await (const [name, h] of d.entries()) {
      if (isJunk(name)) continue;
      out.push({ name, dir: h.kind === "directory" });
    }
    return out;
  }

  async read(path) {
    const [parent, name] = parentAndName(path);
    try {
      const d = await this.dir(parent);
      const fh = await d.getFileHandle(name);
      return await fh.getFile();
    } catch {
      return null;
    }
  }

  async stat(path) {
    const f = await this.read(path);
    return f ? { mtime: f.lastModified, size: f.size } : null;
  }

  async write(path, blob) {
    const [parent, name] = parentAndName(path);
    const d = await this.dir(parent, true);
    const fh = await d.getFileHandle(name, { create: true });
    const w = await fh.createWritable();
    await w.write(blob);
    await w.close();
    const f = await fh.getFile();
    return { mtime: f.lastModified, size: f.size };
  }

  async mkdir(path) {
    await this.dir(path, true);
  }

  async exists(path) {
    const [parent, name] = parentAndName(path);
    try {
      const d = await this.dir(parent);
      for await (const n of d.keys()) if (n === name) return true;
    } catch {}
    return false;
  }

  async copy(from, to) {
    const f = await this.read(from);
    if (f) { await this.write(to, f); return; }
    await this.mkdir(to);
    for (const e of await this.list(from)) {
      await this.copy(from + "/" + e.name, to + "/" + e.name);
    }
  }

  async removeNow(path) {
    const [parent, name] = parentAndName(path);
    try {
      const d = await this.dir(parent);
      await d.removeEntry(name, { recursive: true });
    } catch {}
  }

  /** Moves a file or folder into _Deleted so nothing is ever lost by mistake. */
  async remove(path) {
    if (!(await this.exists(path))) return;
    const stamp = new Date().toISOString().slice(0, 19).replace(/[T:]/g, "-");
    const name = split(path).pop();
    await this.copy(path, `${TRASH_DIR}/${stamp} ${name}`);
    await this.removeNow(path);
  }

  async rename(from, to) {
    await this.copy(from, to);
    await this.removeNow(from);
  }

  /** Every file the app keeps, with its time and size. */
  async walk() {
    const out = [];
    const visit = async (d, prefix) => {
      for await (const [name, h] of d.entries()) {
        if (isJunk(name)) continue;
        if (h.kind === "directory") {
          if (name.startsWith("_")) continue;
          await visit(h, prefix + name + "/");
        } else {
          const f = await h.getFile();
          out.push({ path: prefix + name, mtime: f.lastModified, size: f.size });
        }
      }
    };
    await visit(this.handle, "");
    return out;
  }
}

// ---------------------------------------------------------------- LocalFS

export class LocalFS {
  constructor() {
    this.kind = "local";
  }

  async list(path) {
    const prefix = path ? path + "/" : "";
    const seen = new Map();
    for (const p of await idb.keys("files")) {
      if (!p.startsWith(prefix)) continue;
      const rest = p.slice(prefix.length);
      const i = rest.indexOf("/");
      const name = i < 0 ? rest : rest.slice(0, i);
      if (!seen.has(name)) seen.set(name, { name, dir: i >= 0 });
    }
    return [...seen.values()];
  }

  async read(path) {
    const rec = await idb.get("files", path);
    if (!rec) return null;
    return new File([rec.blob], split(path).pop(), { type: rec.blob.type, lastModified: rec.mtime });
  }

  async stat(path) {
    const rec = await idb.get("files", path);
    return rec ? { mtime: rec.mtime, size: rec.size } : null;
  }

  async write(path, blob, mtime) {
    // Store a real copy of the bytes. Safari can store a piece cut from a bigger file
    // (like one file inside the sync file) wrongly, so never store the piece itself.
    blob = new Blob([await blob.arrayBuffer()], { type: blob.type });
    const rec = { path, blob, mtime: mtime || Date.now(), size: blob.size };
    await idb.put("files", rec);
    return { mtime: rec.mtime, size: rec.size };
  }

  async mkdir() {}

  async exists(path) {
    if (await idb.get("files", path)) return true;
    const prefix = path + "/";
    return (await idb.keys("files")).some((p) => p.startsWith(prefix));
  }

  async paths(path) {
    const prefix = path + "/";
    return (await idb.keys("files")).filter((p) => p === path || p.startsWith(prefix));
  }

  async remove(path) {
    for (const p of await this.paths(path)) await idb.del("files", p);
  }

  async rename(from, to) {
    for (const p of await this.paths(from)) {
      const rec = await idb.get("files", p);
      await idb.put("files", { ...rec, path: to + p.slice(from.length), mtime: Date.now() });
      await idb.del("files", p);
    }
  }

  /** Forgets everything kept in this browser, so the next sync loads it all fresh. */
  async wipe() {
    await idb.clear("files");
    await idb.del("kv", "syncState");
    await idb.clear("cache");
  }

  async walk() {
    const all = await idb.all("files");
    return all.map((r) => ({ path: r.path, mtime: r.mtime, size: r.size }));
  }
}
