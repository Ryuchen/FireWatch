"""Canonical outbound HTTP client factory.

Every module that talks to a market-data provider, an LLM endpoint, or the research
bundle builds its httpx.AsyncClient here, so timeout policy, redirect policy, proxy
handling, and the FireWatch user agent have exactly one definition.
"""

import httpx

from firewatch_config import research_proxy

FIREWATCH_USER_AGENT = "Mozilla/5.0 FireWatch/1.0"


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
