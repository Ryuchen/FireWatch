"""Read-only report discovery shared by the workbench, desktop client and skills."""
import asyncio
import hashlib
import json
import os
import re
import tempfile
import time
from pathlib import Path
from urllib.parse import urlsplit

import httpx
from typing import Any,  Annotated

from fastapi import APIRouter, Body, Query, Request, Response
from pydantic import StringConstraints

from firewatch_http import research_client

ROOT = Path(__file__).resolve().parents[2]
BUNDLE = ROOT / "research-index" / "reports.json"
REMOTE = "https://raw.githubusercontent.com/Ryuchen/FireWatch/main/research-index/reports.json"
TOKEN = re.compile(r"\[\[report:([a-f0-9]{24})\]\]")
router = APIRouter(prefix="/api/research-index")


def decode(raw):
    document = json.loads(raw)
    if document["version"] != 1 or not isinstance(document["items"], list) or not document["items"]:
        raise ValueError("Invalid report index")
    out = {}
    for row in document["items"]:
        url = urlsplit(row["url"])
        if (url.scheme != "https" or not url.hostname or url.username or url.password
                or url.hostname != urlsplit(row["listing"]).hostname
                or hashlib.sha256(row["url"].encode()).hexdigest()[:24] != row["id"]
                or "published" not in row or (row["published"] is not None and not isinstance(row["published"], str))
                or not all(isinstance(row.get(k), str) and row[k] for k in ("title", "institution", "region", "first_seen"))):
            raise ValueError("Invalid report record")
        out[row["id"]] = row
    return out


class ReportIndex:
    def __init__(self, cache=None):
        self.cache = cache
        self.items = decode(BUNDLE.read_bytes())
        self.source = "bundled"
        if cache and cache.exists():
            try:
                self.items.update(decode(cache.read_bytes()))
                self.source = "cached"
            except (OSError, ValueError, KeyError, TypeError):
                pass
        self.lock = asyncio.Lock()
        self.next_check = 0

    async def refresh(self):
        async with self.lock:
            if time.monotonic() < self.next_check:
                return
            try:
                async with research_client() as client, client.stream("GET", REMOTE) as response:
                    response.raise_for_status()
                    data = bytearray()
                    async for block in response.aiter_bytes():
                        data.extend(block)
                        if len(data) > 16_000_000:
                            raise ValueError("Index size limit")
                records = decode(data)
                self.items.update(records)
                self.source = "github"
                self.next_check = time.monotonic() + 1800
                if self.cache:
                    with tempfile.NamedTemporaryFile(dir=self.cache.parent, delete=False) as temp:
                        temp.write(data)
                    os.replace(temp.name, self.cache)
            except (httpx.HTTPError, ValueError, KeyError, TypeError, OSError):
                self.next_check = time.monotonic() + 90

    async def search(self, q="", institution="", limit=15, offset=0):
        await self.refresh()
        terms = q.casefold().split()
        rows = sorted(self.items.values(), key=lambda r: (r["published"] or r["first_seen"], r["id"]), reverse=True)
        matches = [r for r in rows if (not institution or r["institution"] == institution)
                   and all(term in " ".join((r["title"], r["institution"], r["region"])).casefold() for term in terms)]
        return {"items": matches[offset:offset+limit], "total": len(matches), "source": self.source,
                "institutions": sorted({r["institution"] for r in rows})}

    async def references(self, message):
        ids = list(dict.fromkeys(TOKEN.findall(message)))
        if not ids:
            return []
        if any(key not in self.items for key in ids):
            await self.refresh()
        if len(ids) > 8 or any(key not in self.items for key in ids):
            raise ValueError("Unknown report reference or too many reports")
        return [self.items[key] for key in ids]


def citation_rows(rows):
    return [{key: row[key] for key in ("id", "institution", "title", "url")} for row in rows]


@router.post("/resolve", response_model=list[dict[str, Any]])
async def resolve_citations(request: Request,
                            keys: Annotated[list[Annotated[str, StringConstraints(max_length=4096)]], Body(max_length=64)]):
    # Older chat records contain report tokens or bibliography URLs. Only look up known index entries.
    ids = dict.fromkeys(hashlib.sha256(key.encode()).hexdigest()[:24] if key.startswith("https://") else key for key in keys)
    index = request.app.state.report_index
    if any(key not in index.items for key in ids):
        await index.refresh()
    return citation_rows(index.items[key] for key in ids if key in index.items)


def without_references(message, refs):
    for ref in refs:
        message = message.replace(f"《{ref['title']}》[[report:{ref['id']}]]", "")
    return TOKEN.sub("", message).strip()


def bibliography(rows, zh=True):
    if not rows:
        return ""
    heading = "机构研报索引引用" if zh else "Institutional report references"
    lines = []
    for row in rows:
        title = re.sub(r"([\\\[\]])", r"\\\1", row["title"])
        lines.append(f"- [{title}](<{row['url']}>) · {row['institution']}")
    return "\n\n### " + heading + "\n\n" + "\n".join(lines)


@router.get("", response_model=dict[str, Any])
async def report_index(request: Request, response: Response, q: str = Query("", max_length=200),
                       institution: str = Query("", max_length=120),
                       limit: int = Query(15, ge=1, le=50), offset: int = Query(0, ge=0)):
    response.headers["Access-Control-Allow-Origin"] = "*"
    return await request.app.state.report_index.search(q, institution, limit, offset)
