#!/bin/bash
# Tests of the webapp_alive image. Run on the workstation with the docker CLI against a built
# image, from the repository root:
#
#   docker build -t webapp_alive:local .
#   bash tests/run.sh webapp_alive:local
#
# The release build (scripts/build_image.sh in dtu_sus_web_server) runs the same command in
# the checkout of the release ref and writes no bundle unless it exits 0. Works under bash on
# Linux and WSL, and from Git Bash on Windows (Docker Desktop).
#
# * pins: the Dockerfile's ARG PYTHON_IMAGE default is ALIVE_PYTHON_IMAGE of compose.pins.env.
# * image: the user is plotly (uid and gid 30000), there is no sudo, the command is gunicorn
#   without --reload, there is a HEALTHCHECK, and pip check passes.
# * smoke: the image is started with its own command on a private --internal network, with
#   an EMPTY named volume mounted at /web_data (writable for uid 30000, as on the host).
#   It must become healthy (its own HEALTHCHECK) and answer 200 on /app/alive/ and the fixed
#   text on /info. clients/send_alive.py then posts a message with a unique message id to
#   http://<container>:8050 (its --url and --id options), and the message must be in the new
#   database /web_data/alive_info.db and in the page's table (the Dash callback).
#   The client runs in a second container of the same image; the image lacks the client's
#   packages netifaces (imported, unused) and pytz, so tests/client_stubs/ provides minimal
#   stand-ins on PYTHONPATH for that container only. requests is in the image.
#
# Nothing leaves the workstation. The containers and the network have names starting with a
# unique prefix and are removed at the end, together with the temporary folder, also on
# failure or Ctrl-C. Each test prints "PASS: <name>" or "FAIL: <name>: <reason>". The last line
# is "ALL <n> TESTS PASSED" (exit 0) or "<m> OF <n> TESTS FAILED" (exit 1). Usage errors exit 2.
set -euo pipefail

[ $# -eq 1 ] && [ -n "$1" ] || { echo "Usage: $0 <image>" >&2; exit 2; }
IMAGE="$1"
command -v docker >/dev/null || { echo "docker not found" >&2; exit 2; }
docker image inspect "$IMAGE" >/dev/null 2>&1 || { echo "image not found: $IMAGE" >&2; exit 2; }

TESTS_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(cd "$TESTS_DIR/.." && pwd)"
for f in "$REPO_DIR/Dockerfile" "$REPO_DIR/compose.pins.env" "$REPO_DIR/clients/send_alive.py" \
         "$TESTS_DIR/client_stubs/netifaces.py" "$TESTS_DIR/client_stubs/pytz.py"; do
  [ -f "$f" ] || { echo "missing $f" >&2; exit 2; }
done

# Git Bash: keep container paths (/web_data, ...) as they are, and give docker Windows paths
# for the host side of bind mounts (see hp below).
export MSYS_NO_PATHCONV=1

PFX="alive-test-$$"
NET="$PFX-net"
APP="$PFX-app"
# /web_data: a fresh named volume, empty and writable for uid 30000 (Docker copies the image's
# /web_data owner into it), like the bind mount on the host. Not a host folder: SQLite can't
# write to a Windows-folder bind mount under Docker Desktop (VMM engine), found 2026-12-11.
VOL="$PFX-data"

# Host path for a bind mount: unchanged on Linux/WSL, C:/... form under Git Bash
hp() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s\n' "$1"; fi; }

cleanup() {
  local rc=$?
  trap - EXIT
  local ids
  ids="$(docker ps -aq --filter "name=${PFX}-" 2>/dev/null || true)"
  # shellcheck disable=SC2086  # word splitting of the id list is intended
  [ -z "$ids" ] || docker rm -f $ids >/dev/null 2>&1 || true
  docker network rm "$NET" >/dev/null 2>&1 || true
  docker volume rm "$VOL" >/dev/null 2>&1 || true
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

# ---- helpers -------------------------------------------------------------------------

fail_t() { echo "$*"; exit 1; }                       # fail the current test (runs in a subshell)
expect() { [ "$2" = "$3" ] || fail_t "$1: expected [$3], got [$2]"; }
contains() { case "$2" in *"$3"*) ;; *) fail_t "$1: output does not contain [$3]: $2" ;; esac; }
lacks() { case "$2" in *"$3"*) fail_t "$1: output contains [$3]: $2" ;; esac; }

PASSED=0 FAILED=0
run_test() {   # run_test <name> <function>
  local name="$1" fn="$2" out rc=0
  out="$($fn 2>&1)" || rc=$?
  if [ "$rc" -eq 0 ]; then
    PASSED=$((PASSED + 1)); echo "PASS: $name"
  else
    FAILED=$((FAILED + 1)); echo "FAIL: $name: $(printf '%s' "$out" | head -n 12 | sed '2,$s/^/    /')"
  fi
}

# A throwaway container of the image on the test network (python with requests). Pass -i
# as the first argument when the command reads a script from stdin.
in_net() { docker run --rm --network "$NET" -e PYTHONDONTWRITEBYTECODE=1 "$@"; }

# python in the test network: GET <url>, print "<status> <body>"
HTTP_GET='import sys, urllib.request, urllib.error
try:
    r = urllib.request.urlopen(sys.argv[1], timeout=10); print(r.status, r.read().decode())
except urllib.error.HTTPError as e:
    print(e.code, e.read().decode()[:300])'

# ---- pins and image ------------------------------------------------------------------

t_pins() {
  local arg pin
  arg="$(sed -n 's/\r$//; s/^ARG PYTHON_IMAGE=//p' "$REPO_DIR/Dockerfile")"
  pin="$(sed -n 's/\r$//; s/^ALIVE_PYTHON_IMAGE=//p' "$REPO_DIR/compose.pins.env")"
  [ -n "$arg" ] || fail_t "no ARG PYTHON_IMAGE default in the Dockerfile"
  case "$arg" in *@sha256:*) ;; *) fail_t "ARG PYTHON_IMAGE is not pinned by digest: $arg" ;; esac
  expect "Dockerfile ARG PYTHON_IMAGE vs compose.pins.env ALIVE_PYTHON_IMAGE" "$arg" "$pin"
}

t_image_config() {
  local user cmd hc
  user="$(docker image inspect -f '{{.Config.User}}' "$IMAGE")"
  cmd="$(docker image inspect -f '{{json .Config.Cmd}}' "$IMAGE")"
  hc="$(docker image inspect -f '{{if .Config.Healthcheck}}{{json .Config.Healthcheck.Test}}{{end}}' "$IMAGE")"
  expect "image user" "$user" "plotly"
  expect "image command" "$cmd" '["gunicorn","-b","0.0.0.0:8050","app:server"]'
  lacks "image command" "$cmd" "--reload"
  contains "HEALTHCHECK" "$hc" "http://127.0.0.1:8050/app/alive/"
}

t_image_runtime() {
  local out
  out="$(docker run --rm --network none --name "$PFX-img" "$IMAGE" sh -c \
    'echo "ids $(id -u):$(id -g)"; if command -v sudo >/dev/null; then echo "sudo present"; else echo "sudo absent"; fi
     test -d /web_data && test -w /web_data && echo "web_data writable"
     pip check 2>&1 && echo "pip check ok"' 2>&1)" || true
  contains "uid/gid" "$out" "ids 30000:30000"
  contains "sudo" "$out" "sudo absent"
  contains "/web_data in the image" "$out" "web_data writable"
  contains "pip check" "$out" "pip check ok"
}

# ---- smoke ---------------------------------------------------------------------------

SMOKE_OK=0
start_app() {
  docker network create --internal "$NET" >/dev/null || return 1
  docker run -d --name "$APP" --network "$NET" -v "$VOL:/web_data" "$IMAGE" >/dev/null || return 1
  local n=180 status   # 90 s
  while [ "$n" -gt 0 ]; do
    status="$(docker inspect -f '{{.State.Status}} {{.State.Health.Status}}' "$APP" 2>/dev/null || echo "gone")"
    case "$status" in
      "running healthy") return 0 ;;
      running*) ;;
      *) break ;;
    esac
    sleep 0.5; n=$((n - 1))
  done
  echo "app container not healthy (state: $status). Last log lines:"
  docker logs --tail 30 "$APP" 2>&1 || true
  return 1
}

t_healthy() {
  [ "$SMOKE_OK" -eq 1 ] || fail_t "$START_OUT"
  local listing
  listing="$(docker exec "$APP" ls -A /web_data 2>&1)"
  [ -z "$listing" ] || fail_t "/web_data not empty after start: $listing"
}

t_page() {
  [ "$SMOKE_OK" -eq 1 ] || fail_t "app not started"
  local out
  out="$(in_net "$IMAGE" python -c "$HTTP_GET" "http://$APP:8050/app/alive/")"
  expect "GET /app/alive/ status" "${out%% *}" "200"
  contains "GET /app/alive/" "$out" "_dash-config"
}

t_info() {
  [ "$SMOKE_OK" -eq 1 ] || fail_t "app not started"
  local out
  out="$(in_net "$IMAGE" python -c "$HTTP_GET" "http://$APP:8050/info")"
  expect "GET /info" "$out" "200 2222:127.0.0.1:22"
}

t_client_defaults() {
  local out
  out="$(docker run --rm --network none -e PYTHONPATH=/stubs -e PYTHONDONTWRITEBYTECODE=1 -e COLUMNS=300 \
    -v "$(hp "$REPO_DIR/clients"):/clients:ro" -v "$(hp "$TESTS_DIR/client_stubs"):/stubs:ro" \
    "$IMAGE" python /clients/send_alive.py --help 2>&1)"
  contains "send_alive.py --help" "$out" "default http://127.0.0.1:8050"
  contains "send_alive.py --help" "$out" "default 999"
}

# Unique per run: the app stores a message only if its message_id is new
MID="alive-test-$(date +%s)-$$-$RANDOM"
MSG="tests/run.sh message $MID"

t_client_post() {
  [ "$SMOKE_OK" -eq 1 ] || fail_t "app not started"
  local out rows
  out="$(in_net -e PYTHONPATH=/stubs \
    -v "$(hp "$REPO_DIR/clients"):/clients:ro" -v "$(hp "$TESTS_DIR/client_stubs"):/stubs:ro" \
    "$IMAGE" python /clients/send_alive.py -t -v -m "$MSG" --url "http://$APP:8050" --id "$MID" 2>&1)"
  contains "send_alive.py output" "$out" "Data submitted successfully"
  docker exec "$APP" test -f /web_data/alive_info.db || fail_t "no alive_info.db in /web_data"
  rows="$(docker exec -i "$APP" python - "$MID" <<'PY'
import sqlite3, sys
c = sqlite3.connect('file:/web_data/alive_info.db?mode=ro', uri=True)
for name, value in c.execute('SELECT name, value FROM messages WHERE message_id = ? ORDER BY name',
                             (sys.argv[1],)):
    print(f'{name}={value}')
PY
)"
  contains "rows of the message id" "$rows" "message=$MSG"
  contains "rows of the message id" "$rows" "sys_time="
}

t_table() {
  [ "$SMOKE_OK" -eq 1 ] || fail_t "app not started"
  local out
  out="$(in_net -i "$IMAGE" python - "http://$APP:8050/app/alive/_dash-update-component" <<'PY'
import json, sys, urllib.request
body = {
    'output': '..table.data...name-dropdown.options..',
    'outputs': [{'id': 'table', 'property': 'data'}, {'id': 'name-dropdown', 'property': 'options'}],
    'inputs': [
        {'id': 'date-range-picker', 'property': 'start_date', 'value': '2000-01-01'},
        {'id': 'date-range-picker', 'property': 'end_date', 'value': '2100-01-01'},
        {'id': 'name-dropdown', 'property': 'value', 'value': None},
        {'id': 'reload-button', 'property': 'n_clicks', 'value': 1},
    ],
    'changedPropIds': ['reload-button.n_clicks'],
}
req = urllib.request.Request(sys.argv[1], data=json.dumps(body).encode(),
                             headers={'Content-Type': 'application/json'})
r = urllib.request.urlopen(req, timeout=20)
resp = json.loads(r.read())['response']
values = [row.get('value') for row in resp['table']['data']]
names = [o.get('value') for o in resp['name-dropdown']['options']]
print('values:', json.dumps(values))
print('names:', json.dumps(names))
PY
)"
  contains "table data" "$out" "$MSG"
  contains "name options" "$out" '"message"'
}

# ---- run -----------------------------------------------------------------------------

run_test "pins: Dockerfile ARG PYTHON_IMAGE = compose.pins.env ALIVE_PYTHON_IMAGE" t_pins
run_test "image: user plotly, gunicorn without --reload, HEALTHCHECK on /app/alive/" t_image_config
run_test "image: uid/gid 30000, no sudo, /web_data writable, pip check" t_image_runtime
run_test "client: send_alive.py defaults unchanged (URL 127.0.0.1:8050, id 999)" t_client_defaults

START_OUT="$(start_app 2>&1)" && SMOKE_OK=1 || true
run_test "smoke: healthy with an empty /web_data" t_healthy
run_test "smoke: GET /app/alive/ is 200" t_page
run_test "smoke: GET /info answers" t_info
run_test "smoke: send_alive.py posts to /submit_data, row in /web_data/alive_info.db" t_client_post
run_test "smoke: the page's table callback returns the message" t_table

TOTAL=$((PASSED + FAILED))
if [ "$FAILED" -eq 0 ]; then
  echo "ALL $TOTAL TESTS PASSED"
else
  echo "$FAILED OF $TOTAL TESTS FAILED"
  exit 1
fi
