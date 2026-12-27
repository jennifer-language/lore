# Configuration

Every setting can come from `lore.toml`, from an environment variable, or
both. A `lore.toml` is optional; in a container the environment alone is
enough. lore reads `lore.toml` from the working directory, or the file
`--config` or `LORE_CONFIG` names.

**Precedence**, highest first: a variable set in the environment, a `.env`
file, `lore.toml`, the default. `lore check --settings` prints every
setting, where it came from, and hides the database's connection string.

Settings are read strictly: an unknown key or variable, or a value of the
wrong kind, stops lore with its name, so a typo never falls back to a
default.

## Variables

Each key is also a variable: `LORE_`, then the section and the key in
capitals. `[password] min_length` is `LORE_PASSWORD_MIN_LENGTH`; a list is
comma-separated (`LORE_SSO_TRUSTED_PROXIES=10.0.0.0/8,192.0.2.7`).

Any variable can be read from a file instead, for Docker and compose
secrets: `LORE_DATABASE_FILE=/run/secrets/lore_db`. Such a file, and every
`.env` file, must be readable by its owner only (`chmod 600`), or lore
refuses it.

`.env` files are read next to `lore.toml`: `.env`, `.env.local`, then, with
`JENNIFER_ENV=prod`, `.env.prod` and `.env.prod.local`, later files winning.

## lore.toml

| Key | Default | Meaning |
|---|---|---|
| `mode` | `static` | who decides who a user is: `static`, `sso` or `oidc` |
| `read` | `public` | who may read: `public` or `signed-in` |
| `archived` | `false` | `true`: the wiki is read only; nobody edits, admins included |
| `default_format` | `markdown` | a new page's format: `markdown`, `myst` or `rst` |
| `base_url` | | the public URL, for the feed and absolute links |
| `front_page` | `Home` | the page `/` shows |
| `title` | | the wiki's name in books and PDFs; else the front page's |
| `lang` | `en` | the pages' language |
| `templates_dir` | | a folder of templates that replace lore's |
| `theme` | `spectrum` | a theme's name, or a theme file (`.toml`) |
| `theme_mode` | `auto` | the colours of a reader who chose none: `auto`, `light`, `dark` |
| `pdf_font` | | a TrueType font for PDFs (Unicode text, tagged PDF) |
| `[files] max_mb` | `10` | the largest file an upload may be, in MB |
| `[files] strip_metadata` | `true` | drop the place and camera of uploaded JPEG and PNG photos |
| `[files] external_images` | `false` | show images of other sites, over HTTPS (see [Files and images](files.md#images-of-other-sites)) |
| `[oidc] issuer` | | `oidc`: the provider's issuer URL (see [Single sign-on](sso.md#openid-connect)) |
| `[oidc] client_id` | | `oidc`: lore's client id there |
| `[oidc] scope` | `openid profile email groups` | `oidc`: the scopes lore asks for |
| `[oidc] user_claim` | `preferred_username` | `oidc`: the claim naming the user |
| `[oidc] groups_claim` | `groups` | `oidc`: the claim with their groups |
| `[oidc] email_claim` | `email` | `oidc`: the claim with their address |
| `[metrics] enabled` | `false` | serve Prometheus metrics at `/metrics` (see [Running lore](operations.md#metrics)) |
| `[limits] sign_in_failures_per_user` | `5` | failed sign-ins for one name before a lock-out |
| `[limits] sign_in_failures_per_address` | `30` | failed sign-ins from one address before a lock-out |
| `[limits] sign_in_window` | `15m` | how long failed sign-ins count |
| `[limits] searches_per_minute` | `60` | searches per reader and minute |
| `[limits] documents_per_minute` | `10` | PDF, DOCX and ODT downloads per reader and minute |
| `[limits] api_reads_per_minute` | `300` | API reads per token (or address) and minute |
| `[limits] api_writes_per_minute` | `60` | API writes per token and minute |
| `[limits] api_heavy_per_minute` | `20` | expensive API requests (search, render, convert, export) per token and minute |
| `[password] min_length` | `12` | the shortest password |
| `[password] classes` | | the character classes a password needs: `lower`, `upper`, `digit`, `symbol` |
| `[sso] trusted_proxies` | | where the proxy connects from (see [Single sign-on](sso.md)) |
| `[sso] logout_url` | | where signing out goes |
| `[sso] user_header` | `Remote-User` | the proxy's header naming the user |
| `[sso] groups_header` | `Remote-Groups` | the header with their groups |
| `[sso] email_header` | `Remote-Email` | the header with their address |
| `[sso] name_header` | `Remote-Name` | the header with their name |
| `[sso] groups_max_age` | `30d` | how long a user's last groups count for their tokens |
| `[[publish]]` | | publish targets (see [Exporting and publishing](exports.md)) |

## Machine settings

Some settings belong to one machine, or are secrets, and are variables only:

| Variable | Default | Meaning |
|---|---|---|
| `LORE_DATABASE` | | the database: `postgres://user:pw@host/db` (or `host=... dbname=...`), `mysql://user:pw@host:3306/db` or `mariadb://...` (`?socket=/run/mysqld/mysqld.sock` for a socket) |
| `LORE_LISTEN` | `:8080` | where `lore serve` listens (`unix:/run/lore.sock` for a socket) |
| `LORE_SESSIONS_PATH` | | a file that keeps sessions, so a restart signs nobody out |
| `LORE_MIGRATE` | | `1`: `lore serve` updates the database tables (as `--migrate`) |
| `LORE_INIT_ADMIN` | | on an empty wiki, `lore serve` writes the front page and adds this admin |
| `LORE_CONFIG` | | `lore.toml` somewhere else |
| `LORE_OIDC_CLIENT_SECRET` | | `oidc`: lore's client secret at the provider (best as `_FILE`) |

`.env.example` in the repository lists every variable.

## Themes

lore shares its themes with grimoire and cantrip: set `theme` to one of
their names, or to a theme file of your own. `theme_mode` sets the colours a
reader gets before choosing; the switch in the header (light, the
system's, dark) lets each reader choose, and remembers it.

A site's own templates go in `templates_dir`, each replacing lore's file of
the same name. Every value a template prints must pass through `| html`;
`lore check` reports a template that prints one without it.
