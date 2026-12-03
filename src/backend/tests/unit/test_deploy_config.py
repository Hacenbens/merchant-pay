"""Deployment safety: client IP behind proxies, and the production config guard."""

from ipaddress import ip_network

import pytest
from pydantic import ValidationError
from starlette.requests import Request

from app.config import DEV_JWT_SECRET, Settings
from app.shared.api.client_ip import client_ip

NGINX_POD = "10.0.12.34"
PROXIES = [ip_network("10.0.0.0/16")]


def _request(peer: str, headers: dict[str, str] | None = None) -> Request:
    raw = [(k.lower().encode(), v.encode()) for k, v in (headers or {}).items()]
    return Request({"type": "http", "client": (peer, 5000), "headers": raw})


def _settings(**kw) -> Settings:
    return Settings(trusted_proxies=PROXIES, **kw)


def test_header_from_our_proxy_gives_the_viewer_ip():
    assert client_ip(_request(NGINX_POD, {"X-Client-IP": "41.200.1.7"}), _settings()) == "41.200.1.7"
    assert client_ip(_request(NGINX_POD, {"X-Client-IP": "2001:db8::7"}), _settings()) == "2001:db8::7"


def test_header_from_anyone_else_is_ignored():
    """Otherwise an attacker could rotate a fake IP on every request and never be throttled."""
    req = _request("203.0.113.9", {"X-Client-IP": "1.2.3.4"})
    assert client_ip(req, _settings()) == "203.0.113.9"


def test_garbage_header_falls_back_to_the_peer():
    assert client_ip(_request(NGINX_POD, {"X-Client-IP": "not-an-ip"}), _settings()) == NGINX_POD


def test_ports_and_lists_are_tolerated():
    s = _settings()
    assert client_ip(_request(NGINX_POD, {"X-Client-IP": "41.200.1.7:443"}), s) == "41.200.1.7"
    assert client_ip(_request(NGINX_POD, {"X-Client-IP": "[2001:db8::7]:443"}), s) == "2001:db8::7"
    assert client_ip(_request(NGINX_POD, {"X-Client-IP": "41.200.1.7, 10.0.0.1"}), s) == "41.200.1.7"


def test_without_trusted_proxies_the_header_is_never_used():
    req = _request("203.0.113.9", {"X-Client-IP": "1.2.3.4"})
    assert client_ip(req, Settings(trusted_proxies=[])) == "203.0.113.9"


def test_prod_refuses_the_dev_secret_and_insecure_cookies():
    with pytest.raises(ValidationError) as e:
        Settings(app_env="prod", jwt_secret=DEV_JWT_SECRET, cookie_secure=False)
    assert "JWT_SECRET" in str(e.value) and "COOKIE_SECURE" in str(e.value)
    with pytest.raises(ValidationError):
        Settings(app_env="prod", jwt_secret="short", cookie_secure=True)


def test_prod_accepts_a_real_secret_and_dev_stays_permissive():
    Settings(app_env="prod", jwt_secret="x" * 32, cookie_secure=True)
    Settings(app_env="dev", jwt_secret=DEV_JWT_SECRET, cookie_secure=False)
