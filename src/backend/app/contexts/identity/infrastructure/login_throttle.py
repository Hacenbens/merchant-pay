"""Sliding-window throttle for failed logins, stored in the database (shared by every API replica).

Two limits, both counting FAILED attempts only:
- per (email, client IP): slows password guessing against one account;
- per client IP: slows spraying one password across many accounts.
A successful login clears the (email, IP) counter.

Why the database: with several API replicas behind a load balancer, a per-process counter would
multiply the limit by the number of replicas and reset on every deploy. Postgres is already
there, so every replica reads and writes the same `login_failures` table.

Each call runs in its OWN short transaction (from `session_factory`), not the request's: a failed
login raises, which rolls the request transaction back, and the failure must still be recorded.
Check-then-record is not atomic across replicas, so a burst of parallel requests can overshoot the
limit by a few attempts; that is acceptable for a throttle (it is not an authorisation check).
"""

from __future__ import annotations

import math
import time
from collections.abc import Callable

from sqlalchemy import delete, func, select
from sqlalchemy.orm import Session, sessionmaker

from app.db.models import LoginFailureRow


class LoginThrottle:
    def __init__(self, session_factory: sessionmaker[Session], max_per_account: int = 5,
                 max_per_ip: int = 20, window_seconds: int = 900,
                 clock: Callable[[], float] = time.time) -> None:
        # Wall-clock epoch seconds (not monotonic): the value is compared across processes.
        self._factory = session_factory
        self._limits = {"acct": max_per_account, "ip": max_per_ip}
        self._window = window_seconds
        self._clock = clock

    @staticmethod
    def _keys(email: str, ip: str) -> dict[str, str]:
        return {"acct": f"acct:{email.strip().lower()}|{ip}", "ip": f"ip:{ip}"}

    def retry_after(self, email: str, ip: str) -> int | None:
        """Seconds until the next attempt is allowed, or None if allowed now."""
        now = self._clock()
        cutoff = now - self._window
        waits = []
        with self._factory() as s:
            for kind, key in self._keys(email, ip).items():
                count, oldest = s.execute(
                    select(func.count(), func.min(LoginFailureRow.failed_at))
                    .where(LoginFailureRow.key == key, LoginFailureRow.failed_at > cutoff)
                ).one()
                if count >= self._limits[kind]:
                    waits.append(oldest + self._window - now)
        return max(1, math.ceil(max(waits))) if waits else None

    def record_failure(self, email: str, ip: str) -> None:
        now = self._clock()
        with self._factory() as s, s.begin():
            # Expired rows are useless: prune them here so the table stays small without a cron job.
            s.execute(delete(LoginFailureRow).where(LoginFailureRow.failed_at <= now - self._window))
            s.add_all(LoginFailureRow(key=key, failed_at=now) for key in self._keys(email, ip).values())

    def reset(self, email: str, ip: str) -> None:
        with self._factory() as s, s.begin():
            s.execute(delete(LoginFailureRow).where(LoginFailureRow.key == self._keys(email, ip)["acct"]))
