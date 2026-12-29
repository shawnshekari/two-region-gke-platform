"""Distributed tracing and profiling.

Trace IDs are always created and passed between services, so that logs can be connected
even locally. Traces are only sent to Google Cloud when TRACE_EXPORTER says so.
"""

import logging

from fastapi import FastAPI
from opentelemetry import trace
from opentelemetry.instrumentation.fastapi import FastAPIInstrumentor
from opentelemetry.sdk.resources import Resource
from opentelemetry.sdk.trace import TracerProvider
from opentelemetry.sdk.trace.export import BatchSpanProcessor
from opentelemetry.sdk.trace.sampling import TraceIdRatioBased

from service_common.settings import CommonSettings

logger = logging.getLogger(__name__)


def configure_tracing(app: FastAPI, settings: CommonSettings) -> None:
    """Create a trace for each request and pass its ID on to other services."""
    provider = TracerProvider(
        resource=Resource.create(
            {
                "service.name": settings.service_name,
                "service.version": settings.app_version,
                "k8s.cluster.name": settings.cluster_name,
            }
        ),
        # The decision depends only on the trace ID, so both services agree on it. Following
        # the caller's choice instead would let the load balancer switch tracing off.
        sampler=TraceIdRatioBased(settings.trace_sample_ratio),
    )
    if settings.trace_exporter == "google_cloud":
        # Imported here because it looks for Google credentials.
        from opentelemetry.exporter.cloud_trace import CloudTraceSpanExporter

        provider.add_span_processor(
            BatchSpanProcessor(
                CloudTraceSpanExporter(project_id=settings.google_cloud_project or None)
            )
        )
    trace.set_tracer_provider(provider)
    FastAPIInstrumentor.instrument_app(app, excluded_urls="health/live,health/ready")


def start_profiler(settings: CommonSettings) -> None:
    """Start Cloud Profiler if it is switched on.

    A profiler problem is logged but does not stop the service, because serving customers
    matters more than collecting profiles.
    """
    if not settings.profiler_enabled:
        return
    try:
        import googlecloudprofiler

        googlecloudprofiler.start(
            service=settings.service_name,
            service_version=settings.app_version,
            project_id=settings.google_cloud_project or None,
        )
        logger.info("Cloud Profiler started")
    except Exception:
        logger.exception("Cloud Profiler could not start, so there will be no profiles")
