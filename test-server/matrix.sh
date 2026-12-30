#!/bin/bash
# Short-lived CWA servers of other versions, for the version test matrix (docs/COMPATIBILITY.md).
#
#   test-server/matrix.sh up <tag>        create (if needed) and start the server for an image tag, wait until ready
#   test-server/matrix.sh seed <tag>      seed it with the test library (test-server/seed.py)
#   test-server/matrix.sh env <tag>       print the exports that point the scripts at it (eval "$(... env <tag>)")
#   test-server/matrix.sh down <tag>      stop it (volumes kept)
#   test-server/matrix.sh remove <tag>    stop it and delete its container, its three volumes and its cache
#   test-server/matrix.sh check <tag>     up + seed + the contract suite (keep going) + remove; the one-command release check
#                                         (KEEP=1 keeps the server; MATRIX_REMOVE_IMAGES=1 also deletes the image)
#   test-server/matrix.sh upgrade <from> <to>
#                                         seed a server of version <from>, then run <to> on its data (a server that was
#                                         updated); afterwards it is the matrix server of <to>
#   test-server/matrix.sh list            the matrix containers and volumes on this machine
#
# Each version gets its own container (`colophon-cwa-matrix-<tag>`), its own named volumes
# (`colophon-cwa-matrix-<tag>-config|library|ingest`), its own loopback port (test-server/matrix-versions.txt,
# 18099 for a tag not listed there) and its own cache directory for sessions and login attempts
# (`.cache/matrix/<tag>/`). The everyday server `colophon-cwa-test`, its volumes and its sessions are
# never touched: every command refuses that container and acts only on containers labelled
# com.jackabee.colophon=cwa-matrix. Containers are created without --rm and without a restart policy,
# bound to 127.0.0.1 only, and are not devctl services: they live for one run.
#
# Several agents or worktrees can run matrix servers at the same time without meeting:
#   MATRIX_INSTANCE=<name>   appends -<name> to the container, volume and cache names and adds the label
#                            com.jackabee.colophon.instance=<name>; commands act only on that instance
#   MATRIX_PORT=<port>       the loopback port instead of the one in matrix-versions.txt
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/.." && pwd)"
source "$here/cwa.env"
IMAGE_REPO="${CWA_IMAGE%%:*}"
VERSIONS_FILE="$here/matrix-versions.txt"
LABEL=com.jackabee.colophon

usage() { sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }

[[ $# -ge 1 ]] || usage
cmd="$1"; shift

slug() { echo "$1" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9.\n' '-'; }

# The image behind a tag. `ng-<tag>` is Calibre-Web-NextGen, `cw-<tag>` is stock Calibre-Web
# (linuxserver.io's image; the project publishes none); a plain tag is Calibre-Web-Automated.
image_for() {
  case "$1" in
    ng-*) echo "$NEXTGEN_IMAGE_REPO:${1#ng-}" ;;
    cw-*) echo "$STOCK_IMAGE_REPO:${1#cw-}" ;;
    *) echo "$IMAGE_REPO:$1" ;;
  esac
}

port_for() {
  local tag="$1" port
  port="$(awk -v t="$tag" '$1 == t { print $2 }' "$VERSIONS_FILE" 2>/dev/null || true)"
  echo "${port:-18099}"
}

names() {
  local tag="$1" s
  [[ "$tag" =~ ^[A-Za-z0-9._-]+$ ]] || { echo "Not an image tag: $tag" >&2; exit 2; }
  s="$(slug "$tag")"
  if [[ -n "${MATRIX_INSTANCE:-}" ]]; then
    [[ "$MATRIX_INSTANCE" =~ ^[a-z0-9-]+$ ]] || { echo "MATRIX_INSTANCE must be lower-case letters, digits and -" >&2; exit 2; }
    s="$s-$MATRIX_INSTANCE"
  fi
  CONTAINER="colophon-cwa-matrix-$s"
  VOLUMES=("$CONTAINER-config" "$CONTAINER-library" "$CONTAINER-ingest")
  PORT="${MATRIX_PORT:-$(port_for "$tag")}"
  URL="http://127.0.0.1:$PORT"
  IMAGE="$(image_for "${MATRIX_FROM:-$tag}")" # MATRIX_FROM: only while `upgrade` runs
  # Where seed.py finds calibredb: in the server's container, or (stock) in a one-off container of
  # this image on the same library volume ("<image> <volume>").
  case "$tag" in cw-*) TOOLS="'$CWA_IMAGE ${VOLUMES[1]}'" ;; *) TOOLS="" ;; esac
  CACHE_DIR="$root/.cache/matrix/$s"
  if [[ "$CONTAINER" == "$CWA_CONTAINER" || "$PORT" == "$CWA_HOST_PORT" ]]; then
    echo "Refusing: $tag would reuse the everyday test server's container or port." >&2; exit 1
  fi
}

# The container must be ours (labelled as a matrix container) before anything stops or deletes it.
require_ours() {
  local label
  label="$(docker inspect --format "{{index .Config.Labels \"$LABEL\"}}" "$CONTAINER" 2>/dev/null || true)"
  if [[ -n "$(docker ps -aq -f "name=^${CONTAINER}$")" && "$label" != cwa-matrix ]]; then
    echo "Refusing: $CONTAINER exists but is not labelled $LABEL=cwa-matrix." >&2; exit 1
  fi
  if [[ -n "$(docker ps -aq -f "name=^${CONTAINER}$")" ]]; then
    local instance
    instance="$(docker inspect --format "{{index .Config.Labels \"$LABEL.instance\"}}" "$CONTAINER" 2>/dev/null || true)"
    if [[ "$instance" != "${MATRIX_INSTANCE:-}" ]]; then
      echo "Refusing: $CONTAINER belongs to instance '${instance}', not '${MATRIX_INSTANCE:-}'." >&2; exit 1
    fi
  fi
  if [[ "$(docker inspect --format '{{.HostConfig.AutoRemove}}' "$CONTAINER" 2>/dev/null || echo false)" == true ]]; then
    echo "Refusing: $CONTAINER is auto-removing." >&2; exit 1
  fi
}

wait_ready() {
  local deadline=$((SECONDS + ${MATRIX_READY_TIMEOUT:-900}))
  until [[ "$(curl -s -o /dev/null -w '%{http_code}' -m 5 "$URL/login" || true)" == 200 ]]; do
    if (( SECONDS > deadline )); then echo "$CONTAINER did not answer /login in time." >&2; exit 1; fi
    if [[ "$(docker inspect --format '{{.State.Running}}' "$CONTAINER")" != true ]]; then
      echo "$CONTAINER stopped while starting:" >&2; docker logs --tail 40 "$CONTAINER" >&2; exit 1
    fi
    sleep 5
  done
}

# Stock Calibre-Web starts without a library and asks for one in its web wizard. Give it an empty
# calibre library (made with the CWA image's calibredb: the stock image has no calibre) and turn
# uploads on, as an administrator would. Runs once, on a fresh server.
configure_stock() {
  if docker exec "$CONTAINER" test -f /calibre-library/metadata.db; then return 0; fi
  docker run --rm --label "$LABEL=cwa-matrix" -v "${VOLUMES[1]}:/calibre-library" --entrypoint sh "$CWA_IMAGE" \
    -c '/app/calibre/calibredb list --with-library=/calibre-library >/dev/null && chown -R 1000:1000 /calibre-library'
  docker exec -u abc "$CONTAINER" python3 -c "
import sqlite3
c = sqlite3.connect('/config/app.db')
c.execute(\"update settings set config_calibre_dir='/calibre-library', config_uploading=1\")
c.commit()"
  docker restart -t 45 "$CONTAINER" >/dev/null
  wait_ready
}

up() {
  names "$1"; require_ours
  if ! docker inspect "$CONTAINER" >/dev/null 2>&1; then
    docker image inspect "$IMAGE" >/dev/null 2>&1 || docker pull -q "$IMAGE" >/dev/null
    local instance_label=()
    [[ -n "${MATRIX_INSTANCE:-}" ]] && instance_label=(--label "$LABEL.instance=$MATRIX_INSTANCE")
    for v in "${VOLUMES[@]}"; do docker volume create --label "$LABEL=cwa-matrix" ${instance_label[@]+"${instance_label[@]}"} "$v" >/dev/null; done
    docker create \
      --name "$CONTAINER" \
      --label "$LABEL=cwa-matrix" --label "$LABEL.version=$1" ${instance_label[@]+"${instance_label[@]}"} \
      -e PUID=1000 -e PGID=1000 -e TZ=Etc/UTC -e NETWORK_SHARE_MODE=false \
      -p "127.0.0.1:${PORT}:8083" \
      -v "${VOLUMES[0]}:/config" -v "${VOLUMES[1]}:/calibre-library" -v "${VOLUMES[2]}:/cwa-book-ingest" \
      "$IMAGE" >/dev/null
    echo "Created $CONTAINER ($IMAGE) on $URL"
  fi
  docker start "$CONTAINER" >/dev/null
  wait_ready
  # A real deployment bind-mounts an ingest folder owned by PUID; a fresh named volume is owned by
  # root, and CWA 3.x does not hand it to its `abc` user (4.x does). The seed's ingest copies need it.
  docker exec "$CONTAINER" chown abc:abc /cwa-book-ingest
  case "$1" in cw-*) configure_stock ;; esac
  mkdir -p "$CACHE_DIR"
  echo "$CONTAINER ready on $URL"
}

print_env() {
  names "$1"
  cat <<EOF
export COLOPHON_CWA_URL=$URL
export CWA_URL=$URL
export COLOPHON_CWA_CONTAINER=$CONTAINER
export COLOPHON_CACHE_DIR=$CACHE_DIR
export CWA_CONTRACT_CACHE_DIR=$CACHE_DIR
export COLOPHON_CALIBRE_TOOLS=$TOOLS
EOF
}

seed() {
  names "$1"; require_ours
  mkdir -p "$CACHE_DIR"
  eval "$(print_env "$1")"
  (cd "$root" && mise exec -- python test-server/seed.py)
  # The seed writes custom-column values and a tag straight into metadata.db; a running CWA keeps
  # stale values in memory (on 4.0.7 and 4.0.8 `/admin/book/<Dracula>` then fails with a TypeError and
  # the next failed edit leaves the server in a rolled-back session). The everyday server was
  # restarted once after its seed for the same reason (STATUS.md), so a fresh one is too.
  docker restart -t 45 "$CONTAINER" >/dev/null
  wait_ready
  echo "$CONTAINER seeded and restarted"
}

# What happens to a server whose owner updates it: the same volumes under a newer image.
upgrade() {
  local from="$1" to="$2"
  names "$to"; require_ours
  if docker inspect "$CONTAINER" >/dev/null 2>&1; then
    echo "$CONTAINER exists: remove it first (matrix.sh remove $to), or set MATRIX_INSTANCE." >&2; exit 1
  fi
  MATRIX_FROM="$from" up "$to"
  MATRIX_FROM="$from" seed "$to"
  if [[ -n "${UPGRADE_PAUSE_CMD:-}" ]]; then bash -c "$UPGRADE_PAUSE_CMD"; fi # what to do with the old version first
  names "$to"
  docker stop -t 45 "$CONTAINER" >/dev/null
  docker rm "$CONTAINER" >/dev/null
  up "$to"
  echo "$CONTAINER upgraded from $from to $to"
}

down() {
  names "$1"; require_ours
  docker inspect "$CONTAINER" >/dev/null 2>&1 || { echo "$CONTAINER does not exist."; return 0; }
  docker stop -t 45 "$CONTAINER" >/dev/null
  echo "Stopped $CONTAINER (volumes kept)"
}

remove() {
  names "$1"; require_ours
  if docker inspect "$CONTAINER" >/dev/null 2>&1; then
    docker stop -t 45 "$CONTAINER" >/dev/null || true
    docker rm "$CONTAINER" >/dev/null
  fi
  for v in "${VOLUMES[@]}"; do
    if docker volume inspect "$v" >/dev/null 2>&1; then
      [[ "$(docker volume inspect --format "{{index .Labels \"$LABEL\"}}" "$v")" == cwa-matrix ]] \
        || { echo "Refusing to delete volume $v: not labelled $LABEL=cwa-matrix." >&2; exit 1; }
      docker volume rm "$v" >/dev/null
    fi
  done
  rm -rf "$CACHE_DIR"
  echo "Removed $CONTAINER, its volumes and $CACHE_DIR"
}

check() {
  local tag="$1" status log
  names "$tag"
  log="$root/.cache/matrix/${CONTAINER#colophon-cwa-matrix-}-check.log"
  mkdir -p "$root/.cache/matrix"
  set +e
  (
    set -e
    up "$tag"
    seed "$tag"
    CWA_VERSION="$tag" CONTRACT_KEEP_GOING=1 "$root/scripts/test-contract.sh"
  ) 2>&1 | tee "$log"
  status=${PIPESTATUS[0]}
  set -e
  if [[ "${KEEP:-0}" != 1 ]]; then
    remove "$tag"
    # MATRIX_REMOVE_IMAGES=1 also deletes the image (2.3–2.8 GB each in colima), never the everyday server's.
    if [[ "${MATRIX_REMOVE_IMAGES:-0}" == 1 && "$IMAGE" != "$CWA_IMAGE" ]]; then
      docker image rm "$IMAGE" >/dev/null && echo "Removed image $IMAGE"
    fi
  fi
  echo "Log: $log"
  return "$status"
}

list() {
  docker ps -a --filter "label=$LABEL=cwa-matrix" --format '{{.Names}}\t{{.Image}}\t{{.Status}}\t{{.Ports}}'
  docker volume ls --filter "label=$LABEL=cwa-matrix" --format '{{.Name}}'
}

case "$cmd" in
  upgrade) [[ $# -eq 2 ]] || usage ;;
  up|seed|env|down|remove|check) [[ $# -eq 1 ]] || usage ;;
esac
case "$cmd" in
  up) up "$1" ;;
  seed) seed "$1" ;;
  env) print_env "$1" ;;
  upgrade) upgrade "$1" "$2" ;;
  down) down "$1" ;;
  remove) remove "$1" ;;
  check) check "$1" ;;
  list) list ;;
  *) usage ;;
esac
