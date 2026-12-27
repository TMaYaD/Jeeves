#!/usr/bin/env bash
# Run the real Jeeves server on a macOS CI runner, for the checks that sync
# through it (#1440): Postgres and Redis from Homebrew, the backend from this
# checkout with its default settings (backend/app/config.py).
#
# Usage: infra/ci/sync-server.sh start|stop
#   start  the first time on a runner, installs and starts Postgres and Redis
#          and creates the database. Every time, brings the schema up to date,
#          runs the backend on port 8000 and waits for /health.
#   stop   ends the backend only, so the data is there at the next start.
#
# Needs uv on PATH.
#
# Exit status: 0 on success, 1 on failure, 2 when called wrongly or outside CI.
#
# Written for the bash 3.2 that macOS ships.
set -euo pipefail

if [ "$#" -ne 1 ] || { [ "$1" != "start" ] && [ "$1" != "stop" ]; }; then
  echo "usage: $0 start|stop" >&2
  exit 2
fi
if [ "${CI:-}" != "true" ]; then
  echo "This installs services and creates a database: it runs only where CI=true." >&2
  exit 2
fi

# The major version infra/docker-compose.yml runs. Homebrew's `redis` formula
# follows the current release, which is the major compose runs too.
postgres_formula="postgresql@19"

backend_dir="$(cd "$(dirname "$0")/../../backend" && pwd)"
state_dir="${RUNNER_TEMP:-/tmp}/jeeves-sync-server"
database_ready="${state_dir}/database-ready"
server_pid_file="${state_dir}/backend.pid"
server_log="${state_dir}/backend.log"
health_url="http://localhost:8000/health"

fail() {
  echo "::error::$1"
  if [ -f "$server_log" ]; then
    echo "--- the backend's log ---"
    tail -100 "$server_log"
  fi
  exit 1
}

# Each probe is bounded, or a listener that never answers would outlast the
# deadline around it.
server_is_healthy() { curl -fsS -m 5 -o /dev/null "$health_url" 2>/dev/null; }

set_up_services() {
  brew install "$postgres_formula" redis
  local postgres_bin
  postgres_bin="$(brew --prefix "$postgres_formula")/bin"

  # macOS Postgres refuses to start without a locale.
  export LC_ALL=en_US.UTF-8
  # A data directory of our own, so nothing the runner image holds is in play.
  "${postgres_bin}/initdb" -D "${state_dir}/postgres" --encoding=UTF8 >/dev/null
  "${postgres_bin}/pg_ctl" -D "${state_dir}/postgres" -w \
    -l "${state_dir}/postgres.log" -o "-h localhost -p 5432" start
  "${postgres_bin}/psql" -h localhost -p 5432 -d postgres -v ON_ERROR_STOP=1 \
    -c "CREATE ROLE jeeves LOGIN PASSWORD 'jeeves'"
  "${postgres_bin}/createdb" -h localhost -p 5432 -O jeeves jeeves

  redis-server --port 6379 --bind 127.0.0.1 ::1 --daemonize yes \
    --dir "$state_dir" --logfile "${state_dir}/redis.log"

  : >"$database_ready"
}

start() {
  mkdir -p "$state_dir"
  if server_is_healthy; then
    fail "Something already answers ${health_url}."
  fi
  if [ ! -f "$database_ready" ]; then
    set_up_services
  fi

  cd "$backend_dir"
  uv sync --locked
  uv run --no-sync python -m app.migrate
  # The environment's own uvicorn, so the process to stop is the server itself.
  # No nohup: macOS's refuses to run without a console, and the background job
  # of a script like this one outlives it anyway.
  .venv/bin/uvicorn app.main:app --host localhost --port 8000 \
    >"$server_log" 2>&1 </dev/null &
  echo "$!" >"$server_pid_file"

  local deadline=$((SECONDS + 60))
  until server_is_healthy; do
    kill -0 "$(cat "$server_pid_file")" 2>/dev/null || fail "The backend ended while starting."
    [ "$SECONDS" -lt "$deadline" ] || fail "The backend did not answer ${health_url} in 60 seconds."
    sleep 1
  done
  echo "The server answers ${health_url}."
}

stop() {
  [ -f "$server_pid_file" ] || fail "No backend was started."
  local server_pid
  server_pid="$(cat "$server_pid_file")"
  kill "$server_pid" 2>/dev/null || fail "The backend was not running."
  local deadline=$((SECONDS + 30))
  while kill -0 "$server_pid" 2>/dev/null; do
    [ "$SECONDS" -lt "$deadline" ] || fail "The backend would not stop."
    sleep 1
  done
  rm -f "$server_pid_file"
  # A backend that still answers would turn an offline check into an online one.
  if server_is_healthy; then
    fail "Something still answers ${health_url}."
  fi
  echo "The backend has stopped."
}

"$1"
