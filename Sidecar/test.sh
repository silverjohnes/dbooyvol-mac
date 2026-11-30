#!/bin/sh
# Runs the sidecar's plain-Java self-tests (no JUnit dependency).
set -e
cd "$(dirname "$0")"
OUT=build/test-classes
rm -rf "$OUT"
mkdir -p "$OUT"
javac --release 11 -encoding UTF-8 -d "$OUT" $(find src/main/java src/test/java -name '*.java')
java -cp "$OUT" silver.dbooyvol.SqlBinderTest
