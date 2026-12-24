"""Local library of instruction-only public Agent Skills."""
from typing import Any

from dataclasses import dataclass
from hashlib import sha256
import re
from urllib.parse import urlsplit

import httpx
import yaml
from fastapi import HTTPException, Request
from yaml.tokens import AliasToken, AnchorToken

from firewatch_agent import local_workbench, router
from firewatch_http import body_for, http_client
from firewatch_skills import catalog

MAX_BYTES = 64 * 1024
NAME = re.compile(r"[a-z0-9]+(?:-[a-z0-9]+)*")
PATH_PART = re.compile(r"[a-zA-Z0-9_.-]+")


def github_source(value):
    if not isinstance(value, str) or len(value) > 500:
        raise ValueError("请填写公开 GitHub 仓库中的 SKILL.md 链接。")
    url = urlsplit(value.strip())
    parts = url.path.strip("/").split("/")
    if (url.scheme != "https" or url.netloc not in {"github.com", "raw.githubusercontent.com"}
            or url.query or url.fragment or len(parts) < 4
            or parts[-1] != "SKILL.md"
            or any(not PATH_PART.fullmatch(part) or part in {".", ".."} for part in parts)):
        raise ValueError("请使用公开 GitHub 的 SKILL.md 文件链接。")
    if url.netloc == "github.com":
        if len(parts) < 5 or parts[2] != "blob":
            raise ValueError("请打开仓库里的 SKILL.md，再复制文件链接。")
        del parts[2]
    return "https://raw.githubusercontent.com/" + "/".join(parts)


async def fetch_skill(url):
    async with http_client(timeout=6) as client:
        async with client.stream("GET", url) as response:
            response.raise_for_status()
            data = bytearray()
            async for chunk in response.aiter_bytes(chunk_size=4096):
                if len(data) + len(chunk) > MAX_BYTES:
                    raise ValueError("SKILL.md 大小不能超过 64 KiB。")
                data.extend(chunk)
    return data.decode("utf-8-sig")


@dataclass(frozen=True)
class OpenSkill:
    id: str
    name: str
    summary: str
    version: str
    source: str | None
    license: str
    compatibility: str
    instructions: str
    enabled: bool = False
    max_symbols = 6

    @property
    def prompt(self):
        return f"使用 {self.name} 方法研究所选标的，列出证据、风险和下一步复核。"

    def title(self):
        return {"id": self.id, "name": self.name, "version": self.version}

    def entry(self, detail=False):
        return {**self.title(), "summary": self.summary, "prompt": self.prompt, "command": "/" + self.id,
                "enabled": bool(self.enabled), "source": self.source, "license": self.license, "compatibility": self.compatibility,
                "kind": "community", "requires_model": True, "max_symbols": self.max_symbols,
                **({"instructions": self.instructions} if detail else {})}


def parse_skill(text, source=None):
    if not isinstance(text, str):
        raise ValueError("请提交 UTF-8 编码的 SKILL.md。")
    try:
        encoded = text.encode("utf-8")
    except UnicodeEncodeError as exc:
        raise ValueError("请提交 UTF-8 编码的 SKILL.md。") from exc
    if len(encoded) > MAX_BYTES:
        raise ValueError("SKILL.md 大小不能超过 64 KiB。")
    text = text.removeprefix("\ufeff").replace("\r\n", "\n")
    header = re.fullmatch(r"---[ \t]*\n(.+?)\n---[ \t]*\n(.*)", text, flags=re.S)
    if not header or not header[2].strip() or "\x00" in text or len(header[1]) > 4000:
        raise ValueError("SKILL.md 需要 YAML 头部和技能说明正文。")
    try:
        if any(isinstance(token, (AliasToken, AnchorToken)) for token in yaml.scan(header[1])):
            raise ValueError("SKILL.md 的 YAML 头部请使用直接字段。")
        data = yaml.safe_load(header[1])
    except (yaml.YAMLError, RecursionError) as exc:
        raise ValueError("无法解析 SKILL.md 的 YAML 头部。") from exc
    if not isinstance(data, dict):
        raise ValueError("SKILL.md 头部须包含 name 和 description。")
    name, description = data.get("name"), data.get("description")
    if not isinstance(name, str) or len(name) > 64 or not NAME.fullmatch(name):
        raise ValueError("技能名须为 1–64 个小写字母、数字或连字符。")
    if not isinstance(description, str) or not 1 <= len(description.strip()) <= 1024:
        raise ValueError("description 须填写 1–1024 个字符。")
    optional = {}
    for key, limit in (("license", 256), ("compatibility", 500)):
        value = data.get(key, "")
        if not isinstance(value, str) or len(value) > limit:
            raise ValueError(f"请编辑 SKILL.md 的 {key} 字段。")
        optional[key] = value.strip()
    version = sha256(encoded).hexdigest()[:12]
    return OpenSkill("community-" + name, name, description.strip(), version, source,
                     optional["license"], optional["compatibility"], header[2].strip())


class SkillLibrary:
    def __init__(self, db, owner=""):
        self.db = db
        self.owner = owner
        with db:
            db.execute("""CREATE TABLE IF NOT EXISTS scoped_community_skills (
                owner TEXT NOT NULL, id TEXT NOT NULL, name TEXT NOT NULL, summary TEXT NOT NULL, version TEXT NOT NULL,
                source TEXT, license TEXT NOT NULL, compatibility TEXT NOT NULL, instructions TEXT NOT NULL,
                enabled INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(owner,id))""")
            db.execute("BEGIN IMMEDIATE")
            if db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='community_skills'").fetchone():
                db.execute("""INSERT OR IGNORE INTO scoped_community_skills
                    SELECT '',id,name,summary,version,source,license,compatibility,instructions,enabled FROM community_skills""")
                db.execute("ALTER TABLE community_skills RENAME TO legacy_community_skills")

    def all(self):
        return [OpenSkill(*row) for row in self.db.execute("""SELECT id,name,summary,version,source,license,
            compatibility,instructions,enabled FROM scoped_community_skills WHERE owner=? ORDER BY name""", (self.owner,))]

    def get(self, skill_id):
        row = self.db.execute("""SELECT id,name,summary,version,source,license,compatibility,instructions,enabled
            FROM scoped_community_skills WHERE owner=? AND id=?""", (self.owner, skill_id)).fetchone()
        return OpenSkill(*row) if row else None

    def active(self, skill_id):
        if not isinstance(skill_id, str) or not skill_id.startswith("community-"):
            return None
        skill = self.get(skill_id)
        return skill if skill and skill.enabled else None

    def add(self, skill):
        with self.db:
            existing = self.get(skill.id)
            if existing:
                raise HTTPException(409, "已导入同名技能。可在研究技能页查看。")
            if self.db.execute("SELECT COUNT(*) FROM scoped_community_skills WHERE owner=?", (self.owner,)).fetchone()[0] >= 50:
                raise HTTPException(409, "最多保存 50 个开源技能。")
            self.db.execute("""INSERT INTO scoped_community_skills
                (owner,id,name,summary,version,source,license,compatibility,instructions) VALUES (?,?,?,?,?,?,?,?,?)""",
                (self.owner, skill.id, skill.name, skill.summary, skill.version, skill.source, skill.license,
                 skill.compatibility, skill.instructions))
        return skill.entry(detail=True)

    def set_enabled(self, skill_id, enabled):
        with self.db:
            cursor = self.db.execute("UPDATE scoped_community_skills SET enabled=? WHERE owner=? AND id=?",
                                     (enabled, self.owner, skill_id))
            if not cursor.rowcount:
                raise HTTPException(404, "技能不存在。")
            return self.get(skill_id).entry(detail=True)

    def remove(self, skill_id):
        with self.db:
            if not self.db.execute("DELETE FROM scoped_community_skills WHERE owner=? AND id=?", (self.owner, skill_id)).rowcount:
                raise HTTPException(404, "技能不存在。")


@router.get("/skills", response_model=dict[str, Any])
def list_skills(request: Request):
    library = local_workbench(request).skill_library
    return {"items": [*({**skill, "enabled": True, "kind": "builtin"} for skill in catalog()),
                      *(skill.entry() for skill in library.all())]}


@router.post("/skills", status_code=201, response_model=dict[str, Any])
async def import_skill(request: Request):
    library = local_workbench(request).skill_library
    payload = await body_for(request, "技能导入", max_bytes=MAX_BYTES * 4 + 1024)
    try:
        if payload.keys() == {"url"}:
            url = github_source(payload["url"])
            return library.add(parse_skill(await fetch_skill(url), url))
        if payload.keys() == {"text"}:
            return library.add(parse_skill(payload["text"]))
        raise ValueError("请选择一个 SKILL.md 文件或填写 GitHub 链接。")
    except httpx.HTTPError as exc:
        raise HTTPException(502, "无法读取该 GitHub 文件，请确认仓库公开且链接仍有效。") from exc
    except ValueError as exc:
        raise HTTPException(422, str(exc)) from exc


@router.get("/skills/{skill_id}", response_model=dict[str, Any])
def read_skill(request: Request, skill_id: str):
    skill = local_workbench(request).skill_library.get(skill_id)
    if not skill:
        raise HTTPException(404, "技能不存在。")
    return skill.entry(detail=True)


@router.put("/skills/{skill_id}", response_model=dict[str, Any])
async def enable_skill(request: Request, skill_id: str):
    library = local_workbench(request).skill_library
    payload = await body_for(request, "技能设置")
    if payload.keys() != {"enabled"} or type(payload["enabled"]) is not bool:
        raise HTTPException(422, "请选择启用或停用。")
    return library.set_enabled(skill_id, payload["enabled"])


@router.delete("/skills/{skill_id}", status_code=204)
def remove_skill(request: Request, skill_id: str):
    local_workbench(request).skill_library.remove(skill_id)
