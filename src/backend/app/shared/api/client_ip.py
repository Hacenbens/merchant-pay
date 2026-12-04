"""The real client IP, for the login throttle, behind API Gateway -> load balancer -> nginx."""

from ipaddress import ip_address

from fastapi import Request

from app.config import Settings


def _strip_port(value: str) -> str:
    """'1.2.3.4', '1.2.3.4:5678', '[2001:db8::1]:5678' or '2001:db8::1' -> bare address."""
    value = value.strip()
    if value.startswith("["):
        return value[1:value.find("]")]
    if value.count(":") == 1:
        return value.split(":", 1)[0]
    return value


def client_ip(request: Request, settings: Settings) -> str:
    peer = request.client.host if request.client else "unknown"
    header = request.headers.get(settings.client_ip_header)
    if not header or not settings.trusted_proxies:
        return peer
    try:
        if not any(ip_address(peer) in net for net in settings.trusted_proxies):
            return peer  # header sent by someone other than our proxy: ignore it
        # First hop if a list slipped through; validate so garbage never becomes a throttle key.
        return str(ip_address(_strip_port(header.split(",")[0])))
    except ValueError:
        return peer
