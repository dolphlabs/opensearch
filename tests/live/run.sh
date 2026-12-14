#!/bin/sh
# The client against opensearchproject/opensearch in Docker; the output must
# match expected.txt. Needs docker and curl.
set -eu

repo=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
slangc=${SLANGC:-slangc}
image=${OPENSEARCH_IMAGE:-opensearchproject/opensearch:2.17.1}
run_dir=$(mktemp -d "${TMPDIR:-/tmp}/opensearch-live.XXXXXX")
name=slang-opensearch-live
cleanup() { docker rm -f "$name" >/dev/null 2>&1 || true; rm -rf "$run_dir"; }
trap cleanup EXIT HUP INT TERM

(cd "$run_dir" && "$slangc" "$repo/tests/live/main.sl" -o "$run_dir/live" > "$run_dir/build.log" 2>&1) ||
    { cat "$run_dir/build.log"; exit 1; }
docker run -d --name "$name" -p 19200:9200 \
    -e "discovery.type=single-node" \
    -e "DISABLE_SECURITY_PLUGIN=true" \
    -e "OPENSEARCH_JAVA_OPTS=-Xms256m -Xmx256m" \
    "$image" >/dev/null
for _ in $(seq 1 90); do
    curl -s -o /dev/null http://localhost:19200/_cluster/health && break
    sleep 1
done
OPENSEARCH_URL="http://localhost:19200" \
    "$run_dir/live" > "$run_dir/out.txt" 2>&1 || { cat "$run_dir/out.txt"; exit 1; }
if diff -u "$repo/tests/live/expected.txt" "$run_dir/out.txt"; then
    echo "PASS opensearch live (opensearch)"
else
    exit 1
fi
