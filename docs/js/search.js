// Searches shelf and folder names, text boxes, links, file names and the words inside PDFs.
// Every word you type has to appear (in any order); capitals and accents don't matter.

import { isPDF, pdfText } from "./media.js";

const norm = (s) => (s || "").normalize("NFD").replace(/[̀-ͯ]/g, "").toLowerCase();

export class Search {
  constructor(store) {
    this.store = store;
    this.records = null;
    this.building = null;
    this.onUpdate = () => {};
  }

  invalidate() {
    this.records = null;
    this.building = null;
  }

  async build() {
    if (this.records) return this.records;
    if (this.building) return this.building;
    this.building = (async () => {
      const recs = [];
      const pdfs = [];
      for (const sh of this.store.shelves) {
        for (const f of sh.folders) {
          const where = { shelf: sh.name, folder: f.name };
          recs.push({ ...where, id: null, icon: "📁", title: f.name, body: `Folder on the ${sh.name} shelf`, hay: norm(f.name + " " + sh.name) });
          const page = await this.store.loadPage(sh.name, f.name);
          for (const it of page.items) {
            if (it.kind === "text") {
              const first = it.text.split("\n")[0].slice(0, 80);
              recs.push({ ...where, id: it.id, icon: "📝", title: first, body: it.text, hay: norm(it.text) });
            } else if (it.kind === "link") {
              recs.push({ ...where, id: it.id, icon: "🔗", title: it.title || it.text, body: it.text, hay: norm(it.title + " " + it.text) });
            } else {
              const name = it.fileName || "";
              const rec = { ...where, id: it.id, icon: "📎", title: it.title || name, body: name, hay: norm(it.title + " " + name) };
              recs.push(rec);
              if (isPDF(name)) pdfs.push([rec, `${sh.name}/${f.name}/${name}`]);
            }
          }
        }
      }
      this.records = recs;
      this.addPdfText(pdfs, recs);
      return recs;
    })();
    return this.building;
  }

  /** Reads PDF text in the background, then refreshes any results on screen. */
  async addPdfText(pdfs, recs) {
    let changed = false;
    for (const [rec, path] of pdfs) {
      if (this.records !== recs) return;
      const file = await this.store.fs.read(path);
      if (!file) continue;
      const text = await pdfText(path, file);
      if (text) {
        rec.pdf = text;
        rec.hayPdf = norm(text);
        changed = true;
      }
    }
    if (changed && this.records === recs) this.onUpdate();
  }

  async find(query) {
    const words = norm(query).split(/\s+/).filter(Boolean);
    if (!words.length) return [];
    const recs = await this.build();
    const hits = [];
    for (const r of recs) {
      if (words.every((w) => r.hay.includes(w))) {
        hits.push({ ...r, snippet: snippet(r.body, words) });
      } else if (r.hayPdf && words.every((w) => r.hayPdf.includes(w) || r.hay.includes(w))) {
        hits.push({ ...r, icon: "🔎", snippet: "Inside the PDF: " + snippet(r.pdf, words) });
      }
    }
    return hits;
  }
}

function snippet(s, words) {
  s = (s || "").replace(/\s+/g, " ");
  const n = norm(s);
  let i = -1;
  for (const w of words) {
    i = n.indexOf(w);
    if (i >= 0) break;
  }
  if (i < 0) return s.slice(0, 140);
  const start = Math.max(0, i - 50), end = Math.min(s.length, i + 100);
  return (start > 0 ? "…" : "") + s.slice(start, end) + (end < s.length ? "…" : "");
}

export function highlight(text, query, esc) {
  const words = norm(query).split(/\s+/).filter(Boolean);
  const src = text || "";
  const n = norm(src);
  // norm() keeps the same length for most text, so positions line up.
  if (n.length !== src.length || !words.length) return esc(src);
  const marks = new Array(src.length).fill(false);
  for (const w of words) {
    let i = n.indexOf(w);
    while (i >= 0) {
      for (let k = i; k < i + w.length; k++) marks[k] = true;
      i = n.indexOf(w, i + w.length);
    }
  }
  let out = "", on = false;
  for (let k = 0; k < src.length; k++) {
    if (marks[k] !== on) { out += marks[k] ? "<mark>" : "</mark>"; on = marks[k]; }
    out += esc(src[k]);
  }
  return out + (on ? "</mark>" : "");
}
