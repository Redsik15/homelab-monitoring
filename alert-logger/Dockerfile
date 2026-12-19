FROM python:3.14.11-alpine
WORKDIR /app
COPY app.py .
# Usuario sin privilegios; el contenedor corre además con el filesystem en solo lectura.
USER nobody
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
EXPOSE 9095
CMD ["python", "/app/app.py"]
