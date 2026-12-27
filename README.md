# Jennifer's Lore

A small wiki written in [Jennifer](https://jennifer-lang.dev/), the
read-write sibling of [grimoire](https://github.com/jennifer-language/grimoire)
and cantrip. Pages are written in Markdown, MyST or reStructuredText and live
in PostgreSQL, MySQL or MariaDB; every save is a revision.

Signed-in users edit, move, delete and restore pages, in folders with
relative links, with a history of every page, search, backlinks, recent
changes and a feed, and a note of who else is editing. Groups decide who
may change which pages, and changes can wait as drafts or for a review. The
wiki exports to Markdown / MyST / reST files, a static HTML site, and PDF,
DOCX and ODT, publishes to folders and git repositories, and has a JSON API.
Users are lore's own (`static` mode) or come from a sign-in portal (`sso`
mode). Diffs, merging and live updates wait for Jennifer's `diff` module and
streaming responses.

The manual is in `docs/`, a [grimoire](https://grimoire.jennifer-lang.dev/)
book published to GitHub Pages (`grimoire build --config grimoire.toml`
builds it locally).

## Quick start

The image is built from the checkout with the decks lore uses, which git does
not carry; `scripts/vendor.sh` fetches them. It needs `git` and
[Jennifer](https://jennifer-lang.dev/) 0.31.1 or newer.

```sh
scripts/vendor.sh
(umask 077; openssl rand -hex 24 > db_password)
docker compose up
```

then <http://localhost:8080> (`localhost`, not another name: the session
cookie is `Secure`, which browsers accept over plain HTTP only there). The
first start adds the user `admin` and prints its password once:

```sh
docker compose logs lore | grep "created the admin"
```

Sign in with it and choose your own. To fill the wiki from a folder of
`.md` / `.rst` files:

```sh
docker compose run --rm -v "$PWD/pages:/import:ro" lore import source /import
```

### Behind an SSO portal

`mode = "sso"` leaves sign-in to a portal such as Authelia, asked by the
reverse proxy (forward-auth); lore takes the user and their groups from the
proxy's `Remote-User` and `Remote-Groups` headers, from the addresses in
`sso.trusted_proxies` only. To try it with Traefik and Authelia:

```sh
scripts/vendor.sh
(umask 077; openssl rand -hex 24 > db_password)
scripts/sso-setup.sh            # prints alice's and bob's passwords
docker compose -f compose.yaml -f compose.sso.yaml up
```

then https://wiki.lore.test:8443 (point `wiki.lore.test` and
`auth.lore.test` at 127.0.0.1 in `/etc/hosts`; the certificate is
Traefik's own). Grants name the portal's groups: `alice` is in `editors`.

## Running it yourself

lore needs an interpreter at its floor (0.31.1) and
a database: PostgreSQL, MySQL 8 or MariaDB.

```sh
scripts/vendor.sh                       # the decks, into vendor/
export LORE_DATABASE=postgres://lore:secret@localhost/lore
bin/lore serve --migrate                # http://localhost:8080
```

Every setting is a `lore.toml` key and a `LORE_*` variable; `.env.example`
lists them all, and an unknown `LORE_*` variable stops lore. Secrets can be
read from files (`LORE_DATABASE_FILE`), and `.env` files must be readable by
their owner only. Over plain HTTP anywhere but `localhost`, set
`JENNIFER_WEB_INSECURE_COOKIES=1` (development only), or browsers drop the
session cookie.

Releases carry a tarball to run in place and an Arch package with a
systemd service (`packaging/archlinux/`); the image is
`ghcr.io/jennifer-language/lore`, with templates for Unraid
(`packaging/unraid/`, [manual](docs/unraid.md)).

## Commands

```
lore init                  create the schema, the front page and an admin
lore serve [--migrate]     serve the wiki
lore user add NAME [--role read|edit|admin] [--password-stdin]
                           without --password-stdin, a generated password,
                           printed once and changed at the first sign-in
lore user passwd NAME [--password-stdin]
lore user remove NAME      their revisions keep their name
lore user remove NAME --anonymize --reason TEXT
                           their name replaced on every revision
lore user list
lore group add|remove|list|members|grant|revoke ...
                           groups, their members and their permissions
lore policy set PREFIX optional|required|inherit, lore policy list
lore check [--settings]    find damage and broken links; show the settings
lore export source|html OUT [--to markdown] [--with-authors] [--strict] ...
lore export pdf|docx|odt FILE [--prefix P] [--pdfa]
                           the wiki as files, a static site, or a book
lore publish [NAME]        export to the [[publish]] targets of lore.toml
lore token add NAME --user U --scope read|propose|edit|review|admin [--prefix P] [--expires 90d]
lore token list | remove NAME
                           API tokens for /api/v1 (see /api/v1/openapi.json)
lore health                ask a running server's /healthz
lore import source DIR     a folder of .md / .rst files into pages
lore import docx|odt FILE [--name PAGE], lore import dokuwiki DIR [--prefix P]
lore convert PAGE FORMAT   save a page in another format
lore purge PAGE REV --reason TEXT, lore audit
                           blank an old revision's text; list what was
lore dump --out FILE, lore load FILE
                           the whole wiki as one file (0600), and back
```

`man lore` has them all, on a packaged install.

## Development

```sh
scripts/test.sh                          # every suite
LORE_TEST_DATABASE=postgres://... scripts/test.sh   # with the database suites
jennifer fmt -w bin/lore src/*.j scripts/*.j
jennifer lint bin/lore src/*.j scripts/*.j
```

The database suites empty the database `LORE_TEST_DATABASE` names.

## Licence

LGPL-3.0-only, see [LICENSE.md](LICENSE.md).
