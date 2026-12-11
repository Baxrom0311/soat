#!/usr/bin/env bash
# Throwaway Postgres + the REAL FastAPI server, with today's code, migrated to
# head (0014) -- which production is not. Port 8010 so it cannot collide with
# the containers already on this machine.
set -u
NET=soatnet
PGPW=soatscratch
docker network create $NET 2>/dev/null
docker rm -f soat-pg soat-api 2>/dev/null >/dev/null

echo "=== postgres ==="
docker run -d --name soat-pg --network $NET \
  -e POSTGRES_PASSWORD=$PGPW -e POSTGRES_DB=soat_scratch -e POSTGRES_USER=soat \
  postgres:16-alpine > /dev/null && echo "pg started"
for i in $(seq 1 60); do
  docker exec soat-pg pg_isready -U soat -d soat_scratch >/dev/null 2>&1 && { echo "pg ready"; break; }
  sleep 2
done

DBURL="postgresql+psycopg://soat:$PGPW@soat-pg:5432/soat_scratch"
echo "=== api ==="
docker run -d --name soat-api --network $NET -p 8010:8000 \
  -v "$HOME/soat-build:/srv" -v soat-pip:/root/.cache/pip \
  -w /srv/repo/server \
  -e DATABASE_URL="$DBURL" \
  -e JWT_SECRET=scratch-secret-not-production \
  -e ENVIRONMENT=development \
  python:3.12-slim \
  bash -lc 'set -e
    pip install -q -r requirements.txt
    echo "--- alembic ---"
    alembic upgrade head
    alembic current
    echo "--- seed ---"
    python /srv/seed.py
    exec uvicorn app.main:app --host 0.0.0.0 --port 8000' > /dev/null && echo "api starting"

for i in $(seq 1 150); do
  curl -fsS http://127.0.0.1:8010/api/v1/meta/version >/dev/null 2>&1 && { echo "API UP"; break; }
  sleep 3
done
echo "--- log ---"
docker logs soat-api 2>&1 | tail -25
