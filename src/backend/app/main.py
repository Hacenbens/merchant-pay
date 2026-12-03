from fastapi import APIRouter, Depends, FastAPI
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse
from prometheus_client import CollectorRegistry, GCCollector, PlatformCollector, ProcessCollector
from prometheus_fastapi_instrumentator import Instrumentator
from sqlalchemy import text
from sqlalchemy.exc import SQLAlchemyError
from sqlalchemy.orm import sessionmaker

from app.config import get_settings
from app.container import get_session_factory
from app.contexts.alerts.api.router import router as alerts_router
from app.contexts.analytics.api.router import collections_router, insights_router
from app.contexts.analytics.api.router import router as analytics_router
from app.contexts.customers.api.router import router as customers_router
from app.contexts.identity.api.router import router as identity_router
from app.contexts.ledger.api.router import router as ledger_router
from app.contexts.loyalty.api.router import router as loyalty_router
from app.contexts.simulation.api.router import router as simulation_router
from app.shared.api.errors import register_error_handlers


def create_app() -> FastAPI:
    settings = get_settings()
    app = FastAPI(title="Merchant Pay API", version="0.1.0",
                  docs_url="/api/docs", openapi_url="/api/openapi.json")
    app.add_middleware(CORSMiddleware, allow_origins=settings.cors_origins,
                       allow_credentials=True, allow_methods=["*"], allow_headers=["*"])
    register_error_handlers(app)

    api = APIRouter(prefix="/api/v1")
    api.include_router(identity_router)
    api.include_router(ledger_router)
    api.include_router(analytics_router)
    api.include_router(collections_router)
    api.include_router(insights_router)
    api.include_router(alerts_router)
    api.include_router(simulation_router)
    api.include_router(customers_router)
    api.include_router(loyalty_router)
    app.include_router(api)

    @app.get("/health", tags=["ops"])
    def health() -> dict[str, str]:
        """Liveness: the process answers. Never touches the database, so a database outage does
        not make Kubernetes restart every API pod (restarting would not fix the database)."""
        return {"status": "ok"}

    @app.get("/ready", tags=["ops"], responses={503: {"description": "Database unreachable"}})
    def ready(factory: sessionmaker = Depends(get_session_factory)):
        """Readiness: the pod can serve requests. Failing takes it out of the load balancer."""
        try:
            with factory() as s:
                s.execute(text("SELECT 1"))
        except SQLAlchemyError:
            return JSONResponse({"status": "unavailable", "database": "unreachable"}, status_code=503)
        return {"status": "ok", "database": "ok"}

    # Prometheus metrics per route template (/api/v1/transactions/{transaction_id}, not per id).
    # /metrics is scraped inside the cluster only: nginx never forwards it to the internet.
    # One registry per app (not the process-global one), so app instances never share counters.
    registry = CollectorRegistry()
    GCCollector(registry=registry)
    PlatformCollector(registry=registry)
    ProcessCollector(registry=registry)
    Instrumentator(should_group_status_codes=False, registry=registry,
                   excluded_handlers=["/health", "/ready", "/metrics"]).instrument(app).expose(
        app, include_in_schema=False)
    return app


app = create_app()
