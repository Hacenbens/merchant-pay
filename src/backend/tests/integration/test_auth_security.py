"""Login throttling (429 + Retry-After) and login audit events."""

from sqlalchemy import select
from sqlalchemy.orm import Session

from app.db.models import AuditEventRow

LOGIN = "/api/v1/auth/login"


def test_sixth_failure_is_throttled_even_with_the_right_password(client):
    for _ in range(5):
        assert client.post(LOGIN, json={"email": "one@test.dz", "password": "bad"}).status_code == 401
    r = client.post(LOGIN, json={"email": "one@test.dz", "password": "pw-one"})
    assert r.status_code == 429
    assert 0 < int(r.headers["Retry-After"]) <= 900
    assert r.json()["code"] == "TooManyAttempts"
    # another account from the same IP is still allowed (IP limit is higher)
    assert client.post(LOGIN, json={"email": "two@test.dz", "password": "pw-two"}).status_code == 204


def test_successful_login_resets_counter_and_is_audited(client, seeded):
    for _ in range(4):
        client.post(LOGIN, json={"email": "one@test.dz", "password": "bad"})
    assert client.post(LOGIN, json={"email": "one@test.dz", "password": "pw-one"}).status_code == 204
    for _ in range(4):  # counter was reset: 4 more failures still do not throttle
        assert client.post(LOGIN, json={"email": "one@test.dz", "password": "bad"}).status_code == 401
    with Session(seeded) as s:
        events = s.scalars(select(AuditEventRow).where(AuditEventRow.action == "auth.login")).all()
        assert len(events) == 1 and events[0].actor_id is not None


def test_failures_survive_a_new_app_instance(client, seeded):
    """Counters live in the database: a second API instance (another replica, or the same pod after
    a restart) still sees the earlier failures."""
    from fastapi.testclient import TestClient
    from sqlalchemy.orm import sessionmaker

    from app.container import get_db, get_session_factory
    from app.main import create_app

    for _ in range(5):
        client.post(LOGIN, json={"email": "one@test.dz", "password": "bad"})
    other = create_app()
    factory = sessionmaker(bind=seeded, expire_on_commit=False)
    other.dependency_overrides[get_session_factory] = lambda: factory
    other.dependency_overrides[get_db] = client.app.dependency_overrides[get_db]
    with TestClient(other) as replica:
        assert replica.post(LOGIN, json={"email": "one@test.dz", "password": "pw-one"}).status_code == 429


def test_health_and_readiness(client):
    assert client.get("/health").json() == {"status": "ok"}
    assert client.get("/ready").json() == {"status": "ok", "database": "ok"}


def test_readiness_fails_without_a_database_but_liveness_does_not(client):
    from sqlalchemy import create_engine
    from sqlalchemy.orm import sessionmaker

    from app.container import get_session_factory

    dead = sessionmaker(bind=create_engine("sqlite:////nonexistent-dir/db.sqlite"))
    client.app.dependency_overrides[get_session_factory] = lambda: dead
    r = client.get("/ready")
    assert r.status_code == 503 and r.json()["database"] == "unreachable"
    assert client.get("/health").status_code == 200


def test_metrics_are_exposed_per_route_template(login):
    c = login()
    c.get("/api/v1/transactions/T1")
    body = c.get("/metrics").text
    assert 'handler="/api/v1/transactions/{transaction_id}"' in body
    assert "T1" not in body  # ids never become label values (unbounded cardinality)
