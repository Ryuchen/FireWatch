"""Local model preferences and streaming provider adapters."""
from typing import Any

from dataclasses import dataclass
import json
import os
from pathlib import Path
import re
from tempfile import NamedTemporaryFile
from urllib.parse import urlsplit

from fastapi import APIRouter, HTTPException, Request
import httpx

from firewatch_accounts import research_preferences
from firewatch_config import openai_api_key, openai_model
from firewatch_http import LOCAL_HOST, http_client

router = APIRouter(prefix="/api/model-settings")
PRESETS = {
    "openai": {"name": "OpenAI", "base_url": "https://api.openai.com/v1", "requires_key": True},
    "deepseek": {"name": "DeepSeek", "base_url": "https://api.deepseek.com", "requires_key": True},
    "ollama": {"name": "Ollama", "base_url": "http://127.0.0.1:11434", "requires_key": False},
    "custom": {"name": "自定义（OpenAI 兼容）", "base_url": "", "requires_key": False},
}


def preset_id(provider):
    return "custom" if re.fullmatch(r"custom-[0-9a-f]{32}", provider) else provider


def endpoint(value):
    if not isinstance(value, str) or not 1 <= len(value) <= 500 or any(ch.isspace() for ch in value):
        raise ValueError("请输入有效的 HTTP 或 HTTPS 接口地址")
    try:
        url = urlsplit(value)
        has_details = url.username is not None or url.password is not None or url.query or url.fragment
        concrete_path = url.path.rstrip("/").endswith(("/models", "/chat/completions", "/responses", "/api/tags", "/api/chat"))
        valid = url.scheme in ("http", "https") and url.hostname and not has_details and not concrete_path
        if not valid or url.port == 0 or re.search(r"[\x00-\x1f\x7f\\?#]", value):
            raise ValueError()
        return str(httpx.URL(value)).rstrip("/")
    except (ValueError, httpx.InvalidURL) as exc:
        raise ValueError("请输入 API 根地址，移除凭据、参数及具体接口路径") from exc


def string(value, limit, label):
    if not isinstance(value, str) or len(value) > limit or re.search(r"[\x00-\x1f\x7f]", value):
        raise ValueError(f"{label}格式无效")
    return value.strip()


@dataclass(frozen=True)
class ModelConfig:
    provider: str
    base_url: str = ""
    model: str = ""
    key: str = ""
    label: str = ""

    @property
    def display_name(self):
        return self.label or PRESETS[preset_id(self.provider)]["name"]

    @property
    def headers(self):
        return {"Authorization": "Bearer " + self.key} if self.key else {}

    def route(self, agent):
        return {"provider": self.provider, "model": self.model, "base_url": self.base_url,
                "agent_revision": agent["revision"] if self.model else None}


class ModelSettings:
    def __init__(self, path=None, *, use_environment=True):
        self.path = Path(path) if path else None
        self.use_environment = use_environment
        self.active = None
        self.profiles = {}
        if self.path and self.path.is_file():
            try:
                data = json.loads(self.path.read_text(encoding="utf-8"))
                for provider, record in data["profiles"].items():
                    if preset_id(provider) in PRESETS:
                        base = endpoint(record["base_url"])
                        self.profiles[provider] = ModelConfig(provider, base, string(record["model"], 200, "模型"),
                                                              string(record["key"], 500, "API 密钥"),
                                                              string(record.get("label", ""), 80, "连接名称"))
                if data.get("active") in self.profiles:
                    self.active = data["active"]
            except (ValueError, TypeError, AttributeError, KeyError, OSError):
                self.profiles.clear()

    def profile(self, provider):
        if provider in self.profiles:
            return self.profiles[provider]
        preset = PRESETS[preset_id(provider)]
        key = openai_api_key() if self.use_environment and provider == "openai" else ""
        model = openai_model() if key else ""
        return ModelConfig(provider, preset["base_url"], model, key)

    def current(self):
        # 研究正文只由已配置的大模型产出；没有可用连接时由对话层提示模型不可用。
        return self.profile(self.active or "openai")

    def public(self):
        providers = dict.fromkeys((*PRESETS, *self.profiles))
        return {"active": self.current().provider, "providers": [
            {"id": provider, **PRESETS[preset_id(provider)], "name": config.display_name, "label": config.label,
             "saved_url": config.base_url, "model": config.model, "has_key": bool(config.key)}
            for provider in providers for config in (self.profile(provider),)
        ]}

    def draft(self, body, *, require_model=False):
        provider = body.get("provider")
        if not isinstance(provider, str) or preset_id(provider) not in PRESETS:
            raise ValueError("请选择模型服务商")
        base = endpoint(body.get("base_url"))
        stored = self.profile(provider)
        key = string(body.get("api_key", ""), 500, "API 密钥")
        if not key and body.get("clear_key") is not True and stored.base_url == base:
            key = stored.key
        if key and (not key.isascii() or any(ch.isspace() for ch in key)):
            raise ValueError("API 密钥格式无效")
        if PRESETS[preset_id(provider)]["requires_key"] and not key:
            raise ValueError("请输入此接口地址的 API 密钥")
        model = string(body.get("model", ""), 200, "模型")
        if require_model and not model:
            raise ValueError("请选择或输入模型 ID")
        label = string(body.get("label", stored.label), 80, "连接名称") if preset_id(provider) == "custom" else ""
        if require_model and provider.startswith("custom-") and not label:
            raise ValueError("请输入自定义模型的连接名称")
        return ModelConfig(provider, base, model, key, label)

    def save(self, config):
        profiles = {**self.profiles, config.provider: config}
        if self.path:
            self.path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
            temp = None
            try:
                with NamedTemporaryFile(mode="w", encoding="utf-8", dir=self.path.parent, delete=False) as file:
                    temp = Path(file.name)
                    json.dump({"active": config.provider, "profiles": {key: vars(value) for key, value in profiles.items()}}, file)
                os.replace(temp, self.path)
            finally:
                if temp:
                    temp.unlink(missing_ok=True)
        self.profiles, self.active = profiles, config.provider


def local_settings(request):
    host = request.headers.get("host", "")
    origin = request.headers.get("origin")
    if not LOCAL_HOST.fullmatch(host) or (origin and origin != f"{request.url.scheme}://{host}"):
        raise HTTPException(403, "仅接受本地工作台同源的模型配置请求")

    return research_preferences(request).model_settings


async def config_body(request):
    if request.headers.get("content-type", "").split(";", 1)[0].strip().lower() != "application/json":
        raise HTTPException(415, "请提交 JSON 模型配置")
    data = bytearray()
    async for part in request.stream():
        data.extend(part)
        if len(data) > 4096:
            raise HTTPException(413, "模型配置超过长度限制")
    try:
        body = json.loads(data)
        if not isinstance(body, dict):
            raise ValueError()
        return body
    except (ValueError, RecursionError) as exc:
        raise HTTPException(422, "无法读取模型配置") from exc


def model_client():
    return http_client(timeout=httpx.Timeout(45, connect=5))


async def list_models(client, config):
    path = "/api/tags" if config.provider == "ollama" else "/models"
    async with client.stream("GET", config.base_url + path, headers=config.headers, timeout=10) as response:
        response.raise_for_status()
        raw = bytearray()
        async for chunk in response.aiter_bytes():
            raw.extend(chunk)
            if len(raw) > 1024 * 1024:
                raise ValueError("模型列表过大")
        doc = json.loads(raw)
    records = doc.get("models" if config.provider == "ollama" else "data") if isinstance(doc, dict) else None
    if not isinstance(records, list):
        raise ValueError("服务商返回的模型列表格式不兼容")
    field = "name" if config.provider == "ollama" else "id"
    return sorted({row[field] for row in records if isinstance(row, dict) and isinstance(row.get(field), str)
                   and row[field].strip() and len(row[field]) <= 200 and not re.search(r"[\x00-\x1f\x7f]", row[field])})


def apply_reasoning_effort(payload, config, effort):
    if effort in (None, ""):
        return payload
    if effort not in ("low", "medium", "high"):
        raise ValueError("推理强度仅支持 low、medium 或 high")
    if config.provider == "openai":
        payload["reasoning"] = {"effort": effort}
    elif config.provider == "ollama":
        payload["think"] = effort
    else:
        payload["reasoning_effort"] = effort
    return payload


async def stream_model(client, config, instructions, content, *, ranked_review=False, reasoning_effort=None):
    if config.provider == "openai":
        path = "/responses"
        payload = {"model": config.model, "stream": True, "store": False, "instructions": instructions,
                   "input": content, "max_output_tokens": 2200}
    else:
        path = "/api/chat" if config.provider == "ollama" else "/chat/completions"
        payload = {"model": config.model, "stream": True,
                   "messages": [{"role": "system", "content": instructions}, {"role": "user", "content": content}]}
        if ranked_review and preset_id(config.provider) == "custom":
            payload["max_tokens"] = 1200
        if config.provider == "ollama":
            payload["options"] = {"num_predict": 2200}

    apply_reasoning_effort(payload, config, reasoning_effort)
    async with client.stream("POST", config.base_url + path, headers=config.headers, json=payload) as response:
        response.raise_for_status()
        async for line in response.aiter_lines():
            if config.provider != "ollama":
                if not line.startswith("data:"):
                    continue
                line = line[5:].strip()
                if line == "[DONE]" and config.provider != "openai":
                    return
            if not line.strip():
                continue
            event = json.loads(line)
            if not isinstance(event, dict) or event.get("error"):
                raise ValueError("model stream error")
            if config.provider == "openai":
                kind = event.get("type")
                if kind == "response.completed":
                    return
                if kind in ("response.failed", "response.incomplete", "error"):
                    raise ValueError("model stream interrupted")
                part = event.get("delta") if kind == "response.output_text.delta" else None
            elif config.provider == "ollama":
                part = (event.get("message") or {}).get("content")
            else:
                choice = (event.get("choices") or [{}])[0]
                part = (choice.get("delta") or {}).get("content")
            if isinstance(part, str) and part:
                yield part
            if config.provider == "ollama" and event.get("done") is True:
                return
    raise ValueError("model stream ended before completion")


@router.get("", response_model=dict[str, Any])
def get_settings(request: Request):
    return local_settings(request).public()


@router.put("", response_model=dict[str, Any])
async def save_settings(request: Request):
    settings = local_settings(request)
    try:
        settings.save(settings.draft(await config_body(request), require_model=True))
    except ValueError as exc:
        raise HTTPException(422, str(exc)) from exc
    except OSError as exc:
        raise HTTPException(500, "无法保存本机模型配置") from exc
    return settings.public()


@router.put("/active/{provider}", response_model=dict[str, Any])
def activate_connection(provider: str, request: Request):
    settings = local_settings(request)
    if provider not in PRESETS and provider not in settings.profiles:
        raise HTTPException(404, "模型连接不存在")
    profile = settings.profile(provider)
    if not profile.model:
        raise HTTPException(422, "请先在设置中保存模型")
    try:
        settings.save(profile)
    except OSError as exc:
        raise HTTPException(500, "无法保存当前模型连接") from exc
    return settings.public()


@router.post("/models", response_model=dict[str, Any])
async def discover_models(request: Request):
    settings = local_settings(request)
    try:
        config = settings.draft(await config_body(request))
    except ValueError as exc:
        raise HTTPException(422, str(exc)) from exc
    try:
        async with model_client() as client:
            return {"models": await list_models(client, config)}
    except httpx.HTTPStatusError as exc:
        hint = "，请检查 API 密钥或服务权限" if exc.response.status_code in (401, 403) else ""
        raise HTTPException(502, f"模型接口返回 HTTP {exc.response.status_code}{hint}") from exc
    except (httpx.HTTPError, ValueError) as exc:
        raise HTTPException(502, "无法读取模型列表，请检查服务是否运行及接口地址") from exc
