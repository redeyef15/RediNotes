// First-page pictures of PDFs and images, and the text inside PDFs for search.
// Both are kept in a cache so they're only made once per version of a file.

import { idb } from "./db.js";

let pdfjs;
async function pdfLib() {
  if (!pdfjs) {
    pdfjs = await import("../vendor/pdf.min.mjs");
    pdfjs.GlobalWorkerOptions.workerSrc = new URL("../vendor/pdf.worker.min.mjs", import.meta.url).href;
  }
  return pdfjs;
}

export const isPDF = (name) => /\.pdf$/i.test(name);
export const isImage = (name) => /\.(png|jpe?g|gif|webp|heic|bmp|svg)$/i.test(name);

const key = (kind, path, f) => `${kind}|${path}|${f.lastModified}|${f.size}`;

// Only a couple of PDFs are opened at once so a big folder doesn't freeze the page.
let running = 0;
const waiting = [];
async function limited(fn) {
  if (running >= 2) await new Promise((r) => waiting.push(r));
  running++;
  try { return await fn(); } finally {
    running--;
    waiting.length && waiting.shift()();
  }
}

/** Returns a picture (Blob) for a file, or null if there's nothing to show. */
export async function thumbnail(path, file) {
  if (!file) return null;
  const name = path.split("/").pop();
  if (isImage(name) && !/\.heic$/i.test(name)) return file;
  if (!isPDF(name)) return null;
  const k = key("thumb", path, file);
  const cached = await idb.get("cache", k);
  if (cached) return cached;
  return limited(async () => {
    try {
      const lib = await pdfLib();
      const doc = await lib.getDocument({ data: new Uint8Array(await file.arrayBuffer()), isEvalSupported: false }).promise;
      const page = await doc.getPage(1);
      const vp0 = page.getViewport({ scale: 1 });
      const vp = page.getViewport({ scale: 600 / vp0.width });
      const c = document.createElement("canvas");
      c.width = Math.round(vp.width);
      c.height = Math.round(vp.height);
      const ctx = c.getContext("2d");
      ctx.fillStyle = "#fff";
      ctx.fillRect(0, 0, c.width, c.height);
      await page.render({ canvasContext: ctx, viewport: vp }).promise;
      doc.destroy();
      const blob = await new Promise((r) => c.toBlob(r, "image/jpeg", 0.85));
      if (blob) await idb.put("cache", blob, k);
      return blob;
    } catch {
      return null;
    }
  });
}

/** The words inside a PDF (first 200 pages), for search. */
export async function pdfText(path, file) {
  const k = key("text", path, file);
  const cached = await idb.get("cache", k);
  if (typeof cached === "string") return cached;
  return limited(async () => {
    let text = "";
    try {
      const lib = await pdfLib();
      const doc = await lib.getDocument({ data: new Uint8Array(await file.arrayBuffer()), isEvalSupported: false }).promise;
      const n = Math.min(doc.numPages, 200);
      for (let i = 1; i <= n; i++) {
        const page = await doc.getPage(i);
        const tc = await page.getTextContent();
        text += tc.items.map((it) => it.str + (it.hasEOL ? "\n" : " ")).join("") + "\n";
      }
      doc.destroy();
    } catch {}
    await idb.put("cache", text, k);
    return text;
  });
}
