#!/bin/sh
# SPDX-License-Identifier: LGPL-3.0-only
#
# Check lore in sso mode, as compose.sso.yaml runs it: through Traefik and
# Authelia with the users scripts/sso-setup.sh made (their passwords in
# SSO_ALICE_PASSWORD and SSO_BOB_PASSWORD). CI runs it; it also runs
# against a local `docker compose -f compose.yaml -f compose.sso.yaml up`.
set -eu

port=${LORE_SSO_PORT:-8443}
project=${COMPOSE_PROJECT_NAME:-lore}
wiki="https://wiki.lore.test:$port"
auth="https://auth.lore.test:$port"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

get() {
    curl -sk --resolve "wiki.lore.test:$port:127.0.0.1" \
        --resolve "auth.lore.test:$port:127.0.0.1" "$@"
}

fail() {
    echo "FAIL  $*" >&2
    exit 1
}

ok() {
    echo "ok    $*"
}

for i in $(seq 1 60); do
    [ "$(get -o /dev/null -w '%{http_code}' "$auth/api/health")" = 200 ] && break
    sleep 2
done

# signIn USER PASSWORD: Authelia's session cookie in $tmp/USER.
signIn() {
    get -c "$tmp/$1" -H 'Content-Type: application/json' \
        -d "{\"username\":\"$1\",\"password\":\"$2\",\"keepMeLoggedIn\":false}" \
        "$auth/api/firstfactor" | grep -q '"status":"OK"' || fail "$1 cannot sign in"
}

status() {
    get -o /dev/null -w '%{http_code}' "$@"
}

[ "$(status "$wiki/")" = 302 ] || fail "a reader who is not signed in is not sent to the portal"
ok "a reader who is not signed in is sent to the portal"

signIn alice "$SSO_ALICE_PASSWORD"
signIn bob "$SSO_BOB_PASSWORD"
for i in $(seq 1 30); do
    [ "$(status -b "$tmp/alice" "$wiki/healthz")" = 200 ] && break
    sleep 2
done
get -b "$tmp/alice" "$wiki/" | grep -q '<span>alice</span>' || fail "lore does not name alice"
ok "lore names the user Authelia vouches for"

[ "$(status -b "$tmp/alice" "$wiki/edit/Home")" = 200 ] || fail "alice (editors) may not edit"
[ "$(status -b "$tmp/bob" "$wiki/edit/Home")" = 403 ] || fail "bob (no group) may edit"
ok "the groups header decides: alice edits, bob does not"

[ "$(status -b "$tmp/bob" -H 'Remote-Groups: editors' "$wiki/edit/Home")" = 403 ] ||
    fail "bob's own Remote-Groups header reached lore"
ok "a client's own Remote-* headers are dropped by Traefik"

direct=$(docker run --rm --network "${project}_edge" curlimages/curl:8.11.1 \
    -s -o /dev/null -w '%{http_code}' -H 'Remote-User: admin' http://lore:8080/)
[ "$direct" = 403 ] || fail "lore took Remote-User from outside the proxy ($direct)"
ok "lore refuses Remote-* headers that do not come from Traefik"

[ "$(status -b "$tmp/alice" "$wiki/password")" = 404 ] || fail "sso mode has a password page"
ok "no password pages in sso mode"
echo "sso: all checks passed"
