# JME Context Service example

Index two public Git repositories and search them over MCP. The example runs the jEAP Context Service 0.1.0, a local OAuth mock and PostgreSQL 17 with pgvector. All three listen on loopback. You need Java 25, Docker Compose, Git, curl and jq.

## Build

If your Maven repository already provides `ch.admin.bit.jeap:jeap-context-service-instance:0.1.0`, build the example with `./mvnw verify`. Otherwise, build and install the release from the [jEAP Context Service source repository](https://github.com/jeap-admin-ch/jeap-context-service). Run the following commands from the example directory using the release tag `v0.1.0`.

```sh
git clone --depth 1 --branch v0.1.0 https://github.com/jeap-admin-ch/jeap-context-service.git ../jeap-context-service-v0.1.0
(
  cd ../jeap-context-service-v0.1.0
  ./mvnw -B -ntp versions:set -DnewVersion=0.1.0 -DgenerateBackupPoms=false &&
    ./mvnw -B -ntp -Dmaven.test.skip=true install
)
./mvnw verify
```

After building, run `./scripts/smoke-test.sh` to verify OAuth roles, indexing and MCP search using a local Git fixture. The test needs Bash, free ports 5432, 8080 and 8180, and the tools listed above. It starts its own database and removes its test volume when it finishes.

## Run locally

Start the database, then run each application in its own terminal.

```sh
docker compose up -d --wait
```

```sh
./mvnw -f context-auth/pom.xml spring-boot:run
```

```sh
./mvnw -f context-service/pom.xml spring-boot:run
```

## Index and search

The mock issues separate tokens for indexing and reading. These credentials are local demo fixtures.

```sh
token() {
  curl -fsS --data grant_type=client_credentials --data-urlencode "client_id=$1" \
    --data-urlencode "client_secret=$2" http://localhost:8180/oauth2/token | jq -er .access_token
}

INDEXER=$(token context-indexer local-indexer)
READER=$(token context-reader local-reader)

curl -fsS -o /dev/null -w '%{http_code}\n' -X POST -H "Authorization: Bearer $INDEXER" \
  http://localhost:8080/api/repositories/indexing
curl -fsS -H "Authorization: Bearer $READER" http://localhost:8080/api/repositories \
  | jq '.[] | {id, corpus, outcome: .status.lastRunOutcome, chunks: .status.active.chunks}'
```

The POST returns HTTP 202. Repeat the GET until you see `INDEXED` or `UP_TO_DATE`. Connect a streamable HTTP MCP client to `http://localhost:8080/mcp` with the header `Authorization: Bearer <reader token>`. Call `get_statistics` with `{"corpus":"libraries"}` to see the indexed code, or with `{"corpus":"documentation"}` for the jEAP documentation.

Stop both Java processes with Ctrl+C and the database with `docker compose down`. Compose retains the index in the `context-data` volume for the next run.
