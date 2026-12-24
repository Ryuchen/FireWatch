"""Product Agent instructions and structured configuration for the local workbench."""
from typing import Any

import json
import re
from pathlib import Path

from fastapi import APIRouter, HTTPException, Request
from fastapi.responses import PlainTextResponse

from firewatch_accounts import research_preferences
from firewatch_models import LOCAL_HOST
from firewatch_http import body_for

router = APIRouter(prefix="/api/agent")
TEMPLATE = Path(__file__).resolve().parent / "Agent.md"
LIMIT = 520
DEFAULT_NAME = "FireWatch Agent"
PORTABLE_FORMAT = "firewatch-agent"
BLOCKS = (
    ("background", "B", "Background", "背景", (("context", "研究场景"), ("evidence", "可用证据"))),
    ("role", "R", "Role", "角色", (("identity", "研究职责"), ("boundaries", "行为边界"))),
    ("objective", "O", "Objective", "目标", (("selection", "选股与横评"), ("sessions", "盘前与盘后"))),
    ("key_results", "K", "Key Results", "关键结果", (("format", "输出结构"), ("criteria", "验收标准"))),
    ("evolve", "E", "Evolve", "迭代", (("review", "自检与修正"), ("follow_up", "后续验证"))),
)
FIELDS = {key: fields for key, *_, fields in BLOCKS}
STRUCTURE = re.compile(r"(?m)^ *(?:#{1,6}(?:\s|$)|```|~~~|>(?:\s|$)|[-+*]\s|\d{1,9}[.)]\s|[-*_]{3,}\s*$|[=-]+\s*$|</?[a-zA-Z])")
CONTROLS = re.compile(r"[\x00-\x08\x0b-\x1f\x7f\ud800-\udfff]")


class AgentValidation(ValueError):
    def __init__(self, message, field=None):
        super().__init__(message)
        self.field = field


def validate_prompt(value):
    if not isinstance(value, dict) or value.keys() != FIELDS.keys():
        raise AgentValidation("请填写全部五个 BROKE 区块。")
    result = {}
    for group, fields in FIELDS.items():
        if not isinstance(value[group], dict) or value[group].keys() != {key for key, _ in fields}:
            raise AgentValidation("区块字段不完整，请重新加载编辑器。")
        result[group] = {}
        for key, label in fields:
            raw = value[group][key]
            text = raw.replace("\r\n", "\n").strip() if isinstance(raw, str) else ""
            if not 1 <= len(text) <= LIMIT or CONTROLS.search(text) or STRUCTURE.search(text):
                raise AgentValidation(f"「{label}」须填写 1 至 {LIMIT} 字的纯文本段落。", f"{group}.{key}")
            result[group][key] = text
    return result


def section_heading(letter, title):
    return f"## {letter} — {title}"


def agent_name(value):
    name = value.strip() if isinstance(value, str) else ""
    if not 1 <= len(name) <= 60 or CONTROLS.search(name) or any(ch in name for ch in "\n\t"):
        raise AgentValidation("Agent 名称须填写 1 至 60 字。", "name")
    return name


def read_agent_document(document):
    parts = re.split(r"(?m)^(## [^\n]+)$", document)
    heading = re.fullmatch(r"# ([^\n]+)\s*", parts[0].strip())
    expected = [section_heading(letter, title) for _, letter, title, _, _ in BLOCKS]
    if not heading or parts[1::2] != expected:
        raise AgentValidation("请导入 FireWatch 导出的 BROKE Agent.md，或使用 Agent.json。")
    sections = dict(zip(expected, parts[2::2], strict=True))
    result = {}
    for group, letter, title, _, fields in BLOCKS:
        chunks = re.split(r"(?m)^### ([^\n]+)$", sections[section_heading(letter, title)])
        if chunks[0].strip() or chunks[1::2] != [label for _, label in fields]:
            raise AgentValidation("Agent.md 区块标题或字段不完整。")
        paragraphs = dict(zip(chunks[1::2], chunks[2::2], strict=True))
        result[group] = {key: paragraphs[label] for key, label in fields}
    return agent_name(heading[1]), validate_prompt(result)


def read_template():
    return read_agent_document(TEMPLATE.read_text(encoding="utf-8"))[1]


def import_agent(document):
    if not isinstance(document, str) or not document.strip() or len(document) > 24000:
        raise AgentValidation("请选择有效的 Agent.md 或 Agent.json 文件。")
    document = document.removeprefix("\ufeff").replace("\r\n", "\n").strip()
    if document.startswith("# "):
        name, prompt = read_agent_document(document)
    else:
        try:
            data = json.loads(document)
        except (ValueError, RecursionError) as exc:
            raise AgentValidation("无法读取 Agent 文件。") from exc
        if (not isinstance(data, dict) or data.keys() != {"format", "version", "name", "prompt"}
                or data["format"] != PORTABLE_FORMAT or type(data["version"]) is not int or data["version"] != 1):
            raise AgentValidation("Agent.json 的格式或版本不受支持。")
        name, prompt = agent_name(data["name"]), validate_prompt(data["prompt"])
    return {"name": name, "prompt": prompt}


def format_prompt(prompt, name=DEFAULT_NAME):
    parts = ["# " + name]
    for group, letter, title, _, fields in BLOCKS:
        parts.append(section_heading(letter, title))
        for key, label in fields:
            parts.extend((f"### {label}", prompt[group][key]))
    return "\n\n".join(parts) + "\n"


class AgentSettings:
    def __init__(self, db, owner=""):
        self.db = db
        self.owner = owner
        self.default = read_template()
        with db:
            db.execute("""CREATE TABLE IF NOT EXISTS agent_settings (
                singleton INTEGER PRIMARY KEY CHECK(singleton=1),
                revision INTEGER NOT NULL, prompt TEXT NOT NULL, name TEXT NOT NULL DEFAULT 'FireWatch Agent')""")
            if "name" not in {row[1] for row in db.execute("PRAGMA table_info(agent_settings)")}:
                db.execute("ALTER TABLE agent_settings ADD COLUMN name TEXT NOT NULL DEFAULT 'FireWatch Agent'")

            db.execute("""CREATE TABLE IF NOT EXISTS user_agent_settings (
                owner TEXT PRIMARY KEY, revision INTEGER NOT NULL, prompt TEXT NOT NULL, name TEXT NOT NULL)""")

    def saved(self):
        if self.owner:
            row = self.db.execute("SELECT revision,prompt,name FROM user_agent_settings WHERE owner=?", (self.owner,)).fetchone()
        else:
            row = self.db.execute("SELECT revision,prompt,name FROM agent_settings WHERE singleton=1").fetchone()
        return (row[0], json.loads(row[1]), row[2]) if row else (0, self.default, DEFAULT_NAME)

    def public(self):
        revision, prompt, name = self.saved()
        return {"revision": revision, "name": name, "default_name": DEFAULT_NAME, "prompt": prompt, "default": self.default, "limit": LIMIT,
                "blocks": [{"id": group, "letter": letter, "title": title, "label": label,
                            "fields": [{"id": key, "label": name} for key, name in fields]}
                           for group, letter, title, label, fields in BLOCKS]}

    def save(self, payload):
        revision = payload.get("revision")
        if (payload.keys() not in ({"revision", "prompt"}, {"revision", "prompt", "name"})
                or type(revision) is not int or not 0 <= revision < 2 ** 63 - 1):
            raise AgentValidation("配置版本无效，请重新加载编辑器。")
        prompt = validate_prompt(payload["prompt"])
        name = agent_name(payload["name"]) if "name" in payload else self.saved()[2]
        value = json.dumps(prompt, ensure_ascii=False)
        with self.db:
            if self.owner:
                self.db.execute("INSERT OR IGNORE INTO user_agent_settings VALUES(?,0,?,?)",
                                (self.owner, json.dumps(self.default, ensure_ascii=False), DEFAULT_NAME))
                updated = self.db.execute("""UPDATE user_agent_settings SET revision=revision+1,prompt=?,name=?
                    WHERE owner=? AND revision=?""", (value, name, self.owner, revision)).rowcount
            else:
                self.db.execute("INSERT OR IGNORE INTO agent_settings(singleton,revision,prompt) VALUES(1,0,?)",
                                (json.dumps(self.default, ensure_ascii=False),))
                updated = self.db.execute("UPDATE agent_settings SET revision=revision+1,prompt=?,name=? WHERE singleton=1 AND revision=?",
                                          (value, name, revision)).rowcount
            if not updated:
                raise HTTPException(409, "配置已在其他窗口更新。请重新打开设置以读取最新版本。")
        return self.public()

    def instructions(self):
        return self.snapshot()[1]

    def snapshot(self):
        revision, prompt, name = self.saved()
        return {"name": name, "revision": revision}, format_prompt(prompt, name)

    def portable(self):
        _, prompt, name = self.saved()
        return {"format": PORTABLE_FORMAT, "version": 1, "name": name, "prompt": prompt}


def local_workbench(request):
    host = request.headers.get("host", "")
    origin = request.headers.get("origin")
    if not LOCAL_HOST.fullmatch(host) or (origin and origin != f"{request.url.scheme}://{host}"):
        raise HTTPException(403, "仅接受本地工作台同源的 Agent 配置请求")
    return research_preferences(request)


@router.get("/prompt", response_model=dict[str, Any])
def get_prompt(request: Request):
    return local_workbench(request).agent_settings.public()


@router.get("/runtime", response_model=dict[str, Any])
def get_runtime(request: Request):
    state = local_workbench(request)
    agent, _ = state.agent_settings.snapshot()
    config = state.model_settings.current()
    return {"agent": agent, "route": config.route(agent), "provider_name": config.display_name}


@router.put("/prompt", response_model=dict[str, Any])
async def put_prompt(request: Request):
    settings = local_workbench(request).agent_settings
    try:
        return settings.save(await body_for(request, "Agent 配置"))
    except AgentValidation as exc:
        raise HTTPException(422, {"message": str(exc), "field": exc.field}) from exc


@router.get("/Agent.md", response_class=PlainTextResponse)
def download_prompt(request: Request):
    prompt = local_workbench(request).agent_settings.instructions()
    return PlainTextResponse(prompt, media_type="text/markdown",
                             headers={"Content-Disposition": 'attachment; filename="Agent.md"', "Cache-Control": "no-store"})


@router.get("/Agent.json")
def download_agent_json(request: Request):
    content = local_workbench(request).agent_settings.portable()
    return PlainTextResponse(json.dumps(content, ensure_ascii=False, indent=2) + "\n", media_type="application/json",
                             headers={"Content-Disposition": 'attachment; filename="Agent.json"', "Cache-Control": "no-store"})


@router.post("/prompt/import", response_model=dict[str, Any])
async def preview_agent_import(request: Request):
    local_workbench(request)
    payload = await body_for(request, "Agent 文件", max_bytes=64000)
    try:
        return import_agent(payload.get("document") if payload.keys() == {"document"} else None)
    except AgentValidation as exc:
        raise HTTPException(422, {"message": str(exc), "field": exc.field}) from exc
