#!/usr/bin/env bash
# Puts a recording into the database: sql/load.sh DIRECTORY SCHEMA
# Which database is up to the variables that psql knows, such as PGHOST and PGDATABASE. A schema of that name is replaced.
set -euo pipefail
from=$(cd "$1" && pwd)
schema=$2
here=$(cd "$(dirname "$0")" && pwd)
[[ $schema =~ ^[a-z][a-z0-9_]*$ && $schema != public && $schema != riscv ]] || { echo "not a good name for a schema: $schema" >&2; exit 2; }

{
    echo "set client_min_messages = warning;"
    echo "begin;"
    echo "drop schema if exists $schema cascade;"
    echo "create schema $schema;"
    cat "$here/processor.sql"
    echo "set local search_path = $schema, riscv;"
    cat "$here/decode.sql" "$here/tables.sql"
    for table in symbol instruction start_register start_control start_memory step trap control outside; do
        echo "\\copy $table from '$from/$table.copy'"
    done
    cat "$here/keys.sql" "$here/flow.sql" "$here/check.sql" "$here/questions.sql" "$here/computer.sql"
    echo "commit;"
} | psql --no-psqlrc --quiet --set ON_ERROR_STOP=1 >/dev/null
