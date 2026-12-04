"""Application settings, read from environment variables (see /.env.example)."""

from datetime import date
from functools import lru_cache
from ipaddress import IPv4Network, IPv6Network
from pathlib import Path
from typing import Literal

from pydantic import model_validator
from pydantic_settings import BaseSettings, SettingsConfigDict

_parents = Path(__file__).resolve().parents
REPO_ROOT = _parents[3] if len(_parents) > 3 else Path("/")  # in Docker, DATA_DIR env is used


DEV_JWT_SECRET = "dev-only-insecure-secret-change-me-in-env"


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_file=(".env", "../../.env"), extra="ignore")

    database_url: str = "postgresql+psycopg://merchantpay:merchantpay@localhost:5433/merchantpay"
    # "prod" turns the checks in _refuse_unsafe_prod_config on: the API will not start without them.
    app_env: Literal["dev", "prod"] = "dev"
    jwt_secret: str = DEV_JWT_SECRET
    jwt_ttl_minutes: int = 480
    cookie_secure: bool = False
    cors_origins: list[str] = ["http://localhost:5173"]
    data_dir: Path = REPO_ROOT / "data"
    timezone: str = "Africa/Algiers"
    # DEMO_TODAY freezes the clock (and therefore the alert windows) for a reproducible demo.
    demo_today: date | None = None
    # Client IP for the login throttle. The header is only believed when the direct peer is one of
    # these proxies (our nginx); anyone else could send it to dodge the limit. Empty = peer address.
    trusted_proxies: list[IPv4Network | IPv6Network] = []
    client_ip_header: str = "X-Client-IP"

    @model_validator(mode="after")
    def _refuse_unsafe_prod_config(self) -> "Settings":
        if self.app_env != "prod":
            return self
        problems = []
        if self.jwt_secret == DEV_JWT_SECRET or len(self.jwt_secret) < 32:
            problems.append("JWT_SECRET must be set to a random value of at least 32 characters")
        if not self.cookie_secure:
            problems.append("COOKIE_SECURE must be true (HTTPS is terminated by API Gateway)")
        if problems:
            raise ValueError("unsafe production configuration: " + "; ".join(problems))
        return self


@lru_cache
def get_settings() -> Settings:
    return Settings()
