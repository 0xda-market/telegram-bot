FROM python:3.12-slim
WORKDIR /app
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
COPY engine.py venue.py service.py worker.py probe.py ./
HEALTHCHECK --interval=10s --timeout=5s --start-period=30s --retries=4 CMD ["python3", "/app/probe.py"]
CMD ["python3", "/app/worker.py"]
