// Small IndexedDB helper. Stores:
//  files   - the browser copy of the RediNotes files (iPad/iPhone)  key: path
//  kv      - settings and sync state                                 key: any string
//  cache   - thumbnails and PDF text, keyed by "kind|path|mtime|size"

let dbPromise;

function open() {
  if (!dbPromise) {
    dbPromise = new Promise((resolve, reject) => {
      const req = indexedDB.open("redinotes", 1);
      req.onupgradeneeded = () => {
        const db = req.result;
        db.createObjectStore("files", { keyPath: "path" });
        db.createObjectStore("kv");
        db.createObjectStore("cache");
      };
      req.onsuccess = () => resolve(req.result);
      req.onerror = () => reject(req.error);
    });
  }
  return dbPromise;
}

async function run(store, mode, fn) {
  const db = await open();
  return new Promise((resolve, reject) => {
    const tx = db.transaction(store, mode);
    const req = fn(tx.objectStore(store));
    tx.oncomplete = () => resolve(req && req.result);
    tx.onerror = () => reject(tx.error);
    tx.onabort = () => reject(tx.error);
  });
}

export const idb = {
  get: (store, key) => run(store, "readonly", (s) => s.get(key)),
  put: (store, value, key) => run(store, "readwrite", (s) => (key === undefined ? s.put(value) : s.put(value, key))),
  del: (store, key) => run(store, "readwrite", (s) => s.delete(key)),
  keys: (store) => run(store, "readonly", (s) => s.getAllKeys()),
  all: (store) => run(store, "readonly", (s) => s.getAll()),
  clear: (store) => run(store, "readwrite", (s) => s.clear()),
};
