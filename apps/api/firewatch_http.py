"""HTTP plumbing for FireWatch: local-origin/host patterns, bounded JSON body reading, and the canonical outbound client factory."""

import json
import re

from fastapi import HTTPException
import httpx

from firewatch_config import research_proxy

# Origin header values accepted by local-workspace-only endpoints.
LOCAL_ORIGIN = re.compile(r"https?://(?:localhost|127\.0\.0\.1|\[::1\])(?::\d+)?")
# Host header values accepted by local-workspace-only endpoints (no scheme).
LOCAL_HOST = re.compile(r"(?:localhost|127\.0\.0\.1|\[::1\])(?::\d+)?")

FIREWATCH_USER_AGENT = "Mozilla/5.0 FireWatch/1.0"


async def body_for(request, feature, *, max_bytes=24000):
    """Read a JSON request body: 415 on wrong content type, 413 on oversize, 422 on non-object.

    ``feature`` names the operation in the error messages, e.g. "请提交 JSON 模拟策略".
    """
    if request.headers.get("content-type", "").split(";")[0].strip() != "application/json":
        raise HTTPException(415, f"请提交 JSON {feature}")
    raw = bytearray()
    async for block in request.stream():
        raw.extend(block)
        if len(raw) > max_bytes:
            raise HTTPException(413, f"{feature}过长")
    try:
        value = json.loads(raw)
        if not isinstance(value, dict):
            raise ValueError()
        return value
    except (ValueError, RecursionError) as exc:
        raise HTTPException(422, f"无法读取{feature}") from exc


def http_client(*, timeout=5.0, follow_redirects=False, trust_env=False, proxy=None, user_agent=None, headers=None):
    """Build an AsyncClient with the canonical defaults; keyword arguments override them.

    ``proxy`` is only passed when truthy; ``user_agent`` and ``headers`` are merged into
    one header dict (``user_agent`` wins on conflict).
    """
    kwargs = {"timeout": timeout, "follow_redirects": follow_redirects, "trust_env": trust_env}
    if proxy:
        kwargs["proxy"] = proxy
    merged_headers = dict(headers or {})
    if user_agent:
        merged_headers["User-Agent"] = user_agent
    if merged_headers:
        kwargs["headers"] = merged_headers
    return httpx.AsyncClient(**kwargs)


def research_client():
    """Research-side client: 5s timeout, no redirects, honors FIREWATCH_RESEARCH_PROXY."""
    return http_client(timeout=5, proxy=research_proxy())
