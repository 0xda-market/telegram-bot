FROM python:3.12-slim
WORKDIR /app
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
COPY worker.py probe.py ./
# One poll may wait for several OKX requests, and the worker answers one client at a time.
HEALTHCHECK --interval=15s --timeout=30s --start-period=30s --retries=4 CMD ["python3", "/app/probe.py"]
CMD ["python3", "/app/worker.py"]
