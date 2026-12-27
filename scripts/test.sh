#!/bin/sh
# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
#
# Run every test suite in src/, or the named ones.
#
#   scripts/test.sh              # everything
#   scripts/test.sh names store  # just these
#
# Each src/NAME_test.j is a white-box overlay on src/NAME.j. The store, cache,
# dump, importer, lore and web suites need a database: LORE_TEST_DATABASE names one
# they may empty (CI starts PostgreSQL as a service container; locally
# `docker compose up db` or any scratch database). Without it they run only
# their parts that need none, and this script says so.
#
# JENNIFER is split on whitespace, so it can be a whole command, as in CI:
#
#   JENNIFER="docker run --rm --network host -e LORE_TEST_DATABASE \
#       -v $PWD:/work ghcr.io/jennifer-language/jennifer:0.31.0" scripts/test.sh

set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

JENNIFER=${JENNIFER:-jennifer}

if [ "$#" -gt 0 ]; then
    files=""
    for name in "$@"; do
        file="src/${name%_test}_test.j"
        [ -f "$file" ] || { echo "no such test: $file" >&2; exit 2; }
        files="$files $file"
    done
else
    files=$(ls src/*_test.j)
fi

untested=""
for src in src/*.j; do
    case "$src" in *_test.j) continue;; esac
    [ -f "${src%.j}_test.j" ] || untested="$untested $(basename "$src")"
done

total=0
failed=0
failing=""

for file in $files; do
    # shellcheck disable=SC2086
    out=$($JENNIFER test "$file" 2>&1) || true
    line=$(printf '%s\n' "$out" | grep -E '^[0-9]+ passed' || true)
    if [ -z "$line" ]; then
        printf '%-20s ERROR\n' "$(basename "$file")"
        printf '%s\n' "$out" | sed 's/^/    /'
        failed=$((failed + 1))
        failing="$failing $(basename "$file")"
        continue
    fi
    n=$(printf '%s' "$line" | sed 's/ passed.*//')
    bad=$(printf '%s' "$line" | sed 's/.*passed, //;s/ failed.*//')
    total=$((total + n))
    if [ "$bad" -eq 0 ]; then
        printf '%-20s %3d ok\n' "$(basename "$file")" "$n"
    else
        printf '%-20s %3d ok, %d FAILED\n' "$(basename "$file")" "$n" "$bad"
        printf '%s\n' "$out" | grep -v '^PASS' | sed 's/^/    /'
        failed=$((failed + bad))
        failing="$failing $(basename "$file")"
    fi
done

echo
if [ -n "$untested" ]; then
    echo "no test file for:$untested"
fi
if [ -z "${LORE_TEST_DATABASE:-}" ]; then
    echo "LORE_TEST_DATABASE is not set: the database tests did not run"
fi

if [ "$failed" -eq 0 ]; then
    echo "$total tests passed"
    exit 0
fi

echo "$total passed, $failed failed in:$failing"
exit 1
