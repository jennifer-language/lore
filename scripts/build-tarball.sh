#!/bin/sh
# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
#
# Build the release tarball: the runtime tree the Arch package installs, laid
# out so it can be unpacked anywhere and run in place (bin/lore serve).
#
# Not GitHub's source archive, which carries the tests, the CI config and the
# sso test stack: this one holds what a working install needs, the files the
# service and the man page are installed from, and the manual's Markdown.
#
# Usage:
#   scripts/build-tarball.sh <version> <out-dir> [<tree>]
#
# <tree> is the checkout to package, by default the one this script is in. The
# release pipeline packages a tag with the scripts of the commit it runs, so a
# release made by hand for an older tag still gets today's packaging.
#
# Output:
#   <out-dir>/lore-<version>.tar.gz          unpacks to lore-<version>/
#   <out-dir>/lore-<version>.tar.gz.sha256

set -eu

if [ $# -lt 2 ] || [ $# -gt 3 ]; then
    echo "usage: $0 <version> <out-dir> [<tree>]" >&2
    exit 2
fi

VERSION="$1"
OUT="$2"
NAME="lore-$VERSION"

HERE="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
ROOT="$(cd "${3:-$HERE}" && pwd)"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
chmod 755 "$STAGE"

TREE="$STAGE/$NAME"

# The vendored decks, at the commits camcorder.lock pins, which the imports
# find in vendor/ beside src/. vendor/ is not in git, so the tree has to be
# vendored first.
if [ ! -d "$ROOT/vendor" ]; then
    echo "$ROOT/vendor is missing: run scripts/vendor.sh there first" >&2
    exit 1
fi

# `$1` relative to ROOT, into the same place under TREE, every file but the
# test overlays, which nothing imports at run time. Sorted, so the copy order
# is a property of the tree and not of the filesystem.
copyTree() {
    (cd "$ROOT" && find "$1" -type f ! -name '*_test.j' | LC_ALL=C sort) |
        while read -r f; do
            install -Dm644 "$ROOT/$f" "$TREE/$f"
        done
}

# bin/, src/, templates/, static/ and vendor/ stay siblings: the launcher
# finds the rest from its own resolved path.
install -Dm755 "$ROOT/bin/lore" "$TREE/bin/lore"
copyTree src
copyTree templates
copyTree static
copyTree vendor
for f in deck.toml camcorder.lock compose.yaml README.md CHANGELOG.md LICENSE.md \
    packaging/archlinux/lore.service packaging/archlinux/lore.sysusers \
    packaging/archlinux/lore.toml packaging/archlinux/lore.env packaging/man/lore.1; do
    install -Dm644 "$ROOT/$f" "$TREE/$f"
done

# The manual's Markdown, readable as it is.
(cd "$ROOT" && find docs -type f -name '*.md' | LC_ALL=C sort) |
    while read -r f; do
        install -Dm644 "$ROOT/$f" "$TREE/$f"
    done

mkdir -p "$OUT"
OUT_ABS="$(cd "$OUT" && pwd)"

# Reproducible: a fixed member order, no uid/gid or user names from the build
# host, and one timestamp for every entry. The timestamp is SOURCE_DATE_EPOCH
# when set (the release pipeline passes the tag's commit date), else the
# packaged tree's HEAD commit date, else the newest staged file's (which is not
# reproducible: `install` stamps each copy with the time it ran).
if [ -z "${SOURCE_DATE_EPOCH:-}" ]; then
    SOURCE_DATE_EPOCH="$(git -C "$ROOT" log -1 --format=%ct 2>/dev/null || true)"
fi
if [ -z "${SOURCE_DATE_EPOCH:-}" ]; then
    SOURCE_DATE_EPOCH="$(
        find "$TREE" -type f -printf '%T@\n' | cut -d. -f1 | sort -n | tail -1
    )"
fi

tar --create --gzip \
    --directory "$STAGE" \
    --sort=name \
    --owner=0 --group=0 --numeric-owner \
    --mode='u+rwX,go+rX,go-w' \
    --mtime="@$SOURCE_DATE_EPOCH" \
    --file "$OUT_ABS/$NAME.tar.gz" \
    "$NAME"

(cd "$OUT_ABS" && sha256sum "$NAME.tar.gz" > "$NAME.tar.gz.sha256")

echo "built $OUT_ABS/$NAME.tar.gz"
