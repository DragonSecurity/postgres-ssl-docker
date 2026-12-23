#!/usr/bin/env bash
# Starts an image in throwaway containers and checks that TLS and certificate
# handling work. The scenarios run in parallel.
#
#   docker build -f 18/Dockerfile -t pg-tls:18 . && tests/smoke.sh pg-tls:18
set -uo pipefail

image=${1:?usage: tests/smoke.sh IMAGE}
prefix="pg-smoke-$$"
results=$(mktemp)

cleanup() {
    docker ps -aq --filter "name=^$prefix-" | xargs docker rm -fv >/dev/null 2>&1
    rm -f "$results"
}
trap cleanup EXIT

start() { # name, then docker run arguments
    local name=$1
    shift
    docker run -d --name "$prefix-$name" -e POSTGRES_PASSWORD=x -e PGPASSWORD=x "$@" >/dev/null
    ready "$name"
}

# Checks over TCP: during initialization the server only listens on a socket.
ready() {
    for _ in $(seq 60); do
        query "$1" prefer 'select 1' >/dev/null 2>&1 && return
        [ "$(docker inspect -f '{{.State.Running}}' "$prefix-$1" 2>/dev/null)" = true ] || break
        sleep 1
    done
    echo "--- $1 did not become ready" >&2
    docker logs "$prefix-$1" 2>&1 | tail -20 >&2
}

query() { # name, sslmode, SQL
    docker exec "$prefix-$1" psql "host=127.0.0.1 user=postgres sslmode=$2" -Atc "$3" 2>&1
}

uses_tls() { # name, sslmode
    query "$1" "$2" 'select ssl from pg_stat_ssl where pid = pg_backend_pid()'
}

check() { # description, actual, expected
    if [ "$2" = "$3" ]; then
        echo "PASS $1" | tee -a "$results"
    else
        echo "FAIL $1: got '$2', expected '$3'" | tee -a "$results"
    fi
}

default_start() {
    start default "$image"
    check "TLS is on by default" "$(uses_tls default require)" t
    docker restart "$prefix-default" >/dev/null
    ready default
    check "TLS is on after a restart" "$(uses_tls default require)" t
}

arbitrary_uid() {
    start uid --user 1000:1000 "$image"
    check "arbitrary UID starts" "$(uses_tls uid require)" t
    docker restart "$prefix-uid" >/dev/null
    ready uid
    check "arbitrary UID restarts" "$(uses_tls uid require)" t
}

custom_arguments() {
    start args "$image" -c max_connections=50
    check "custom arguments keep TLS on" "$(uses_tls args require)" t
    check "custom arguments are applied" "$(query args prefer 'show max_connections')" 50
}

explicit_off() {
    start off "$image" postgres -c ssl=off
    check "ssl=off is respected" "$(uses_tls off prefer)" f
}

# Links a key with mode $MODE and a certificate into place, then starts normally.
# shellcheck disable=SC2016 # expanded inside the container
linked_certs='set -e; mkdir /certs; cd /certs
openssl req -x509 -nodes -newkey rsa:2048 -subj /CN=smoke -keyout key -out crt 2>/dev/null
chmod "$MODE" key; chmod 644 crt
ln -s /certs/key /var/lib/postgresql/server.key
ln -s /certs/crt /var/lib/postgresql/server.crt
exec /entrypoint.sh postgres'

symlinked_certs() {
    start link -e MODE=600 --entrypoint sh "$image" -c "$linked_certs"
    check "symlinked certificates work" "$(uses_tls link require)" t
}

# Both rejections match the message, so an unrelated failure does not pass.
loose_key() {
    local out
    out=$(timeout 60 docker run --rm --name "$prefix-loose" -e POSTGRES_PASSWORD=x -e MODE=644 \
        --entrypoint sh "$image" -c "$linked_certs" 2>&1)
    check "a world-readable key is rejected" "$? $(grep -c 'server.key has permissions 644' <<<"$out")" "1 1"
}

one_file() {
    local out
    out=$(timeout 60 docker run --rm --name "$prefix-one" -e POSTGRES_PASSWORD=x --entrypoint sh "$image" \
        -c 'touch /var/lib/postgresql/server.key; exec /entrypoint.sh postgres' 2>&1)
    check "a key without a certificate is rejected" "$? $(grep -c 'TLS certificate mismatch' <<<"$out")" "1 1"
}

version_flag() {
    check "postgres --version works" \
        "$(docker run --rm --name "$prefix-version" "$image" postgres --version 2>/dev/null | grep -c '^postgres (PostgreSQL)')" 1
}

for scenario in default_start arbitrary_uid custom_arguments explicit_off \
    symlinked_certs loose_key one_file version_flag; do
    "$scenario" &
done
wait

# Count the passes as well, so a scenario that dies early is not a success.
passed=$(grep -c '^PASS' "$results")
echo "$passed of 11 checks passed"
[ "$passed" -eq 11 ]
