#!/usr/bin/env python3
"""Copy OneNote notebooks into RediNotes.

Each notebook becomes a shelf, each section becomes a folder, and each page's
text, pictures and attached files are placed on that folder's page, roughly
where they sit in OneNote. Pages are stacked down the folder page, each under
its title.

Uses only the Python standard library. Signs in to a personal Microsoft account
with a short code shown on screen (device code sign-in), read-only access.

  python3 onenote_import.py --list        # sign in and count notebooks/pages
  python3 onenote_import.py               # import everything (safe to re-run)
  python3 onenote_import.py --notebook "Home"   # import just one notebook
"""
import argparse
import html
import json
import os
import re
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
from html.parser import HTMLParser

CLIENT_ID = "14d82eec-204b-4c2f-b7e8-296a70dab67e"  # Microsoft Graph Command Line Tools (public client)
AUTHORITY = "https://login.microsoftonline.com/consumers/oauth2/v2.0"
SCOPES = "https://graph.microsoft.com/Notes.Read offline_access"
GRAPH = "https://graph.microsoft.com/v1.0"
ROOT = os.path.expanduser("~/Documents/RediNotes")
STATE_FILE = os.path.join(ROOT, ".onenote-import.json")
TOKEN_FILE = os.path.expanduser("~/.redinotes-onenote-token.json")
COLORS = ["#3b7d4f", "#2f6fde", "#b5562b", "#8e44ad", "#c0392b", "#b8860b", "#7f8c8d"]


def log(*a):
    print(*a, flush=True)


# ---------------------------------------------------------------- sign-in

def post_form(url, data):
    body = urllib.parse.urlencode(data).encode()
    req = urllib.request.Request(url, data=body, headers={"Content-Type": "application/x-www-form-urlencoded"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            return json.loads(r.read().decode())
    except urllib.error.HTTPError as e:
        return json.loads(e.read().decode() or "{}")


def save_token(tok):
    tok["obtained_at"] = time.time()
    with open(TOKEN_FILE, "w") as f:
        json.dump(tok, f)
    os.chmod(TOKEN_FILE, 0o600)


def show_code_on_screen(code, uri):
    try:
        subprocess.run(["pbcopy"], input=code.encode(), check=False)
        subprocess.Popen(["open", uri])
        msg = (f"To let RediNotes read your OneNote notebooks:\\n\\n"
               f"1. A Microsoft page just opened in your browser.\\n"
               f"2. Enter this code (it is already copied, so you can just paste): {code}\\n"
               f"3. Sign in and click Accept/Continue.")
        subprocess.Popen(["osascript", "-e",
                          f'display dialog "{msg}" with title "RediNotes OneNote import" buttons {{"OK"}} default button "OK"'])
    except Exception:
        pass


def sign_in():
    if os.path.exists(TOKEN_FILE):
        try:
            with open(TOKEN_FILE) as f:
                tok = json.load(f)
            if tok.get("refresh_token"):
                new = post_form(AUTHORITY + "/token", {
                    "client_id": CLIENT_ID, "grant_type": "refresh_token",
                    "refresh_token": tok["refresh_token"], "scope": SCOPES})
                if "access_token" in new:
                    save_token(new)
                    return new
        except Exception:
            pass
    dc = post_form(AUTHORITY + "/devicecode", {"client_id": CLIENT_ID, "scope": SCOPES})
    if "user_code" not in dc:
        sys.exit("Microsoft refused the sign-in request: " + json.dumps(dc))
    log("SIGN-IN NEEDED:", dc.get("message"))
    show_code_on_screen(dc["user_code"], dc["verification_uri"])
    interval = int(dc.get("interval", 5))
    deadline = time.time() + int(dc.get("expires_in", 900))
    while time.time() < deadline:
        time.sleep(interval)
        tok = post_form(AUTHORITY + "/token", {
            "client_id": CLIENT_ID, "device_code": dc["device_code"],
            "grant_type": "urn:ietf:params:oauth:grant-type:device_code"})
        if "access_token" in tok:
            save_token(tok)
            log("Signed in.")
            return tok
        err = tok.get("error")
        if err == "authorization_pending":
            continue
        if err == "slow_down":
            interval += 5
            continue
        sys.exit("Sign-in failed: " + json.dumps(tok))
    sys.exit("Sign-in timed out. Run the import again to get a new code.")


class Graph:
    def __init__(self):
        self.tok = sign_in()

    def refresh(self):
        new = post_form(AUTHORITY + "/token", {
            "client_id": CLIENT_ID, "grant_type": "refresh_token",
            "refresh_token": self.tok.get("refresh_token", ""), "scope": SCOPES})
        if "access_token" not in new:
            self.tok = sign_in()
        else:
            save_token(new)
            self.tok = new

    def get(self, url, raw=False):
        if url.startswith("/"):
            url = GRAPH + url
        wait = 5
        for attempt in range(8):
            req = urllib.request.Request(url, headers={"Authorization": "Bearer " + self.tok["access_token"]})
            try:
                with urllib.request.urlopen(req, timeout=120) as r:
                    data = r.read()
                    time.sleep(0.4)
                    return (data, r.headers.get("Content-Type", "")) if raw else json.loads(data.decode())
            except urllib.error.HTTPError as e:
                if e.code == 401 and attempt < 2:
                    self.refresh()
                    continue
                if e.code in (429, 500, 502, 503, 504):
                    pause = int(e.headers.get("Retry-After") or wait)
                    log(f"  Microsoft asked us to slow down; waiting {pause}s…")
                    time.sleep(pause)
                    wait = min(wait * 2, 120)
                    continue
                raise
            except (urllib.error.URLError, TimeoutError):
                time.sleep(wait)
                wait = min(wait * 2, 120)
        raise RuntimeError("Gave up after repeated errors: " + url)

    def get_all(self, url):
        items = []
        while url:
            data = self.get(url)
            items.extend(data.get("value", []))
            url = data.get("@odata.nextLink")
        return items


# ---------------------------------------------------------------- page HTML → items

VOID = {"img", "br", "meta", "link", "hr", "input", "col", "area", "base", "wbr", "source"}


def px(style, key):
    m = re.search(r"(?:^|;)\s*" + key + r"\s*:\s*(-?[\d.]+)px", style or "")
    return float(m.group(1)) if m else None


class PageParser(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.title = ""
        self.blocks = []
        self.media = []
        self.cur = None
        self.cur_depth = None
        self.loose = None
        self.depth = 0
        self.in_title = False
        self.skip = 0
        self.links = []
        self.in_head = False
        self.skip_depth = None

    def target(self):
        if self.cur is not None:
            return self.cur
        if self.loose is None:
            self.loose = {"x": 48, "y": None, "w": 620, "parts": []}
            self.blocks.append(self.loose)
        return self.loose

    def lines_so_far(self, b):
        return "".join(b["parts"]).count("\n")

    def handle_starttag(self, tag, attrs):
        a = dict(attrs)
        if tag not in VOID:
            self.depth += 1
        if tag == "head":
            self.in_head = True
            return
        if tag == "title" and self.in_head:
            self.in_title = True
            return
        if tag in ("style", "script"):
            self.skip += 1
            return
        if self.skip or self.in_head or self.skip_depth is not None:
            return
        cls = (a.get("class") or "").split()
        if tag == "svg" or "title" in cls:
            # page title block and icon drawings are not content
            if tag not in VOID:
                self.skip_depth = self.depth
            return
        if a.get("role") == "checkbox":
            self.target()["parts"].append("☑" if a.get("aria-checked") == "true" else "☐")
            return
        style = a.get("style", "")
        absolute = "position:absolute" in style.replace(" ", "")
        if tag == "img":
            src = a.get("data-fullres-src") or a.get("src")
            if not src:
                return
            w = px(style, "width") or px(style, "max-width") or float(a.get("width") or 300)
            if absolute:
                x, y = px(style, "left") or 48, px(style, "top") or 120
            else:
                b = self.target()
                x = b["x"]
                y = (b["y"] or 0) + 22 * self.lines_so_far(b) + 30
            self.media.append({"kind": "image", "url": src, "x": x, "y": y, "w": w,
                               "type": a.get("data-fullres-src-type") or a.get("data-src-type") or "",
                               "title": a.get("alt") or ""})
            return
        if tag in ("object", "embed") and (a.get("data") or a.get("src")):
            b = self.cur
            x = px(style, "left") or (b["x"] if b else 48)
            y = px(style, "top") or (((b["y"] or 0) + 22 * self.lines_so_far(b) + 30) if b else None)
            url = a.get("data") or a.get("src")
            name = a.get("data-attachment") or urllib.parse.unquote(url.split("/")[-1]) or "Attachment"
            self.media.append({"kind": "attachment", "url": url, "x": x, "y": y, "w": 160,
                               "type": a.get("type") or "", "title": name})
            return
        if absolute and self.cur is None and tag not in VOID:
            self.cur = {"x": px(style, "left") or 48, "y": px(style, "top") or 120,
                        "w": px(style, "width") or px(style, "max-width") or 620, "parts": []}
            self.blocks.append(self.cur)
            self.cur_depth = self.depth
            return
        b = self.target()
        if tag == "br":
            b["parts"].append("\n")
        elif tag in ("p", "div", "tr", "h1", "h2", "h3", "h4", "h5", "h6", "table", "ul", "ol"):
            b["parts"].append("\n")
            tagname = a.get("data-tag", "")
            if "to-do:completed" in tagname:
                b["parts"].append("☑ ")
            elif "to-do" in tagname:
                b["parts"].append("☐ ")
        elif tag == "li":
            b["parts"].append("\n• ")
        elif tag in ("td", "th"):
            b["parts"].append("\t")
        elif tag == "a":
            self.links.append((a.get("href") or "", len(b["parts"]), b))

    def handle_endtag(self, tag):
        if self.skip_depth is not None and tag not in VOID:
            if self.depth == self.skip_depth:
                self.skip_depth = None
            self.depth -= 1
            return
        if tag == "head":
            self.in_head = False
        if tag == "title":
            self.in_title = False
        elif tag in ("style", "script"):
            self.skip = max(0, self.skip - 1)
        elif tag == "a" and self.links:
            href, start, b = self.links.pop()
            text = "".join(b["parts"][start:])
            if href.startswith("http") and href not in text:
                b["parts"].append(f" ({href})")
        if tag not in VOID:
            if self.cur is not None and self.depth == self.cur_depth:
                self.cur = None
                self.cur_depth = None
            self.depth -= 1

    def handle_data(self, data):
        if self.in_title:
            self.title += data
            return
        if self.skip or self.in_head or self.skip_depth is not None:
            return
        text = re.sub(r"\s+", " ", data)
        if not text.strip() and not self.target()["parts"]:
            return
        self.target()["parts"].append(text)


def clean_text(parts):
    t = "".join(parts)
    t = re.sub(r"[ \t]*\n[ \t]*", "\n", t)
    t = re.sub(r"\n{2,}", "\n", t)
    return t.strip()


# ---------------------------------------------------------------- RediNotes files

def safe_name(name, fallback="Untitled"):
    n = (name or "").strip().replace("/", "-").replace(":", "-")
    n = re.sub(r"\s+", " ", n)
    while n[:1] in (".", "_"):
        n = n[1:]
    return n[:80] or fallback


def unique_file(dir_, name):
    base, ext = os.path.splitext(name)
    candidate, n = name, 2
    while os.path.exists(os.path.join(dir_, candidate)):
        candidate = f"{base} {n}{ext}"
        n += 1
    return candidate


EXT = {"image/png": ".png", "image/jpeg": ".jpg", "image/jpg": ".jpg", "image/gif": ".gif",
       "image/bmp": ".bmp", "image/tiff": ".tiff", "image/webp": ".webp", "application/pdf": ".pdf"}


def text_height(text, width):
    chars = max(20, int(width / 8))
    lines = sum(max(1, -(-len(line) // chars)) for line in text.split("\n"))
    return lines * 22 + 40


def load_json(path, default):
    try:
        with open(path) as f:
            return json.load(f)
    except Exception:
        return default


def write_json(path, obj):
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(obj, f, indent=2, sort_keys=True, ensure_ascii=False)
    os.replace(tmp, path)


def page_bottom(items):
    bottom = 0
    for it in items:
        if it["kind"] == "file":
            h = it["width"] * 1.3 + 60
        elif it["kind"] == "text":
            h = text_height(it.get("text", ""), it["width"])
        else:
            h = 80
        bottom = max(bottom, it["y"] + h)
    return bottom


def ensure_shelf(name, order):
    d = os.path.join(ROOT, name)
    if not os.path.isdir(d):
        os.makedirs(d)
        write_json(os.path.join(d, ".shelf.json"), {"color": COLORS[order % len(COLORS)], "order": order})
    return d


def import_page(g, page, folder_dir, items):
    content, _ = g.get(f"/me/onenote/pages/{page['id']}/content", raw=True)
    p = PageParser()
    p.feed(content.decode("utf-8", errors="replace"))
    title = (page.get("title") or p.title or "Untitled page").strip()
    created = (page.get("createdDateTime") or "")[:10]

    top = page_bottom(items) + (60 if items else 20)
    ys = [b["y"] for b in p.blocks if b["y"] is not None] + [m["y"] for m in p.media if m["y"] is not None]
    min_y = min(ys) if ys else 0
    shift = top + 50 - min_y

    new = [{"id": str(uuid.uuid4()).upper(), "kind": "text", "x": 20.0, "y": float(top), "width": 520.0,
            "text": f"📄 {title}" + (f"   ({created})" if created else ""), "title": ""}]
    loose_y = None
    for b in p.blocks:
        text = clean_text(b["parts"])
        if not text:
            continue
        if b["y"] is None:
            loose_y = loose_y or (max([x["y"] for x in new]) + 60)
            y = loose_y
            loose_y += text_height(text, b["w"])
        else:
            y = b["y"] + shift
        width = max(220.0, min(float(b["w"]), 700.0))
        new.append({"id": str(uuid.uuid4()).upper(), "kind": "text", "x": max(0.0, float(b["x"])),
                    "y": float(y), "width": width, "text": text, "title": ""})

    for n, m in enumerate(p.media, 1):
        try:
            data, ctype = g.get(m["url"], raw=True)
        except Exception as e:
            log(f"    could not download a {m['kind']} on '{title}': {e}")
            continue
        ctype = (m["type"] or ctype or "").split(";")[0].strip().lower()
        if m["kind"] == "attachment":
            fname = safe_name(m["title"], "Attachment")
            label = os.path.splitext(fname)[0]
            width = 160.0
        else:
            url_ext = os.path.splitext(urllib.parse.unquote(m["url"].split("?")[0]))[1].lower()
            ext = url_ext if url_ext in (".png", ".jpg", ".jpeg", ".gif", ".bmp", ".tif", ".tiff", ".webp", ".heic") \
                else EXT.get(ctype, ".png")
            fname = safe_name(f"{title[:40]} picture {n}") + ext
            label = m["title"] or f"Picture {n}"
            width = max(120.0, min(float(m["w"]), 480.0))
        fname = unique_file(folder_dir, fname)
        if m["y"] is None:
            y = page_bottom(new) + 20
        else:
            y = m["y"] + shift
        with open(os.path.join(folder_dir, fname), "wb") as f:
            f.write(data)
        new.append({"id": str(uuid.uuid4()).upper(), "kind": "file", "x": max(0.0, float(m["x"])),
                    "y": float(y), "width": width, "text": "", "title": label, "fileName": fname})
    items.extend(new)
    return len(new) - 1


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--list", action="store_true", help="only count notebooks, sections and pages")
    ap.add_argument("--notebook", help="import only this notebook")
    args = ap.parse_args()

    os.makedirs(ROOT, exist_ok=True)
    g = Graph()
    sections = g.get_all("/me/onenote/sections?$expand=parentNotebook($select=displayName),"
                         "parentSectionGroup($select=displayName)")
    books = {}
    for s in sections:
        nb = (s.get("parentNotebook") or {}).get("displayName") or "OneNote"
        books.setdefault(nb, []).append(s)

    if args.list:
        total = 0
        for nb, secs in sorted(books.items()):
            log(f"Notebook: {nb}")
            for s in secs:
                group = (s.get("parentSectionGroup") or {}).get("displayName")
                pages = g.get_all(f"/me/onenote/sections/{s['id']}/pages?$select=id&$top=100")
                total += len(pages)
                log(f"   {('[' + group + '] ') if group else ''}{s.get('displayName')}: {len(pages)} pages")
        log(f"TOTAL: {len(books)} notebooks, {len(sections)} sections, {total} pages")
        return

    state = load_json(STATE_FILE, {"pages": {}})
    existing_shelves = len([d for d in os.listdir(ROOT) if os.path.isdir(os.path.join(ROOT, d))])
    done = skipped = failed = 0
    for order, (nb, secs) in enumerate(sorted(books.items())):
        if args.notebook and nb != args.notebook:
            continue
        shelf_dir = ensure_shelf(safe_name(nb), existing_shelves + order)
        log(f"Notebook '{nb}'")
        for s in secs:
            group = (s.get("parentSectionGroup") or {}).get("displayName")
            fname = safe_name(f"{group} - {s.get('displayName')}" if group else s.get("displayName"))
            folder_dir = os.path.join(shelf_dir, fname)
            os.makedirs(folder_dir, exist_ok=True)
            page_file = os.path.join(folder_dir, ".page.json")
            page_data = load_json(page_file, {"items": []})
            pages = g.get_all(f"/me/onenote/sections/{s['id']}/pages?$select=id,title,createdDateTime,order"
                              f"&pagelevel=true&$top=100")
            pages.sort(key=lambda p: p.get("order", 0))
            log(f"  Section '{s.get('displayName')}': {len(pages)} pages")
            for page in pages:
                if state["pages"].get(page["id"]):
                    skipped += 1
                    continue
                try:
                    n = import_page(g, page, folder_dir, page_data["items"])
                    write_json(page_file, page_data)
                    state["pages"][page["id"]] = True
                    write_json(STATE_FILE, state)
                    done += 1
                    log(f"    ✓ {page.get('title') or 'Untitled'} ({n} items)")
                except Exception as e:
                    failed += 1
                    log(f"    ✗ {page.get('title') or 'Untitled'}: {e}")
    log(f"DONE: imported {done} pages, skipped {skipped} already imported, {failed} failed")


if __name__ == "__main__":
    main()
