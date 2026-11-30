#!/usr/bin/env python3
"""Turn OneNote notebook exports (from OneDrive's "Export notebook") into RediNotes shelves.

Needs the open-source `one2html` converter (https://github.com/msiemens/onenote.rs).

  python3 onenote_export_import.py --one2html /path/to/one2html --out OUTDIR Notebook1.zip Notebook2.zip

Each notebook becomes a shelf in OUTDIR (laid out exactly like ~/Documents/RediNotes),
each section (and section group) becomes a folder, and each page's text, pictures and
attachments are placed on that folder's page under the page title.
"""
import argparse
import html
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.parse
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import onenote_import as oi  # noqa: E402


class LocalPages:
    """Stands in for the Microsoft connection: reads converted pages and files from disk."""

    def __init__(self, page_path):
        self.page_path = page_path
        self.base = os.path.dirname(page_path)

    def get(self, url, raw=False):
        if url == "PAGE":
            with open(self.page_path, "rb") as f:
                return f.read(), "text/html"
        path = os.path.join(self.base, urllib.parse.unquote(url))
        with open(path, "rb") as f:
            return f.read(), ""


def page_meta(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        head = f.read(4000)
    if "X-Original-Page-Id" not in head:
        return None
    title = re.search(r"<title>(.*?)</title>", head, re.S)
    created = re.search(r'name="X-Created-Time" content="(\d+)"', head)
    return {
        "title": html.unescape(title.group(1)).strip() if title else os.path.splitext(os.path.basename(path))[0],
        "created": int(created.group(1)) if created else 0,
    }


def section_order(section_dir):
    """Page order as listed in the section's index page, when there is one."""
    index = section_dir + ".html"
    order = {}
    if os.path.exists(index):
        with open(index, encoding="utf-8", errors="replace") as f:
            for n, m in enumerate(re.finditer(r'href="([^"]+)"[^>]*target="content"', f.read())):
                order[os.path.basename(urllib.parse.unquote(m.group(1)))] = n
    return order


def import_notebook(one2html, source, out_root, shelf_name, shelf_order):
    work = tempfile.mkdtemp(prefix="onenote-")
    try:
        src_dir = os.path.join(work, "src")
        if zipfile.is_zipfile(source):
            with zipfile.ZipFile(source) as z:
                z.extractall(src_dir)
        else:
            src_dir = source
        inputs = []
        for dp, dns, fns in os.walk(src_dir):
            dns[:] = [d for d in dns if "RecycleBin" not in d]
            for fn in fns:
                if fn.lower().endswith(".one") and "RecycleBin" not in dp:
                    inputs.append(os.path.join(dp, fn))
        if not inputs:
            oi.log(f"  No OneNote sections found in {source}")
            return 0
        html_dir = os.path.join(work, "html")
        total = 0
        for one in sorted(inputs):
            rel = os.path.relpath(os.path.dirname(one), src_dir)
            target = os.path.join(html_dir, rel)
            os.makedirs(target, exist_ok=True)
            r = subprocess.run([one2html, "-i", one, "-o", target], capture_output=True, text=True)
            if r.returncode != 0:
                oi.log(f"  ✗ could not convert section {os.path.basename(one)}: {r.stderr.strip()[:300]}")

        shelf_dir = os.path.join(out_root, oi.safe_name(shelf_name))
        if not os.path.isdir(shelf_dir):
            os.makedirs(shelf_dir)
            oi.write_json(os.path.join(shelf_dir, ".shelf.json"),
                          {"color": oi.COLORS[shelf_order % len(oi.COLORS)], "order": shelf_order})

        sections = {}
        for dp, dns, fns in os.walk(html_dir):
            for fn in fns:
                if fn.endswith(".html"):
                    meta = page_meta(os.path.join(dp, fn))
                    if meta:
                        sections.setdefault(dp, []).append((fn, meta))

        for sec_dir in sorted(sections):
            rel_parts = [p for p in os.path.relpath(sec_dir, html_dir).split(os.sep) if p not in (".", "")]
            # drop the notebook's own top folder name if the export wrapped everything in one
            if len(rel_parts) > 1 and oi.safe_name(rel_parts[0]) == oi.safe_name(shelf_name):
                rel_parts = rel_parts[1:]
            folder = oi.safe_name(" - ".join(rel_parts) or "Notes")
            folder_dir = os.path.join(shelf_dir, folder)
            os.makedirs(folder_dir, exist_ok=True)
            page_file = os.path.join(folder_dir, ".page.json")
            page_data = oi.load_json(page_file, {"items": []})
            order = section_order(sec_dir)
            pages = sorted(sections[sec_dir], key=lambda p: (order.get(p[0], 10_000), p[1]["created"], p[0]))
            oi.log(f"  Section '{folder}': {len(pages)} pages")
            for fn, meta in pages:
                created = ""
                if meta["created"]:
                    created = time.strftime("%Y-%m-%d", time.gmtime(meta["created"]))
                page = {"id": fn, "title": meta["title"], "createdDateTime": created}
                try:
                    n = import_page_local(os.path.join(sec_dir, fn), page, folder_dir, page_data["items"])
                    total += 1
                    oi.log(f"    ✓ {meta['title']} ({n} items)")
                except Exception as e:
                    oi.log(f"    ✗ {meta['title']}: {e}")
            oi.write_json(page_file, page_data)
        return total
    finally:
        shutil.rmtree(work, ignore_errors=True)


def import_page_local(path, page, folder_dir, items):
    g = LocalPages(path)
    page_id = page["id"]
    orig_get = g.get

    def get(url, raw=False):
        if url.startswith("/me/onenote/pages/"):
            return orig_get("PAGE", raw)
        return orig_get(url, raw)

    g.get = get
    return oi.import_page(g, {"id": page_id, "title": page["title"],
                              "createdDateTime": page["createdDateTime"]}, folder_dir, items)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--one2html", required=True)
    ap.add_argument("--out", required=True, help="RediNotes folder (or a staging folder laid out the same way)")
    ap.add_argument("exports", nargs="+", help="notebook export .zip files (or unzipped folders)")
    args = ap.parse_args()
    os.makedirs(args.out, exist_ok=True)
    existing = len([d for d in os.listdir(args.out) if os.path.isdir(os.path.join(args.out, d)) and d[:1] not in "._"])
    grand = 0
    for n, src in enumerate(args.exports):
        name = os.path.splitext(os.path.basename(src.rstrip("/")))[0]
        name = re.sub(r"\s*\(\d+\)$", "", name)  # "Home (1).zip" → "Home"
        oi.log(f"Notebook '{name}'")
        grand += import_notebook(args.one2html, src, args.out, name, existing + n)
    oi.log(f"DONE: {grand} pages imported")


if __name__ == "__main__":
    main()
