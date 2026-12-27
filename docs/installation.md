# Installation

lore needs a database: PostgreSQL, MySQL 8 or MariaDB. The quickest way to
lore and PostgreSQL together is Docker.

## With Docker Compose

The repository's `compose.yaml` runs lore and PostgreSQL together. The image
is built from the checkout with the decks lore uses, which git does not carry:
`scripts/vendor.sh` fetches them, and needs `git` and
[Jennifer](https://jennifer-lang.dev/) 0.31.0 or newer. The database's password
is a compose secret, made once:

```sh
git clone https://github.com/jennifer-language/lore.git
cd lore
scripts/vendor.sh
(umask 077; openssl rand -hex 24 > db_password)
docker compose up
```

Then open <http://localhost:8080>. Use `localhost`, not another name for
your machine: lore's session cookie is marked secure, which browsers accept
over plain HTTP only from `localhost`.

The first start creates the database tables, writes a front page and adds
the user `admin` with a generated password, printed once in the log:

```sh
docker compose logs lore | grep "created the admin"
```

Sign in with it; lore asks you to choose your own password right away.

To fill the wiki from a folder of `.md` and `.rst` files:

```sh
docker compose run --rm -v "$PWD/pages:/import:ro" lore import source /import
```

## The Docker image

The image is `ghcr.io/jennifer-language/lore`. Its working directory is
`/etc/lore`, where it reads an optional `lore.toml` or `.env`; every setting
can also be an environment variable (see [Configuration](configuration.md)).
The image runs `lore serve` by default, and any other command when given
one:

```sh
docker run --rm -e LORE_DATABASE_FILE=/run/secrets/lore_db \
  ghcr.io/jennifer-language/lore user add alice --role edit
```

It carries DejaVu Sans as its PDF font and `git` for publishing to git
repositories, and a health check (`lore health`).

## On Unraid

Templates for two containers, lore and its database: see [Unraid](unraid.md).

## On Arch Linux

Each release has an Arch package (and its `PKGBUILD`, for the AUR); it
needs a `jennifer` package beside it.

```sh
sudo pacman -U lore-0.1.0-1-any.pkg.tar.zst
```

It installs lore under `/usr/share/lore`, the command `lore`, the man page
`lore(1)` and a systemd service, `lore.service`, which runs `lore serve` as
the user `lore`:

- settings in `/etc/lore/lore.toml`, variables (`LORE_LISTEN` and the like)
  in `/etc/lore/lore.env`; both are kept over upgrades;
- the database's connection string in `/etc/lore/database`, which you
  create, as root, with mode 0600. The service gets it as a systemd
  credential that only it can read;
- sessions in `/var/lib/lore`, so a restart signs nobody out.

```sh
echo 'postgres://lore:secret@localhost/lore' | sudo tee /etc/lore/database >/dev/null
sudo chmod 600 /etc/lore/database
sudo env LORE_CONFIG=/etc/lore/lore.toml LORE_DATABASE_FILE=/etc/lore/database lore init
sudo systemctl enable --now lore
```

Other commands run the same way, as root with those two variables, such as
`lore user add alice`. After an upgrade that changes the database tables,
the service refuses to start until `lore init` (run the same way) has
updated them; it leaves the pages and users alone. Or set `LORE_MIGRATE=1`
in `lore.env`.

The service is locked down: it can write only `/var/lib/lore`. A publish
target elsewhere needs its folder opened, with `systemctl edit lore`:

```ini
[Service]
ReadWritePaths=/srv/wiki-export
```

## Without Docker

lore runs on the Jennifer interpreter, version 0.31.0 or later. A release's
tarball, `lore-0.1.0.tar.gz`, is ready to run: unpack it and use its
`bin/lore`. From a checkout, copy the decks lore uses into `vendor/` once:

```sh
scripts/vendor.sh
export LORE_DATABASE=postgres://lore:secret@localhost/lore
bin/lore serve --migrate
```

`--migrate` creates or updates the database tables; without it, `lore serve`
refuses a database whose tables are not current. `lore init` creates the
tables, the front page and the first admin without serving.

A database on another host is reached over TLS, verified; a database on the
same host (`localhost` or a Unix socket) needs none.
