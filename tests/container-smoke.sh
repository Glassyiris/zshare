#!/usr/bin/env bash
# Run against a locally built image; no registry, privileges or host network needed.
set -euo pipefail
image=${1:?usage: bash tests/container-smoke.sh IMAGE}
port=${ZSHARE_TEST_PORT:-18080}
site="http://127.0.0.1:$port"
tmp=$(mktemp -d)
volume=$(docker volume create)
cid=
cleanup() {
    local rc=$?
    if [[ -n $cid ]]; then
        if (( rc )); then docker logs "$cid" >&2 || :; fi
        docker rm -f "$cid" >/dev/null
    fi
    docker volume rm "$volume" >/dev/null
    rm -rf -- "$tmp"
}
trap cleanup EXIT

# Remove the image's opt-in. The same binary must still refuse a wildcard by default.
cid=$(env -u ZSHARE_ALLOW_NON_LOOPBACK docker run -d --read-only -v "$volume:/data" \
    -e ZSHARE_ALLOW_NON_LOOPBACK -e ZSHARE_LISTEN=0.0.0.0:8080 "$image")
[[ $(timeout 10 docker wait "$cid") == 1 ]]
docker logs "$cid" 2>&1 | grep 'BackendMustListenOnLoopback' >/dev/null
docker rm "$cid" >/dev/null
cid=

start() {
    cid=$(docker run -d --read-only --cap-drop ALL -v "$volume:/data" \
        -p "127.0.0.1:$port:8080" -e "ZSHARE_URL=$site" "$image")
    curl -fsS --retry 10 --retry-all-errors --retry-delay 1 --max-time 3 "$site/" -o /dev/null
}
start
[[ $(docker inspect -f '{{.Config.User}}' "$cid") == 65532:65532 ]]
[[ $(curl -sS -o /dev/null -w '%{http_code}' -H 'Host: wrong.invalid' "$site/") == 421 ]]

printf 'sample\nwith trailing newline\n' > "$tmp/report.txt"
shares="$site/api/v1/shares"
result=$(curl -fsS -H 'Content-Type: application/octet-stream' -H 'X-Zshare-Name: smoke' \
    -H 'X-Zshare-Filename: report.txt' --data-binary "@$tmp/report.txt" "$shares")
root=$(jq -er .url <<<"$result")
entry=$(jq -er .entry_url <<<"$result")
[[ $root == "$site/"*/ && $entry == "${root}report.txt" ]]
curl -fsS "$entry" -o /dev/null
comments="$shares${root#"$site"}comments"
[[ $(curl -sS -o /dev/null -w '%{http_code}' -H 'Origin: https://wrong.invalid' \
    -H 'Content-Type: application/json' -d '{}' "$comments") == 403 ]]
thread=$(curl -fsS -H "Origin: $site" -H 'Content-Type: application/json' -H "X-Zshare-Client-Secret: $volume" \
    -d '{"file":"report.txt","anchor":{"kind":"file"},"author":"CI","body":"persistent comment"}' \
    "$comments" | jq -er .thread.id)

docker rm -f "$cid" >/dev/null
cid=
start
curl -fsS "$entry?download=1" -o "$tmp/download"
cmp "$tmp/report.txt" "$tmp/download"
curl -fsS "$comments?file=report.txt" | jq -e --arg id "$thread" \
    'any(.threads[]; .id == $id and .body == "persistent comment")' >/dev/null
printf 'PASS: %s published port, listener guard, Host/Origin, file and comment persistence\n' "$image"
