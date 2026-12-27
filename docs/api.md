# The API

lore's JSON API lives under `/api/v1`. It does everything the browser does,
through the same checks, and the administration the browser does not. It is
described for tools in [OpenAPI](https://spec.openapis.org/oas/v3.1.0) at
`/api/v1/openapi.json`.

## Tokens

Reading a public wiki needs nothing. Everything else needs an API token,
sent as `Authorization: Bearer <token>`:

```sh
lore token add ci-bot --user alice --scope edit --expires 90d
lore token add docs-bot --user alice --scope edit --prefix "Handbook/"
lore token list
lore token remove ci-bot
```

A token is shown once; lore keeps only its hash. It acts as its user,
narrowed:

| Scope | Lets through |
|---|---|
| `read` | reading only (for a private wiki), proposals one may see |
| `propose` | drafts and asking for review |
| `edit` | saving, moving, deleting and restoring pages; drafts |
| `review` | proofreading and publishing proposals |
| `admin` | all of the above, and users, groups, grants, policies, tokens, publishing |

A token never does more than its user's groups allow, and with `--prefix` it
writes only the pages under that prefix. What a token saved is marked in the
history (`via: token ci-bot`).

The API takes tokens, never the browser's session: a request with lore's
session cookie and no token is refused, so no web page can make a reader's
browser call it. Only `/api/v1/openapi.json`, the same for everyone, opens in a
signed-in browser.

Each token, or each address without one, may make 300 reads, 60 writes and
20 expensive requests (search, render, convert, export) a minute; past that
the answer is `429` with `Retry-After`.

## Revisions

The revision is the page's ETag. A write says which revision it starts from:

```sh
# read
curl -s https://wiki.example.org/api/v1/pages/Deck_guide -D - | grep -i etag
# ETag: "12"

# replace, from revision 12
curl -X PUT https://wiki.example.org/api/v1/pages/Deck_guide \
  -H "Authorization: Bearer $TOKEN" -H 'If-Match: "12"' \
  -H 'Content-Type: application/json' \
  -d '{"body": "# Deck guide\n\nNew text.\n", "comment": "from CI"}'

# create
curl -X PUT https://wiki.example.org/api/v1/pages/New_page \
  -H "Authorization: Bearer $TOKEN" -H 'If-None-Match: *' \
  -H 'Content-Type: application/json' -d '{"body": "Hello."}'
```

A write without `If-Match` is `428`; one from an outdated revision is `412`
with the current revision in the answer, and changes nothing. Creating a
page that exists is `412` too.

## Routes

A page name may contain `/`, so it is always the last part of the path,
written as in the browser's addresses (spaces as `_`).

| Route | Does |
|---|---|
| `GET /pages?prefix=&offset=&limit=` | list the pages |
| `GET /pages/NAME[?rev=N][&format=html\|pdf\|docx\|odt]` | a page or one revision: its text, or rendered |
| `PUT /pages/NAME` | create or replace: `{body, format?, comment?}` |
| `DELETE /pages/NAME` | delete |
| `POST /move/NAME` | move: `{to, comment?, subpages?, rewriteLinks?}`; answers what `moved`, what was `rewritten`, what was `skipped` |
| `POST /restore/NAME` | restore a revision: `{rev}` |
| `GET /history/NAME` | the revisions, newest first |
| `GET /backlinks/NAME` | the pages linking to it |
| `GET /search?q=[&prefix=P]` | search, in one folder with `prefix` |
| `GET /changes?since=ID` | every change after one, in order: for syncing |
| `POST /render` | `{body, format, page?}` as HTML, with the format's warnings (`page` for relative links) |
| `GET /files/NAME[?rev=N]` | a file page's file |
| `PUT /files/NAME` | upload a file: the body is the file (`If-Match`, or `If-None-Match: *` for a new one) |
| `POST /convert` | `{body, from, to}`: the text in another format, and what was lost |
| `GET /export?format=pdf\|docx\|odt[&prefix=]` | a book |
| `GET /export?format=source\|markdown` | the source as a zip (admins) |
| `GET/POST /proposals`, `GET/PUT/DELETE /proposals/ID` | drafts and reviews |
| `POST /proposals/ID/review`, `/withdraw`, `/rebase`, `/publish` | moving a proposal on |
| `GET/POST /users`, `DELETE /users/NAME` | users (`static` mode) |
| `DELETE /users/NAME?anonymize=true&reason=` | remove a user and replace their name on every revision (either mode) |
| `POST /purge/NAME` | blank one old revision's text: `{rev, reason}` |
| `GET /audit` | every purge and anonymization (admins) |
| `GET/POST /groups`, `DELETE /groups/NAME`, `PUT/DELETE /groups/NAME/members/USER` | groups and members |
| `GET/PUT /grants`, `GET/PUT /policies` | permissions and review policies |
| `GET/POST /tokens`, `DELETE /tokens/NAME` | API tokens |
| `POST /publish[/NAME]` | publish now |

Lists answer `{items, offset, limit, total}`; errors answer `{error}` with
the status. Who saved a revision is included for token holders only. A
purged revision has `"purged": true` and an empty text.

In `sso` mode the API checks its own tokens: let `/api/` through the proxy
without forward-auth.
