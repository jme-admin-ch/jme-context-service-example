#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

git clone --depth 1 --branch v0.1.0 https://github.com/jeap-admin-ch/jeap-context-service.git "$work/product"
(
    cd "$work/product"
    ./mvnw -B -ntp versions:set -DnewVersion=0.1.0 -DgenerateBackupPoms=false
    ./mvnw -B -ntp -Dmaven.test.skip=true install
)

./mvnw -B -ntp install
./scripts/smoke-test.sh
