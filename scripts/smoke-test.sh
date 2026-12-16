#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
for port in 5432 8080 8180; do
    if (: >"/dev/tcp/127.0.0.1/$port") 2>/dev/null; then
        echo "Port $port is already in use." >&2
        exit 1
    fi
done
work=$(mktemp -d)
compose=(docker compose -p "context-smoke-${BASHPID}")
pids=()
cleanup() {
    status=$?
    for pid in "${pids[@]}"; do kill "$pid" 2>/dev/null || true; done
    wait || true
    if ((status)); then
        for log in "$work"/*.log; do [[ ! -f "$log" ]] || tail -60 "$log"; done
    fi
    "${compose[@]}" down -v
    rm -rf -- "$work"
    exit "$status"
}
trap cleanup EXIT

# Use a fresh local Git commit so search results are independent of upstream changes.
git init -q "$work/fixture"
echo 'public class ContextSmokeMarker {}' > "$work/fixture/ContextSmokeMarker.java"
git -C "$work/fixture" add ContextSmokeMarker.java
git -C "$work/fixture" -c user.name=Fixture -c user.email=fixture@example.org commit -qm fixture
fixture_sha=$(git -C "$work/fixture" rev-parse HEAD)

"${compose[@]}" up -d --wait --wait-timeout 90
auth=http://127.0.0.1:8180
service=http://127.0.0.1:8080
java -jar context-auth/target/context-auth.jar >"$work/auth.log" 2>&1 &
pids+=("$!")
curl -fs --retry 60 --retry-connrefused --retry-delay 1 "$auth/.well-known/openid-configuration" -o /dev/null
token() {
    curl -fsS --data grant_type=client_credentials --data-urlencode "client_id=context-$1" \
        --data-urlencode "client_secret=local-$1" "$auth/oauth2/token" | jq -er .access_token
}
reader=$(token reader)
indexer=$(token indexer)
java -jar context-service/target/context-service.jar --example.crypto-uri="file://$work/fixture" >"$work/service.log" 2>&1 &
pids+=("$!")
repositories="$service/api/repositories"
curl -fs --retry 60 --retry-connrefused --retry-delay 1 -H "Authorization: Bearer $reader" \
    "$repositories" | jq -e --arg fixture "file://$work/fixture" 'map([.corpus,.id,.uri]) | sort == [
        ["documentation","jeap","https://github.com/jeap-admin-ch/jeap.git"],
        ["libraries","jeap-crypto",$fixture]]' >/dev/null

start_index() {
    curl -sS -o /dev/null -w '%{http_code}' -X POST -H "Authorization: Bearer $1" \
        "$repositories/jeap-crypto/indexing"
}
[[ $(start_index "$reader") == 403 ]]
[[ $(start_index "$indexer") == 202 ]]
deadline=$((SECONDS + 120))
while :; do
    state=$(curl -fsS -H "Authorization: Bearer $reader" "$repositories" | jq '.[] | select(.id=="jeap-crypto").status')
    if jq -e --arg sha "$fixture_sha" \
        '.lastRunOutcome == "INDEXED" and .active.commitSha == $sha and .active.chunks > 0' <<<"$state" >/dev/null; then break; fi
    if ((SECONDS >= deadline)) || jq -e '.lastError != null' <<<"$state" >/dev/null; then
        echo "Indexing did not complete successfully: $state" >&2
        exit 1
    fi
    sleep 1
done

# The stateless MCP endpoint can return JSON or a single SSE message.
curl -fsS --max-time 30 -H "Authorization: Bearer $reader" -H 'Content-Type: application/json' \
    -H 'Accept: application/json, text/event-stream' "$service/mcp" \
    -d '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"query_codebase","arguments":{"corpus":"libraries","query":"ContextSmokeMarker"}}}' \
    >"$work/reply"
if grep -q '^data:' "$work/reply"; then
    sed -n 's/^data: *//p' "$work/reply" >"$work/result"
else
    cp "$work/reply" "$work/result"
fi
jq -e '(.result.structuredContent // (.result.content[0].text | fromjson)).results |
    any(.repository=="jeap-crypto" and .filePath=="ContextSmokeMarker.java")' "$work/result" >/dev/null
echo "OAuth roles, fixture indexing and MCP search verified."
