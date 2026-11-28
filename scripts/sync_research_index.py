"""Collect bibliographic metadata from official publication lists; never download report bodies."""
import hashlib
import json
import re
import sys
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import urljoin, urlsplit, urlunsplit
from urllib.request import Request, urlopen
from xml.etree import ElementTree

INDEX = Path(__file__).resolve().parents[1] / "research-index" / "reports.json"
# Path allowlists exclude navigation, products and unrelated links.
SOURCES = [
    ("AQR Capital Management", "美国", "https://www.aqr.com/Insights", r"/Insights/Research/[^/]+/[^/]+/?"),
    ("Oaktree Capital Management", "美国", "https://www.oaktreecapital.com/insights/memos", r"/insights/memo/[^/]+/?"),
    ("Amundi Investment Institute", "法国", "https://research-center.amundi.com/", r"/article/[^/]+/?"),
    ("GIC", "新加坡", "https://www.gic.com.sg/thinkspace/", r"/thinkspace/(?:macro-outlook|portfolio-construction|long-term-investing)/[^/]+/?"),
    ("香港金融管理局", "中国香港", "https://www.hkma.gov.hk/eng/data-publications-and-research/research/research-memorandums/",
     r"/media/eng/publication-and-research/research/research-memorandums/\d{4}/[^/]+\.pdf"),
    ("Bank for International Settlements", "瑞士", "https://www.bis.org/doclist/bis_fsi_publs.rss", r"/(?:publications/[^/]+|(?:publ|papers|bcbs|cpmi|fsi|statistics)/.+\.htm)"),
]


class Links(HTMLParser):
    def __init__(self):
        super().__init__()
        self.rows = []
        self.url = None
        self.parts = []

    def handle_starttag(self, tag, attrs):
        if tag == "a":
            self.url = dict(attrs).get("href")
            self.parts = []

    def handle_data(self, data):
        if self.url:
            self.parts.append(data)

    def handle_endtag(self, tag):
        if tag == "a" and self.url:
            self.rows.append((self.url, " ".join(" ".join(self.parts).split()), None))
            self.url = None


def parse(source, data):
    institution, region, listing, pattern = source
    if listing.endswith(".rss"):
        rows = []
        for item in ElementTree.fromstring(data).findall(".//{*}item"):
            stamp = item.findtext("{*}date")
            rows.append((item.findtext("{*}link") or "", item.findtext("{*}title") or "",
                         datetime.fromisoformat(stamp.replace("Z", "+00:00")).date().isoformat() if stamp else None))
    else:
        parser = Links()
        parser.feed(data.decode("utf-8", "replace"))
        rows = parser.rows
    found = {}
    for href, title, published in rows:
        url = urlsplit(urljoin(listing, href))
        if url.scheme != "https" or url.netloc != urlsplit(listing).netloc or not re.fullmatch(pattern, url.path, re.I):
            continue
        if institution.startswith("Amundi"):
            # Cards contain marketing copy. Use only standalone title links that match the article slug.
            slug_words = set(re.findall(r"[a-z0-9]+", url.path.split("/")[-1].lower()))
            words = set(re.findall(r"[a-z0-9]+", title.lower()))
            if len(words & slug_words) < max(2, len(slug_words) * .65) or len(title.split()) > len(slug_words) + 5:
                continue
        if not 5 <= len(title.strip()) <= 400:
            continue
        link = urlunsplit((url.scheme, url.netloc, url.path, "", ""))
        key = hashlib.sha256(link.encode()).hexdigest()[:24]
        found[key] = dict(id=key, institution=institution, region=region, title=title.strip(), url=link,
                          published=published, listing=listing)
    if not found:
        raise ValueError("no publication links matched")
    return found


def collect(source):
    try:
        req = Request(source[2], headers={"User-Agent": "Mozilla/5.0 (compatible; FireWatch Research Index)"})
        with urlopen(req, timeout=35) as response:
            data = response.read(4_000_001)
        if len(data) > 4_000_000:
            raise ValueError("listing exceeds size limit")
        return source[0], parse(source, data), None
    except Exception as error:
        return source[0], {}, str(error)


def main():
    old = json.loads(INDEX.read_text())["items"] if INDEX.exists() else []
    items = {row["id"]: row for row in old}
    failures = []
    with ThreadPoolExecutor(max_workers=4) as pool:
        for name, results, error in pool.map(collect, SOURCES):
            if error:
                failures.append(name)
                print(f"{name}: {error}", file=sys.stderr)
            for key, row in results.items():
                row["first_seen"] = items.get(key, {}).get("first_seen", datetime.now(timezone.utc).date().isoformat())
                items[key] = row
            print(f"{name}: {len(results)}")
    if len(failures) == len(SOURCES):
        return 1
    ordered = sorted(items.values(), key=lambda row: (row["published"] or row["first_seen"], row["id"]), reverse=True)
    temp = INDEX.with_suffix(".tmp")
    temp.write_text(json.dumps({"version": 1, "items": ordered}, ensure_ascii=False, indent=2) + "\n")
    temp.replace(INDEX)
    return int(bool(failures))


if __name__ == "__main__":
    sys.exit(main())
