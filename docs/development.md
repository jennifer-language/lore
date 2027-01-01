# Working on lore

lore is written in [Jennifer](https://jennifer-lang.dev/). The source is in
`src/`, one module per concern, each with a `_test.j` suite beside it;
`templates/` holds the pages' templates and `static/` the stylesheet, the
script and the API's `openapi.json`.

```sh
scripts/vendor.sh                       # the decks lore uses, into vendor/
scripts/test.sh                         # every suite
scripts/test.sh store web               # some
jennifer fmt -w bin/lore src/*.j scripts/*.j
jennifer lint bin/lore src/*.j scripts/*.j
```

The suites that need a database read it from `LORE_TEST_DATABASE`, a
PostgreSQL, MySQL or MariaDB they **empty** first (CI runs them against all
three); without it they skip those parts and say
so. A scratch one:

```sh
docker run -d --name lore-test-pg -e POSTGRES_USER=lore -e POSTGRES_PASSWORD=lore \
  -p 127.0.0.1:55432:5432 postgres:17-alpine
LORE_TEST_DATABASE=postgres://lore:lore@127.0.0.1:55432/lore scripts/test.sh
```

The browser and API tests start lore on a loopback port and use it as a
browser and as an API client would.

Rules the code keeps:

- Every write goes through `src/ops.j`, which checks the permissions, so the
  browser and the API allow the same.
- Every value a template prints passes through `| html`; a test renders
  every template with hostile text.
- Settings are strict, and `.env.example` is generated from the settings
  table (`scripts/env-example.j`); a test compares them.
- `static/openapi.json` lists exactly the routes the API registers; a test
  compares them.

The documentation is a [grimoire](https://grimoire.jennifer-lang.dev/) book
(`grimoire.toml`, `docs/`), published to GitHub Pages by
`.github/workflows/pages.yml` under `/docs/`, with the landing page in
`landing/` at the site's root, as grimoire's and cantrip's. It is published on a
release tag, so a change on `main` reaches the site with the next release.
