#!/bin/sh
# SPDX-License-Identifier: LGPL-3.0-only
#
# Make what compose.sso.yaml needs and the repository must never hold:
# Authelia's three secrets and its users file, in sso/secrets/ (mode 0700,
# files 0600). Two users: alice (in editors) and bob (in no group), their
# passwords from SSO_ALICE_PASSWORD / SSO_BOB_PASSWORD or made here and
# printed once. Run it once; it refuses to overwrite.
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
dir="$root/sso/secrets"
image=authelia/authelia:4.38.19

if [ -e "$dir" ]; then
    echo "sso/secrets exists already; remove it to start again" >&2
    exit 1
fi
umask 077
mkdir -p "$dir"
chmod 700 "$dir"
for name in session storage jwt; do
    openssl rand -hex 32 > "$dir/$name"
done

alice=${SSO_ALICE_PASSWORD:-$(openssl rand -base64 18)}
bob=${SSO_BOB_PASSWORD:-$(openssl rand -base64 18)}

digest() {
    docker run --rm "$image" authelia crypto hash generate argon2 --password "$1" |
        sed -n 's/^Digest: //p'
}

cat > "$dir/users_database.yml" <<USERS
users:
  alice:
    displayname: 'Alice'
    email: 'alice@lore.test'
    password: '$(digest "$alice")'
    groups: ['editors']
  bob:
    displayname: 'Bob'
    email: 'bob@lore.test'
    password: '$(digest "$bob")'
    groups: []
USERS

if [ -z "${SSO_ALICE_PASSWORD:-}" ]; then
    echo "alice (editors): $alice"
    echo "bob (no group):  $bob"
fi
echo "sso/secrets ready"
