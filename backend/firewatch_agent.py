"""Product Agent instructions and structured configuration for the local workbench."""

import json
import re
from pathlib import Path

from fastapi import APIRouter, HTTPException, Request
from fastapi.responses import PlainTextResponse

from firewatch_models import LOCAL_HOST
from firewatch_tracking import body_for

router = APIRouter(prefix="/api/agent")
TEMPLATE = Path(__file__).resolve().parents[1] / "Agent.md"
LIMIT = 520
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


def read_template():
    document = TEMPLATE.read_text(encoding="utf-8")
    parts = re.split(r"(?m)^(## [^\n]+)$", document)
    sections = dict(zip(parts[1::2], parts[2::2], strict=True))
    result = {}
    for group, letter, title, _, fields in BLOCKS:
        chunks = re.split(r"(?m)^### ([^\n]+)$", sections[section_heading(letter, title)])
        paragraphs = dict(zip(chunks[1::2], chunks[2::2], strict=True))
        result[group] = {key: paragraphs[label] for key, label in fields}
    return validate_prompt(result)


def format_prompt(prompt):
    parts = ["# FireWatch Agent"]
    for group, letter, title, _, fields in BLOCKS:
        parts.append(section_heading(letter, title))
        for key, label in fields:
            parts.extend((f"### {label}", prompt[group][key]))
    return "\n\n".join(parts) + "\n"


class AgentSettings:
    def __init__(self, db):
        self.db = db
        self.default = read_template()
        with db:
            db.execute("""CREATE TABLE IF NOT EXISTS agent_settings (
                singleton INTEGER PRIMARY KEY CHECK(singleton=1),
                revision INTEGER NOT NULL, prompt TEXT NOT NULL)""")

    def saved(self):
        row = self.db.execute("SELECT revision,prompt FROM agent_settings WHERE singleton=1").fetchone()
        return (row[0], json.loads(row[1])) if row else (0, self.default)

    def public(self):
        revision, prompt = self.saved()
        return {"revision": revision, "prompt": prompt, "default": self.default, "limit": LIMIT,
                "blocks": [{"id": group, "letter": letter, "title": title, "label": label,
                            "fields": [{"id": key, "label": name} for key, name in fields]}
                           for group, letter, title, label, fields in BLOCKS]}

    def save(self, payload):
        revision = payload.get("revision")
        if payload.keys() != {"revision", "prompt"} or type(revision) is not int or not 0 <= revision < 2 ** 63 - 1:
            raise AgentValidation("配置版本无效，请重新加载编辑器。")
        prompt = validate_prompt(payload["prompt"])
        value = json.dumps(prompt, ensure_ascii=False)
        with self.db:
            self.db.execute("INSERT OR IGNORE INTO agent_settings VALUES(1,0,?)",
                            (json.dumps(self.default, ensure_ascii=False),))
            updated = self.db.execute("UPDATE agent_settings SET revision=revision+1,prompt=? WHERE singleton=1 AND revision=?",
                                      (value, revision)).rowcount
            if not updated:
                raise HTTPException(409, "配置已在其他窗口更新。请重新打开设置以读取最新版本。")
        return self.public()

    def instructions(self):
        return format_prompt(self.saved()[1])


def local_workbench(request):
    host = request.headers.get("host", "")
    origin = request.headers.get("origin")
    if not LOCAL_HOST.fullmatch(host) or (origin and origin != f"{request.url.scheme}://{host}"):
        raise HTTPException(403, "仅接受本地工作台同源的 Agent 配置请求")
    return request.app.state


@router.get("/prompt")
async def get_prompt(request: Request):
    return local_workbench(request).agent_settings.public()


@router.put("/prompt")
async def put_prompt(request: Request):
    settings = local_workbench(request).agent_settings
    try:
        return settings.save(await body_for(request, "Agent 配置"))
    except AgentValidation as exc:
        raise HTTPException(422, {"message": str(exc), "field": exc.field}) from exc


@router.get("/Agent.md", response_class=PlainTextResponse)
async def download_prompt(request: Request):
    prompt = local_workbench(request).agent_settings.instructions()
    return PlainTextResponse(prompt, media_type="text/markdown",
                             headers={"Content-Disposition": 'attachment; filename="Agent.md"', "Cache-Control": "no-store"})
