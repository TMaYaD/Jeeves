#!/usr/bin/env bash
# Run the real Jeeves server on a macOS, Windows or Linux CI runner, for the
# checks that sync through it (#1440, #1473, #1466): the backend from this
# checkout, with its default settings (backend/app/config.py) over Postgres and
# Redis.
#   macOS    Postgres and Redis from Homebrew.
#   Windows  the Postgres the runner image holds, and, as Redis has no Windows
#            build, fakeredis's server from the backend's dev dependencies.
#            Run from Git Bash.
#   Linux    the Postgres and Redis already on ports 5432 and 6379: the job's
#            services.
#
# Usage: infra/ci/sync-server.sh start|stop
#   start  the first time on a runner, installs and starts Postgres and Redis
#          and creates the database. Every time, brings the schema up to date,
#          runs the backend on port 8000 and waits for /health.
#   stop   ends the backend only, so the data is there at the next start.
#
# Needs uv on PATH, and on Windows PGBIN, which GitHub's images set.
#
# Exit status: 0 on success, 1 on failure, 2 when called wrongly or outside CI.
#
# Written for the bash 3.2 that macOS ships, and for Git Bash.
set -euo pipefail

if [ "$#" -ne 1 ] || { [ "$1" != "start" ] && [ "$1" != "stop" ]; }; then
  echo "usage: $0 start|stop" >&2
  exit 2
fi
if [ "${CI:-}" != "true" ]; then
  echo "This installs services and creates a database: it runs only where CI=true." >&2
  exit 2
fi

on_windows=false
on_linux=false
case "$(uname -s)" in
  MINGW* | MSYS*) on_windows=true ;;
  Linux) on_linux=true ;;
esac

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

set_up_database() {
  # "$1" holds Postgres's programs.
  # A data directory of our own, so nothing the runner image holds is in play.
  "$1/initdb" -D "${state_dir}/postgres" -U postgres --encoding=UTF8 >/dev/null
  # Everything pg_ctl writes goes to files: the server inherits its handles, and
  # a step would wait on them for as long as the server runs.
  "$1/pg_ctl" -D "${state_dir}/postgres" -w \
    -l "${state_dir}/postgres.log" -o "-h localhost -p 5432" start \
    >"${state_dir}/pg_ctl.log" 2>&1 </dev/null ||
    fail "Postgres did not start: $(cat "${state_dir}/pg_ctl.log" "${state_dir}/postgres.log")"
  "$1/psql" -h localhost -p 5432 -U postgres -d postgres -v ON_ERROR_STOP=1 \
    -c "CREATE ROLE jeeves LOGIN PASSWORD 'jeeves'"
  "$1/createdb" -h localhost -p 5432 -U postgres -O jeeves jeeves
}

set_up_macos_services() {
  brew install "$postgres_formula" redis
  local postgres_bin
  postgres_bin="$(brew --prefix "$postgres_formula")/bin"

  # macOS Postgres refuses to start without a locale.
  export LC_ALL=en_US.UTF-8
  set_up_database "$postgres_bin"

  redis-server --port 6379 --bind 127.0.0.1 ::1 --daemonize yes \
    --dir "$state_dir" --logfile "${state_dir}/redis.log"
}

# After `uv sync`: fakeredis comes from the backend's environment.
set_up_windows_services() {
  [ -n "${PGBIN:-}" ] || fail "PGBIN does not say where Postgres is."
  set_up_database "$(cygpath -u "$PGBIN")"

  "${backend_dir}/.venv/Scripts/python" -c \
    'from fakeredis import TcpFakeServer; TcpFakeServer(("127.0.0.1", 6379)).serve_forever()' \
    >"${state_dir}/redis.log" 2>&1 </dev/null &
}

start() {
  mkdir -p "$state_dir"
  if server_is_healthy; then
    fail "Something already answers ${health_url}."
  fi
  cd "$backend_dir"
  if "$on_windows"; then
    # watchfiles has no Windows wheel for the backend's Python, and only
    # `--reload` uses it.
    uv sync --locked --extra dev --no-install-package watchfiles
    # RESP3: over RESP2, fakeredis's server answers a missing key with an error.
    export REDIS_URL="redis://127.0.0.1:6379/0?protocol=3"
  else
    uv sync --locked
  fi
  if ! "$on_linux" && [ ! -f "$database_ready" ]; then
    if "$on_windows"; then
      set_up_windows_services
    else
      set_up_macos_services
    fi
    : >"$database_ready"
  fi
  uv run --no-sync python -m app.migrate
  # The environment's own uvicorn, so the process to stop is the server itself.
  # No nohup: macOS's refuses to run without a console, and the background job
  # of a script like this one outlives it anyway.
  local executables=".venv/bin"
  if "$on_windows"; then
    executables=".venv/Scripts"
  fi
  "${executables}/uvicorn" app.main:app --host localhost --port 8000 \
    >"$server_log" 2>&1 </dev/null &
  echo "$!" >"$server_pid_file"

  local deadline=$((SECONDS + 60))
  until server_is_healthy; do
    kill -0 "$(cat "$server_pid_file")" 2>/dev/null || fail "The backend ended while starting."
    [ "$SECONDS" -lt "$deadline" ] || fail "The backend did not answer ${health_url} in 60 seconds."
    sleep 1
  done
  if "$on_windows"; then
    # Windows's own id, which outlasts this shell: `stop` is another one.
    local shell_pid
    shell_pid="$(cat "$server_pid_file")"
    cat "/proc/${shell_pid}/winpid" >"$server_pid_file"
  fi
  echo "The server answers ${health_url}."
}

stop() {
  [ -f "$server_pid_file" ] || fail "No backend was started."
  local server_pid
  server_pid="$(cat "$server_pid_file")"
  local deadline=$((SECONDS + 30))
  if "$on_windows"; then
    # The whole tree: the launcher runs the server as a child.
    taskkill //F //T //PID "$server_pid" >/dev/null || fail "The backend was not running."
    while server_is_healthy; do
      [ "$SECONDS" -lt "$deadline" ] || fail "The backend would not stop."
      sleep 1
    done
  else
    kill "$server_pid" 2>/dev/null || fail "The backend was not running."
    while kill -0 "$server_pid" 2>/dev/null; do
      [ "$SECONDS" -lt "$deadline" ] || fail "The backend would not stop."
      sleep 1
    done
  fi
  rm -f "$server_pid_file"
  # A backend that still answers would turn an offline check into an online one.
  if server_is_healthy; then
    fail "Something still answers ${health_url}."
  fi
  echo "The backend has stopped."
}

"$1"
