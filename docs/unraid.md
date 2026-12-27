# Unraid

Two containers from templates in the repository: `lore-db` (PostgreSQL) and
`lore`. The database has no network; lore reaches it over a Unix socket in a
folder both share.

| Host path | Holds |
|---|---|
| `/mnt/user/appdata/lore-db` | the database: pages, revisions, files, users |
| `/mnt/user/appdata/lore` | an optional `lore.toml`, and the sessions |
| `/var/run/lore-db` | the socket; Docker makes it again after a reboot |

## Installing

1. In Unraid's terminal, fetch the templates:

   ```sh
   cd /boot/config/plugins/dockerMan/templates-user
   url=https://raw.githubusercontent.com/jennifer-language/lore/main/packaging/unraid
   wget -O my-lore-db.xml "$url/lore-db.xml"
   wget -O my-lore.xml "$url/lore.xml"
   ```

2. **Docker > Add Container**, template `lore-db`: type a long random
   **Password** and apply. PostgreSQL asks for it; lore does not use it.
3. **Add Container** again, template `lore`: set the port, the public address
   and who may read, and apply.
4. Open the log of `lore` and copy the password of the user `admin`, from the
   line `created the admin`. It is printed once.
5. On the Docker page, switch **Autostart** on for both, `lore-db` above
   `lore`. If lore starts first, it restarts until the database answers.

Reading works at `http://TOWER:8080` right away. Signing in needs HTTPS.

## HTTPS

lore's session cookie is marked secure, so a browser drops it over plain HTTP
and signing in fails. Put a reverse proxy with a certificate in front of the
container:

| Proxy | Point it at |
|---|---|
| Nginx Proxy Manager, SWAG, Traefik | `http://` + the server's address + `:8080` |
| Tailscale (Unraid 7: **Use Tailscale** in the container's settings, with **Serve**) | port `8080` |

Then set **Public address** to the `https://` address, for the feed and
absolute links. Signing in through a portal such as Authelia is in
[Single sign-on](sso.md).

## Settings

Every setting is a variable: **Add another Path, Port, Variable**, with a name
from [Configuration](configuration.md), such as `LORE_THEME`. Or put a
`lore.toml` into `/mnt/user/appdata/lore`; a variable wins over it. An unknown
`LORE_*` variable stops lore, and the log names it.

## Commands

In the container's **Console**, or from Unraid's terminal:

```sh
docker exec lore jennifer run /app/bin/lore user add alice --role edit
```

## Backups

The appdata of a running database is not a safe backup. Write a dump, which
holds the whole wiki, and keep that:

```sh
docker exec lore jennifer run /app/bin/lore dump \
  --out "/etc/lore/lore-$(date +%F).jsonl"
```

It appears in `/mnt/user/appdata/lore`. Run it on a schedule with the User
Scripts plugin; [Running lore](operations.md) describes loading one.

## Updating

**Check for Updates** on the Docker page, then update `lore`: it updates its
tables when it starts. Keep `lore-db` on `postgres:17-alpine`: a newer major
version of PostgreSQL does not read the old one's files. To change it, dump
the wiki and load it into an empty database.

## A database you already run

Leave `lore-db` out and set **Database** in lore's advanced view. A database
reached over the network needs a verified TLS certificate; one on the server
itself is best reached over its socket, as above.
