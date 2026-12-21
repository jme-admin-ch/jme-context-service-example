# jme-context-service-example

This example uses jEAP Context Service 3.0.0 to index two public Git repositories and search them over the Model Context Protocol (MCP). The `libraries` corpus contains the source code of `jeap-crypto`. The `documentation` corpus contains the jEAP documentation from `jeap`. You can find both repository URLs and their corpus assignments in the [Context Service configuration](context-service/src/main/resources/application.yml).

| Component | Local port | Purpose |
| --- | ---: | --- |
| [context-service](context-service) | 8080 | Indexes repositories through the REST API and exposes search tools at `/mcp`. |
| [context-auth](context-auth/src/main/resources/application.yml) | 8180 | Issues separate OAuth tokens for indexing and reading. |
| [PostgreSQL with pgvector](compose.yaml) | 5432 | Stores the index and embeddings. |

## Prerequisites

Use JDK 25, Docker with Compose, Git, curl and jq. All three ports in the table must be available. Run the commands below from the repository root.

## Build

Build both applications with the Maven wrapper.

```sh
./mvnw verify
```

If Maven cannot resolve `ch.admin.bit.jeap:jeap-context-service-instance:3.0.0`, install the tagged release from the [Context Service source repository](https://github.com/jeap-admin-ch/jeap-context-service), then repeat the build.

```sh
git clone --depth 1 --branch v3.0.0 https://github.com/jeap-admin-ch/jeap-context-service.git ../jeap-context-service-v3.0.0
(
  cd ../jeap-context-service-v3.0.0 &&
  ./mvnw -B -ntp versions:set -DnewVersion=3.0.0 -DgenerateBackupPoms=false &&
  ./mvnw -B -ntp -Dmaven.test.skip=true install
) && ./mvnw verify
```

## Tests

After the build, run the smoke test with Bash before starting the services manually.

```sh
./scripts/smoke-test.sh
```

The test starts both applications and a fresh database. It verifies that the reader gets HTTP 403 when starting an index run, that the indexer can index a local Git fixture, and that an MCP search returns the expected file. It removes its test database when it finishes.

To check the multilingual embedding model granite-embedding-107m-multilingual, run the multilingual test.

```sh
./scripts/multilingual-test.sh
```

The test takes the model from its Maven artifact `ch.admin.bit.jeap:jeap-embedding-model-granite-embedding-107m-multilingual` and unpacks it into `target/models`, as an instance unpacks it into an image layer of its own. It indexes an English and a German Git fixture with the default model, then restarts the Context Service with granite. It verifies that the switch embeds every file again, that the search tools name English and German, and that a German question finds the English content and an English question the German content. It prints the ranks both models give and removes its test database when it finishes.

## Run

Start PostgreSQL and wait for it to become ready.

```sh
docker compose up -d --wait
```

Start the OAuth mock in one terminal and wait for it to start.

```sh
./mvnw -f context-auth/pom.xml spring-boot:run
```

Start the Context Service in a second terminal.

```sh
./mvnw -f context-service/pom.xml spring-boot:run
```

## Try it

### Start indexing

In a third terminal, get tokens for the two local demo clients. Start indexing as `context-indexer` and check progress as `context-reader`.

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

The POST returns HTTP 202. Repeat the GET until both repositories show `INDEXED` or `UP_TO_DATE` with a positive chunk count.

### Search a corpus

Connect a Streamable HTTP MCP client to `http://localhost:8080/mcp`. Set the `Authorization` header to `Bearer` followed by a space and the value of `$READER`. Try these tool calls:

| Tool | Arguments | Result |
| --- | --- | --- |
| `get_statistics` | `{"corpus":"documentation"}` | Index statistics for the jEAP documentation. |
| `query_codebase` | `{"corpus":"libraries","query":"encrypt","limit":3}` | Up to three matching excerpts from `jeap-crypto`, with file paths. |

Stop both Java processes with Ctrl+C and run `docker compose down`. The `context-data` volume retains the index for the next run.
