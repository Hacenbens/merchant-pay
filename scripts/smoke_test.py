#!/usr/bin/env python3
"""Post-deploy smoke test: is the deployed app up, secure, and are the demo numbers right?

Run by the Jenkins pipeline after every deploy; a failure triggers `kubectl rollout undo`.
Standard library only (runs in a bare python:3.12-slim container).

    python3 scripts/smoke_test.py https://xxxx.execute-api.us-east-1.amazonaws.com            # up + headers + login
    python3 scripts/smoke_test.py https://xxxx.execute-api.us-east-1.amazonaws.com --demo     # + acceptance numbers

--demo needs the seeded demo data (make seed) and checks the figures of docs/demo_runbook.md.
The demo accounts and password are the synthetic ones from app/seed (not real credentials).
"""

from __future__ import annotations

import argparse
import http.cookiejar
import json
import sys
import time
import urllib.error
import urllib.request

DEMO_PASSWORD = "demo1234"  # synthetic seed accounts (app/seed/reset.py)
FAILURES: list[str] = []


def check(name: str, ok: bool, detail: str = "") -> None:
    print(f"  {'PASS' if ok else 'FAIL'}  {name}{f'  ({detail})' if detail else ''}")
    if not ok:
        FAILURES.append(name)


class Client:
    def __init__(self, base: str) -> None:
        self.base = base.rstrip("/")
        self.opener = urllib.request.build_opener(
            urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))

    def call(self, method: str, path: str, body: dict | None = None):
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(self.base + path, data=data, method=method,
                                     headers={"content-type": "application/json"})
        try:
            with self.opener.open(req, timeout=15) as r:
                raw = r.read()
                return r.status, dict(r.headers), (json.loads(raw) if raw and
                                                   r.headers.get_content_type() == "application/json"
                                                   else raw)
        except urllib.error.HTTPError as e:
            return e.code, dict(e.headers), e.read()

    def get(self, path: str):
        return self.call("GET", path)

    def login(self, email: str) -> int:
        return self.call("POST", "/api/v1/auth/login", {"email": email, "password": DEMO_PASSWORD})[0]


def wait_until_up(base: str, seconds: int) -> None:
    deadline = time.time() + seconds
    while True:
        try:
            status, _, _ = Client(base).get("/")
            if status == 200:
                return
        except OSError:
            pass
        if time.time() > deadline:
            check("app answers", False, f"no 200 on / within {seconds}s")
            return
        time.sleep(3)


def basics(base: str) -> None:
    print("Basics")
    c = Client(base)
    status, headers, body = c.get("/")
    check("app shell served", status == 200 and b'id="root"' in body, f"HTTP {status}")
    h = {k.lower(): v for k, v in headers.items()}
    check("CSP header", "script-src 'self'" in h.get("content-security-policy", ""))
    check("nosniff header", h.get("x-content-type-options") == "nosniff")
    status, headers, _ = c.get("/api/v1/merchant/me")
    check("API refuses anonymous", status == 401, f"HTTP {status}")
    h = {k.lower(): v for k, v in headers.items()}
    check("API responses not cacheable", h.get("cache-control") == "no-store", h.get("cache-control", ""))
    # nginx only forwards /api/: /metrics falls back to the app shell, never the API's metrics.
    status, _, body = c.get("/metrics")
    check("/metrics not exposed publicly", b"http_request" not in (body or b""), f"HTTP {status}")


def demo(base: str) -> None:
    print("Demo acceptance (docs/demo_runbook.md)")
    one, two = Client(base), Client(base)
    check("demo login", one.login("demo@merchantpay.test") == 204)
    check("demo2 login", two.login("demo2@merchantpay.test") == 204)
    m1 = one.get("/api/v1/merchant/me")[2]["merchant"]["merchant_id"]
    m2 = two.get("/api/v1/merchant/me")[2]["merchant"]["merchant_id"]
    check("tenant isolation: each user sees its own merchant", (m1, m2) == ("M-DEMO-01", "M-DEMO-02"),
          f"{m1} / {m2}")
    some_tx = one.get("/api/v1/transactions?size=1")[2]["items"][0]["transaction_id"]
    check("tenant isolation: demo2 cannot read demo's transaction",
          two.get(f"/api/v1/transactions/{some_tx}")[0] == 404)

    period = "date_from=2026-11-07&date_to=2026-11-20"
    dash = one.get(f"/api/v1/analytics/dashboard?{period}")[2]
    gross = dash["kpis"]["gross_collected"]["centimes"]
    total, page = 0, 1
    while True:
        r = one.get(f"/api/v1/transactions?{period}&status=accepted&size=100&page={page}")[2]
        total += sum(x["amount"]["centimes"] for x in r["items"])
        if page * 100 >= r["total"]:
            break
        page += 1
    check("dashboard accepted total == sum of ledger rows", gross == total == 25135650,
          f"{gross} vs {total}")
    check("statuses kept separate",
          [s["status"] for s in dash["kpis"]["by_status"]] == ["accepted", "declined", "cancelled", "refunded"])

    alerts = {a["rule_code"]: a for a in one.get("/api/v1/alerts?state=open")[2]["items"]}
    drop = alerts.get("COLLECTION_DROP")
    check("collection-drop alert on the demo merchant",
          drop is not None and round(drop["delta_pct"], 3) == -0.509)
    spike = alerts.get("DECLINE_SPIKE")
    check("decline-spike alert shows denominator and baseline",
          spike is not None and "10 / 74" in spike["explanation"] and "6 / 148" in spike["explanation"])

    body = {"baseline_from": "2026-10-22", "baseline_to": "2026-11-20", "volume_growth": 0.15}
    a = one.call("POST", "/api/v1/simulations/growth", body)[2]
    b = one.call("POST", "/api/v1/simulations/growth", body)[2]
    delta = a["projection"]["projected_collection"]["centimes"] - a["baseline"]["gross_collection"]["centimes"]
    check("+15% simulation reproducible with assumptions",
          a == b and a["assumptions"]["volume_growth"] == 0.15 and delta == 12559476, f"delta {delta}")


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    p.add_argument("base_url")
    p.add_argument("--demo", action="store_true", help="also check the seeded demo figures")
    p.add_argument("--wait", type=int, default=60, help="seconds to wait for the app to answer")
    args = p.parse_args()
    print(f"Smoke test: {args.base_url}")
    wait_until_up(args.base_url, args.wait)
    if not FAILURES:
        basics(args.base_url)
        if args.demo:
            demo(args.base_url)
    print(f"\n{'FAILED: ' + ', '.join(FAILURES) if FAILURES else 'All checks passed.'}")
    return 1 if FAILURES else 0


if __name__ == "__main__":
    sys.exit(main())
