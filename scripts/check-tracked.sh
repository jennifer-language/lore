#!/bin/sh
# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
#
# What git tracks is what CI and the image get:
#
#   scripts/check-tracked.sh
#
# - every script, template, static and packaging file a workflow, the
#   Dockerfile, a PKGBUILD or build-tarball.sh names is tracked, and a script a workflow runs is executable;
# - bin/lore is tracked executable;
# - nothing that must stay out is tracked: vendor/, .jvc/, .env files
#   (.env.example aside), secrets.

set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

if ! git rev-parse --git-dir > /dev/null 2>&1; then
    echo "not a git checkout; nothing to check" >&2
    exit 0
fi

fail=0

mode() {
    git ls-files -s "$1" | cut -d' ' -f1
}

named=$(grep -ohE '(scripts|packaging|templates|static)/[A-Za-z0-9_./-]+\.(sh|j|tmpl|css|js|service|sysusers|install|toml|env|md|1)' \
    .github/workflows/*.yml Dockerfile packaging/archlinux/PKGBUILD* scripts/build-tarball.sh \
    2>/dev/null | sort -u || true)
for file in $named bin/lore $(ls templates/*.tmpl static/*); do
    [ -e "$file" ] || continue
    if ! git ls-files --error-unmatch "$file" > /dev/null 2>&1; then
        echo "FAIL  $file is not tracked; run: git add $file" >&2
        fail=1
        continue
    fi
    case "$file" in
        *.sh|bin/lore)
            if [ "$(mode "$file")" != 100755 ]; then
                echo "FAIL  $file is tracked without its execute bit;" \
                    "run: chmod +x $file && git add $file" >&2
                fail=1
            fi
            ;;
    esac
done

for file in $(git ls-files vendor .jvc '.env*' db_password 'secrets/*' 'sso/secrets/*'); do
    case "$file" in .env.example) continue;; esac
    echo "FAIL  $file must not be tracked; run: git rm --cached $file" >&2
    fail=1
done

if [ "$fail" -eq 0 ]; then
    echo "every file the build needs is tracked, and nothing that must stay out"
fi
exit "$fail"
