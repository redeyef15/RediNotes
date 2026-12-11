// Syncing through one file, "_sync/RediNotes.rnsync", kept in the RediNotes folder.
//
// The sync file holds every file of the library with the time it was last changed,
// plus a note for each file that was deleted. When a device syncs it reads that file,
// keeps the newest version of every file (from either side), applies deletions, and
// writes out a new sync file with the combined result.
//
// The Mac (Chrome, real folder) does this automatically. The iPad and iPhone do it when
// you tap Sync: pick the sync file in Files, then save the new one back over it.

import { idb } from "./db.js";
import { SYNC_DIR } from "./fs.js";

const MAGIC = "RNSYNC01";
const TOMB_DAYS = 180;
export const SYNC_NAME = "RediNotes.rnsync";

async function loadState() {
  return (await idb.get("kv", "syncState")) || { known: {}, tombs: {} };
}
async function saveState(s) {
  await idb.put("kv", s, "syncState");
}

/** What this device has right now, with the logical change time of every file. */
async function localSnapshot(fs, state) {
  const now = Date.now();
  const files = {};
  for (const f of await fs.walk()) {
    const k = state.known[f.path];
    const t = k && k.m === f.mtime && k.s === f.size ? k.t : f.mtime;
    files[f.path] = { t, s: f.size };
  }
  const tombs = { ...state.tombs };
  for (const p of Object.keys(state.known)) {
    if (!files[p]) tombs[p] = Math.max(tombs[p] || 0, now);
  }
  for (const p of Object.keys(files)) {
    if (tombs[p] && tombs[p] < files[p].t) delete tombs[p];
  }
  return { files, tombs };
}

/** True if anything changed here since the last sync. */
export async function hasLocalChanges(fs) {
  const state = await loadState();
  const snap = await localSnapshot(fs, state);
  const known = state.known;
  if (Object.keys(snap.files).length !== Object.keys(known).length) return true;
  for (const [p, f] of Object.entries(snap.files)) {
    if (!known[p] || known[p].t !== f.t) return true;
  }
  return false;
}

// ---------------------------------------------------------------- the sync file

export async function readBundle(file) {
  const head = new Uint8Array(await file.slice(0, 12).arrayBuffer());
  if (new TextDecoder().decode(head.slice(0, 8)) !== MAGIC) {
    throw new Error("That file isn't a RediNotes sync file.");
  }
  const len = new DataView(head.buffer).getUint32(8, true);
  const header = JSON.parse(await file.slice(12, 12 + len).text());
  const base = 12 + len;
  return {
    header,
    blob(e) {
      return file.slice(base + e.o, base + e.o + e.s);
    },
  };
}

async function makeBundle(fs, files, tombs, device) {
  const parts = [];
  const entries = [];
  let o = 0;
  for (const [p, f] of Object.entries(files).sort()) {
    const blob = await fs.read(p);
    if (!blob) continue;
    entries.push({ p, t: f.t, s: blob.size, o });
    parts.push(blob);
    o += blob.size;
  }
  for (const [p, t] of Object.entries(tombs)) entries.push({ p, t, d: 1 });
  const header = new TextEncoder().encode(JSON.stringify({ v: 1, made: Date.now(), device, entries }));
  const len = new Uint8Array(4);
  new DataView(len.buffer).setUint32(0, header.length, true);
  return new Blob([MAGIC, len, header, ...parts], { type: "application/octet-stream" });
}

// ---------------------------------------------------------------- merge

/**
 * Combines this device's files with the given sync files, writes the winners here,
 * and returns a new sync file. `progress(text)` is called as it goes.
 */
export async function syncWith(fs, bundles, device, progress = () => {}, repair = false) {
  const state = await loadState();
  progress("Checking this device…");
  const snap = await localSnapshot(fs, state);
  const files = {};
  for (const [p, f] of Object.entries(snap.files)) files[p] = { ...f, from: null };
  const tombs = { ...snap.tombs };

  for (const b of bundles) {
    for (const e of b.header.entries) {
      const cur = files[e.p] ? files[e.p].t : tombs[e.p] ?? -1;
      // In repair mode an equal time also takes the sync file's copy (fixes bad local copies).
      if (repair ? e.t < cur : e.t <= cur) continue;
      if (e.d) {
        tombs[e.p] = e.t;
        delete files[e.p];
      } else {
        files[e.p] = { t: e.t, s: e.s, from: b, e };
        delete tombs[e.p];
      }
    }
  }

  let got = 0, removed = 0;
  const known = {};
  const incoming = Object.entries(files).filter(([, f]) => f.from);
  for (const [i, [p, f]] of incoming.entries()) {
    progress(`Copying ${i + 1} of ${incoming.length}…`);
    const res = await fs.write(p, f.from.blob(f.e), f.t);
    known[p] = { t: f.t, m: res.mtime, s: res.size };
    got++;
  }
  for (const p of Object.keys(tombs)) {
    if (snap.files[p]) {
      await fs.remove(p);
      removed++;
    }
  }
  for (const f of await fs.walk()) {
    if (known[f.path]) continue;
    const t = files[f.path] ? files[f.path].t : f.mtime;
    known[f.path] = { t, m: f.mtime, s: f.size };
  }
  const cutoff = Date.now() - TOMB_DAYS * 864e5;
  for (const [p, t] of Object.entries(tombs)) if (t < cutoff) delete tombs[p];

  progress("Writing the sync file…");
  const liveFiles = {};
  for (const [p, k] of Object.entries(known)) liveFiles[p] = { t: k.t };
  const bundle = await makeBundle(fs, liveFiles, tombs, device);
  await saveState({ known, tombs });
  // Does this device have anything the sync file(s) don't? Only then is a save needed.
  const seen = {};
  for (const b of bundles) for (const e of b.header.entries) seen[e.p] = Math.max(seen[e.p] ?? -1, e.t);
  let needSave = !bundles.length && Object.keys(known).length > 0;
  for (const [p, k] of Object.entries(known)) if ((seen[p] ?? -1) < k.t) needSave = true;
  for (const [p, t] of Object.entries(tombs)) if ((seen[p] ?? -1) < t) needSave = true;
  return { bundle, got, removed, total: Object.keys(known).length, needSave };
}

// ---------------------------------------------------------------- Mac: automatic

/**
 * On the Mac: picks up any sync files the iPad or iPhone saved, merges them, and writes
 * a fresh "_sync/RediNotes.rnsync". Does nothing if nothing changed on either side.
 */
export async function autoSync(fs, progress) {
  const seen = (await idb.get("kv", "seenBundles")) || {};
  const incoming = [];
  const extra = [];
  for (const e of await fs.list(SYNC_DIR)) {
    if (e.dir || !e.name.endsWith(".rnsync")) continue;
    const path = `${SYNC_DIR}/${e.name}`;
    const f = await fs.read(path);
    if (!f) continue;
    if (e.name !== SYNC_NAME) extra.push(path);
    if (seen[e.name] === f.lastModified && e.name === SYNC_NAME) continue;
    try {
      incoming.push(await readBundle(f));
    } catch {}
  }
  const ownMissing = !(await fs.exists(`${SYNC_DIR}/${SYNC_NAME}`));
  if (!incoming.length && !ownMissing && !(await hasLocalChanges(fs))) return null;

  const result = await syncWith(fs, incoming, "Mac", progress);
  const res = await fs.write(`${SYNC_DIR}/${SYNC_NAME}`, result.bundle);
  for (const p of extra) await fs.removeNow(p);
  await idb.put("kv", { [SYNC_NAME]: res.mtime }, "seenBundles");
  return result;
}
