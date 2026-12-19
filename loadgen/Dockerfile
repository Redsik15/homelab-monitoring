FROM python:3.14.11-alpine
WORKDIR /app
COPY loadgen.py .
USER nobody
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
CMD ["python", "/app/loadgen.py"]
