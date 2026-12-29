# syntax=docker/dockerfile:1

# intern-task-app is stdlib-only Python: there is nothing to compile, vendor or
# pip-install. The build stage still earns its place - it byte-compiles the
# source, so a syntax error fails `docker build` instead of producing an image
# that crash-loops once Kubernetes starts it.
FROM python:3.12-slim AS build
WORKDIR /src
COPY app/app.py ./app.py
RUN python -m compileall -q app.py

# ---------------------------------------------------------------------------
FROM python:3.12-slim AS runtime

# app.py reads PORT and falls back to 5000. Pinning it here makes the port a
# documented contract instead of an implementation detail: this ENV, EXPOSE
# below, the Deployment's containerPort and probes, the Service targetPort and
# the Terraform app_port variable all say 5000.
ENV PORT=5000 \
    PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1

# Fixed uid/gid so the pod securityContext can pin the same numbers.
RUN groupadd --gid 10001 app \
 && useradd --uid 10001 --gid 10001 --no-create-home --shell /usr/sbin/nologin app

WORKDIR /app
COPY --from=build --chown=10001:10001 /src/app.py ./app.py

USER 10001:10001
EXPOSE 5000

# The slim image has no curl/wget, so the healthcheck uses the stdlib. It hits
# the same /healthz the Kubernetes probes use.
HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
  CMD ["python", "-c", "import os,urllib.request; urllib.request.urlopen('http://127.0.0.1:%s/healthz' % os.environ.get('PORT','5000'), timeout=2).read()"]

CMD ["python", "app.py"]
