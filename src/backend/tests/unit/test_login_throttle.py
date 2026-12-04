import pytest
from sqlalchemy import create_engine, func, select
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import StaticPool

from app.contexts.identity.infrastructure.login_throttle import LoginThrottle
from app.db.base import Base
from app.db.models import LoginFailureRow


class Clock:
    def __init__(self) -> None:
        self.now = 1000.0

    def __call__(self) -> float:
        return self.now


@pytest.fixture
def factory():
    eng = create_engine("sqlite+pysqlite:///:memory:", connect_args={"check_same_thread": False},
                        poolclass=StaticPool)
    Base.metadata.create_all(eng)
    yield sessionmaker(bind=eng, expire_on_commit=False)
    eng.dispose()


def test_blocks_after_max_failures_and_reopens_after_window(factory):
    clock = Clock()
    t = LoginThrottle(factory, max_per_account=3, max_per_ip=100, window_seconds=60, clock=clock)
    for _ in range(3):
        assert t.retry_after("A@x.dz", "1.1.1.1") is None
        t.record_failure("A@x.dz", "1.1.1.1")
        clock.now += 1
    assert t.retry_after(" a@x.dz ", "1.1.1.1") == 57  # normalised email; oldest failure at 1000, now 1003
    assert t.retry_after("a@x.dz", "2.2.2.2") is None  # other IP unaffected
    clock.now = 1000 + 60
    assert t.retry_after("a@x.dz", "1.1.1.1") is None  # oldest failure expired


def test_success_resets_account_but_not_ip_counter(factory):
    t = LoginThrottle(factory, max_per_account=2, max_per_ip=3, window_seconds=60, clock=Clock())
    t.record_failure("a@x.dz", "ip")
    t.record_failure("a@x.dz", "ip")
    assert t.retry_after("a@x.dz", "ip") is not None
    t.reset("a@x.dz", "ip")
    assert t.retry_after("a@x.dz", "ip") is None
    t.record_failure("b@x.dz", "ip")  # 3rd failure from this IP -> IP limit reached
    assert t.retry_after("c@x.dz", "ip") is not None


def test_replicas_share_one_counter(factory):
    """The reason for the database store: N API replicas must not mean N times the attempts."""
    clock = Clock()
    replicas = [LoginThrottle(factory, max_per_account=5, window_seconds=900, clock=clock)
                for _ in range(3)]
    for i in range(5):  # the load balancer spreads the attempts over the replicas
        replicas[i % 3].record_failure("a@x.dz", "1.1.1.1")
    assert all(r.retry_after("a@x.dz", "1.1.1.1") is not None for r in replicas)
    replicas[0].reset("a@x.dz", "1.1.1.1")  # a success on one replica clears it for all
    assert all(r.retry_after("a@x.dz", "1.1.1.1") is None for r in replicas)


def test_a_restart_does_not_clear_the_counter(factory):
    clock = Clock()
    for _ in range(5):
        LoginThrottle(factory, clock=clock).record_failure("a@x.dz", "ip")
    assert LoginThrottle(factory, clock=clock).retry_after("a@x.dz", "ip") is not None


def test_expired_rows_are_pruned_on_the_next_failure(factory):
    clock = Clock()
    t = LoginThrottle(factory, window_seconds=60, clock=clock)
    t.record_failure("a@x.dz", "ip")  # 2 rows: account key + IP key
    clock.now += 61
    t.record_failure("b@x.dz", "ip2")
    with factory() as s:
        assert s.scalar(select(func.count()).select_from(LoginFailureRow)) == 2  # only the new ones
