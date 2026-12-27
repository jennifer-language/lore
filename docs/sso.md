# Single sign-on

With `mode = "sso"`, a sign-in portal such as [Authelia](https://www.authelia.com/)
decides who a user is. The reverse proxy (Traefik, nginx, Caddy) asks the
portal about every request (forward-auth) and passes the answer to lore as
headers:

| Header | Holds |
|---|---|
| `Remote-User` | the user |
| `Remote-Groups` | their groups, comma-separated |
| `Remote-Email` | their address |
| `Remote-Name` | their name |

lore believes these headers **only from the proxy**: list its address in
`sso.trusted_proxies`. A request from anywhere else that carries one of them
is refused (403) and logged, rather than served as anonymous, so a
misconfigured proxy shows at once.

```toml
mode = "sso"

[sso]
trusted_proxies = ["172.30.0.2"]          # CIDRs, addresses, or "unix:"
logout_url = "https://auth.example.org/logout"
```

- A request from the proxy without `Remote-User` is anonymous: a public
  wiki behind a proxy that lets readers through.
- Groups are read from every request, so a user removed from a group in the
  portal loses its permissions at once. Grant permissions to the portal's
  group names (`lore group add` registers a name first). Membership is the
  portal's; lore keeps none.
- lore keeps no passwords: the password pages do not exist, and **Sign out**
  goes to `logout_url`.
- For the header's **Sign in** link to work on a public wiki, the proxy must
  ask for sign-in on `/login`.
- lore records each user the first time it sees them, with their groups, for
  their API tokens: a token acts with the groups of its user's last visit,
  and with none once that is longer ago than `sso.groups_max_age` (30 days).
- The API authenticates its own tokens: let `/api/` through the proxy
  without forward-auth. lore refuses the identity headers there.

## Trying it

`compose.sso.yaml` adds Traefik and Authelia to the quick start, with two
test users: `alice` (in `editors`) and `bob` (in no group).

```sh
scripts/vendor.sh                  # the decks, which git does not carry
(umask 077; openssl rand -hex 24 > db_password)
scripts/sso-setup.sh               # Authelia's secrets and users; prints the passwords
docker compose -f compose.yaml -f compose.sso.yaml up
```

Point `wiki.lore.test` and `auth.lore.test` at `127.0.0.1` in `/etc/hosts`,
then open <https://wiki.lore.test:8443> (the certificate is Traefik's own).
Traefik drops any `Remote-*` header a client sends before it asks Authelia,
and lore publishes no port of its own: only Traefik reaches it.
`scripts/sso-check.sh` runs the checks the project's CI runs against this
setup.

## OpenID Connect

With `mode = "oidc"`, lore signs readers in through an OpenID Connect
provider itself (Authelia, Keycloak, authentik, Entra ID, ...), with no
forward-auth proxy in front. **Sign in** sends the reader to the provider
and back to `base_url` + `/oidc/callback`; lore checks the ID token (its
signature by the provider's keys, issuer, audience, expiry, nonce) and takes
the user and their groups from its claims.

```toml
mode = "oidc"
base_url = "https://wiki.example.org"

[oidc]
issuer = "https://auth.example.org"
client_id = "lore"
# groups_claim = "groups"   # the claim with the user's groups
```

The client secret is a variable only, `LORE_OIDC_CLIENT_SECRET` (or
`LORE_OIDC_CLIENT_SECRET_FILE`). Register lore at the provider as a
confidential client with the redirect URI `https://wiki.example.org/oidc/callback`
and the scopes `openid profile email groups`.

As in `sso` mode, the provider keeps the users and their groups, and lore's
grants name those groups (`admins` must be a group there for anyone to be
an admin). A user's groups are those of their last sign-in, for the browser
and for their API tokens; **Sign out** signs out at the provider too when it
offers that. lore asks the provider for its endpoints and keys when it
starts, so a wrong issuer stops `lore serve` at once.
