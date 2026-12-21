#!/usr/bin/env bash
# Checks the multilingual embedding model granite-embedding-107m-multilingual against the default model: an English
# and a German Git fixture are indexed with the default model, then the service is restarted with granite. The test
# verifies that the switch embeds every file again, that the search tools name English and German, and that a German
# question finds English content and an English question German content. The model comes from its Maven artifact,
# unpacked into target/models as an instance unpacks it into an image layer; the service checks its SHA-256.
set -euo pipefail

cd "$(dirname "$0")/.."
for port in 5432 8080 8180; do
    if (: >"/dev/tcp/127.0.0.1/$port") 2>/dev/null; then
        echo "Port $port is already in use." >&2
        exit 1
    fi
done

model=granite-embedding-107m-multilingual
model_dir=$PWD/target/models/$model
model_sha256=387e6f91dce3c651cb3dc06661d74fb1d3947f20ed9c3ecf49d2b3b77086b954
tokenizer_sha256=7fc9e475f2ac473f070052d92b0c46ec2b91d9cd672935feb6fd837a65d33f78
./mvnw -B -q -ntp --non-recursive dependency:unpack \
    -Dartifact="ch.admin.bit.jeap:jeap-embedding-model-$model:1.0.0" \
    -DoutputDirectory="$PWD/target/models" -Dmdep.unpack.includes="$model/**"

work=$(mktemp -d)
compose=(docker compose -p "context-multilingual-${BASHPID}")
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

# Two fixtures on different topics, one in each language. The questions below share no words with the content they
# should find, so only the semantic search can connect them.
fixture() {
    git -C "$work/$1" init -q -b main
    git -C "$work/$1" add -A
    git -C "$work/$1" -c user.name=Fixture -c user.email=fixture@example.org commit -qm fixture
}
mkdir -p "$work/handbook/docs" "$work/handbuch/docs"
cat >"$work/handbook/docs/outbox.md" <<'EOF'
# Transactional outbox

A service that changes its database and then sends an event to the broker can lose the event: if the process stops
after the commit and before the send, the change is stored but nobody is told. The transactional outbox avoids this.
The event is written into an outbox table in the same transaction as the business change, so both are committed or
neither is. A relay reads the outbox table and publishes the events to the broker afterwards, and retries until the
broker has acknowledged them. Consumers must therefore accept the same event more than once.
EOF
cat >"$work/handbook/docs/feature-flags.md" <<'EOF'
# Feature flags

New functionality is released behind a flag. A flag can be enabled for single tenants first, then for everyone.
Every flag has an owner and an end date; flags older than three months are reported in the weekly review. A flag
that guards a risky change doubles as a kill switch: turning it off takes effect within a minute, without a deployment.
EOF
cat >"$work/handbook/docs/log-retention.md" <<'EOF'
# Log retention

Application logs are kept for 30 days in the central log store and are searchable by trace id. Audit records are
kept for ten years in a separate store that only the audit team can read. Logs must never contain passwords, tokens
or full card numbers; the log appender masks the known patterns.
EOF
cat >"$work/handbook/docs/certificates.md" <<'EOF'
# Certificates

Server certificates are issued for one year and renewed automatically 30 days before they expire. An alert fires if
a certificate in production expires within 14 days. Client certificates for partner systems are renewed by hand; the
partner receives the new certificate two weeks before the switch.
EOF
cat >"$work/handbook/docs/pagination.md" <<'EOF'
# Pagination

List endpoints return at most 100 items per page. The response carries a cursor for the next page; clients pass it
back unchanged and never build it themselves. Offsets are not supported, because they skip or repeat items when the
list changes between two requests.
EOF
cat >"$work/handbuch/docs/gebuehren.md" <<'EOF'
# Gebühren

Die Gebühr für eine Bewilligung setzt sich aus einer Grundgebühr von 80 Franken und einem Zuschlag von 40 Franken
pro Veranstaltungstag zusammen. Gemeinnützige Vereine mit Sitz in der Gemeinde erhalten eine Ermässigung von
50 Prozent auf die gesamte Gebühr. Die Rechnung wird mit der Verfügung verschickt und ist innert 30 Tagen zu bezahlen.
EOF
cat >"$work/handbuch/docs/fristen.md" <<'EOF'
# Fristen

Ein Gesuch muss spätestens 30 Tage vor dem Anlass eingereicht werden, bei Anlässen mit mehr als 1000 Personen
60 Tage vorher. Verspätete Gesuche werden nur geprüft, wenn die Sicherheit trotzdem gewährleistet werden kann.
Die Behörde entscheidet innert 20 Arbeitstagen nach Eingang des vollständigen Gesuchs.
EOF
cat >"$work/handbuch/docs/statusmodell.md" <<'EOF'
# Statusmodell

Ein Gesuch ist eingereicht, in Prüfung, bewilligt, abgelehnt oder zurückgezogen. Nur die Sachbearbeitung kann ein
Gesuch von «in Prüfung» nach «bewilligt» oder «abgelehnt» setzen. Ein abgelehntes Gesuch kann nicht wieder geöffnet
werden; die Gesuchstellerin reicht stattdessen ein neues Gesuch ein.
EOF
cat >"$work/handbuch/docs/datenschutz.md" <<'EOF'
# Datenschutz

Personendaten der Gesuchstellenden werden zwei Jahre nach dem Anlass gelöscht. Auswertungen enthalten nur
anonymisierte Zahlen. Auskunftsbegehren beantwortet die Fachstelle Datenschutz innert 30 Tagen.
EOF
cat >"$work/handbuch/docs/barrierefreiheit.md" <<'EOF'
# Barrierefreiheit

Das Portal erfüllt die Richtlinien für barrierefreie Webinhalte auf Stufe AA. Alle Formulare lassen sich mit der
Tastatur bedienen, und Fehlermeldungen werden von Bildschirmlesern vorgelesen.
EOF
fixture handbook
fixture handbuch

export SPRING_APPLICATION_JSON
SPRING_APPLICATION_JSON=$(jq -nc --arg handbook "file://$work/handbook" --arg handbuch "file://$work/handbuch" \
    '{jeap: {context: {repositories: [
        {id: "handbook", corpus: "manuals", uri: $handbook, branch: "main"},
        {id: "handbuch", corpus: "manuals", uri: $handbuch, branch: "main"}]}}}')
granite=(--jeap.context.embedding.model-uri="file:$model_dir/model.onnx"
         --jeap.context.embedding.model-sha256="$model_sha256"
         --jeap.context.embedding.tokenizer-uri="file:$model_dir/tokenizer.json"
         --jeap.context.embedding.tokenizer-sha256="$tokenizer_sha256"
         --jeap.context.embedding.pooling=cls
         --jeap.context.embedding.languages=en,de)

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
repositories="$service/api/repositories"

start_service() {
    java -jar context-service/target/context-service.jar "$@" >>"$work/service.log" 2>&1 &
    pids+=("$!")
    curl -fs --retry 120 --retry-connrefused --retry-delay 1 -H "Authorization: Bearer $reader" \
        "$repositories" -o /dev/null
}
stop_service() {
    kill "${pids[-1]}"
    wait "${pids[-1]}" 2>/dev/null || true
    unset 'pids[-1]'
}
state() {
    curl -fsS -H "Authorization: Bearer $reader" "$repositories"
}
# Indexes both repositories and waits until each has finished a run that started after the request.
index_all() {
    local before
    before=$(state | jq -c 'map({(.id): .status.lastRunAt}) | add')
    [[ $(curl -sS -o /dev/null -w '%{http_code}' -X POST -H "Authorization: Bearer $indexer" \
        "$repositories/indexing") == 202 ]]
    local deadline=$((SECONDS + 300))
    until state | jq -e --argjson before "$before" \
            'length == 2 and all(.status != null and .status.running == false
                and .status.lastRunAt != $before[.id] and .status.lastRunAt != null)' >/dev/null; do
        if ((SECONDS >= deadline)); then
            echo "Indexing did not complete: $(state)" >&2
            exit 1
        fi
        sleep 1
    done
}

# The stateless MCP endpoint can return JSON or a single SSE message.
mcp() {
    curl -fsS --max-time 60 -H "Authorization: Bearer $reader" -H 'Content-Type: application/json' \
        -H 'Accept: application/json, text/event-stream' "$service/mcp" -d "$1" \
        | jq -cR 'sub("^data: *"; "") | fromjson? // empty'
}
# The rank (1 to 3) of a file in the results of query_codebase, 0 if it is not among them.
rank() {
    mcp "$(jq -nc --arg q "$1" '{jsonrpc: "2.0", id: 2, method: "tools/call",
            params: {name: "query_codebase", arguments: {corpus: "manuals", query: $q, limit: 3}}}')" \
        | jq -r --arg file "$2" '(.result.structuredContent // (.result.content[0].text | fromjson)).results
            | map(.repository + ":" + .filePath) | (index($file) // -1) + 1'
}
german_question="Wie verhindere ich Nachrichtenverlust, falls meine Anwendung zwischen Speichern und Versenden abstürzt?"
german_expected=handbook:docs/outbox.md
english_question="How is the fee for a permit calculated, and is there a discount for non-profit associations?"
english_expected=handbuch:docs/gebuehren.md

start_service
index_all
state | jq -e 'all(.status.lastRunOutcome == "INDEXED")' >/dev/null
default_german=$(rank "$german_question" "$german_expected")
default_english=$(rank "$english_question" "$english_expected")
stop_service

start_service "${granite[@]}"
index_all
if ! state | jq -e 'all(.status.lastRunOutcome == "INDEXED" and .status.active.reusedFiles == 0)' >/dev/null; then
    echo "The switch to granite did not embed every file again: $(state)" >&2
    exit 1
fi
mcp '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' \
    | jq -e '.result.tools[] | select(.name == "query_codebase")
        | .description | contains("The semantic search understands English and German")' >/dev/null
granite_german=$(rank "$german_question" "$german_expected")
granite_english=$(rank "$english_question" "$english_expected")

printf 'Rank among the first 3 results (0: not among them)    default  granite\n'
printf '  German question, English content (%s)  %7s  %7s\n' "$german_expected" "$default_german" "$granite_german"
printf '  English question, German content (%s)  %7s  %7s\n' "$english_expected" "$default_english" "$granite_english"
if ((granite_german == 0 || granite_english == 0)); then
    echo "granite did not find the content in the other language among the first 3 results." >&2
    exit 1
fi
echo "Model switch, search languages and search across English and German verified."
