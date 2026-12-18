# Stage 1: Minimal builder (copy/verify files)
FROM python:3.12-slim AS builder
WORKDIR /build
COPY app.py .

# Stage 2: Hardened runtime
FROM python:3.12-slim

# Patch OS-level CVEs reported by Trivy
RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get upgrade -y --no-install-recommends \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /app

# Create non-root user (UID 10001)
RUN groupadd -g 10001 appgroup && \
    useradd -u 10001 -g appgroup -s /sbin/nologin -M appuser

COPY --from=builder --chown=10001:10001 /build/app.py .

USER 10001
EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
  CMD python3 -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8080/health')" || exit 1

CMD ["python3", "app.py"]
