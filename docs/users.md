# Users and permissions

lore has two ways to know who someone is, set with `mode`:

- `static` (the default): lore keeps the users and their passwords.
- `sso`: a sign-in portal in front of lore says who each request is; see
  [Single sign-on](sso.md).

Either way there is no anonymous editing. Whether readers must sign in is
`read`: `public` (anyone may read) or `signed-in`.

## Users

In `static` mode, users are managed on the command line or through the API:

```sh
lore user add alice --role edit        # prints a generated password, once
echo "a long password" | lore user add bob --password-stdin
lore user passwd alice                 # a new generated password
lore user remove bob                   # their revisions keep their name
lore user remove bob --anonymize --reason "asked to be forgotten"
lore user list
```

A generated password must be changed at the first sign-in. Passwords must
follow `[password]`: at least `min_length` characters (12 by default), and
the character `classes` you require (none by default: length counts more).
They are stored as argon2id hashes; a hash made with older settings is
renewed at the next sign-in.

After five failed sign-ins for one name, or thirty from one address, within
fifteen minutes, sign-in is refused for a while.

Who saved a revision is shown only to signed-in readers: a public wiki's
history, recent changes and feed name no one.

## A personal space

Every user may edit, review and manage `User/NAME` and everything below it
(`User/alice/Notes`), without anyone granting it, also a user who may only
read the rest of the wiki. It is not private: the wiki's readers read it,
and whoever may edit everywhere may edit there too. With `manage` the owner
can give a group permissions on their space, or require review there.

Anonymizing a user renames their space to `User/former user N`, leaving no
redirect behind; links to it from other pages become missing links.

## An archived wiki

`archived = true` in `lore.toml` (or `LORE_ARCHIVED=true`) freezes the
wiki: every page says it is archived, the edit buttons are gone, and every
change is refused in the browser and the API, an admin's too: saves,
moves, deletes, restores and proposals. `read` still decides who may read
it. What is not about pages keeps working: signing in, passwords, users,
groups, API tokens, and purging and anonymizing, which a law can require
of an archive too. `lore import` refuses to run. Set it back to `false` to
open the wiki again.

## Groups and permissions

What a user may change comes from their groups. A group is granted
permissions, on the whole wiki or on the pages under a prefix:

| Permission | Allows |
|---|---|
| `propose` | save drafts and ask for their review |
| `edit` | everything `propose` does; save, move, delete and restore pages directly |
| `review` | proofread and publish other people's proposals; move, delete and restore where review is required |
| `manage` | grant permissions and set the review policy, for its prefix, with no permission it does not hold itself |
| `admin` | everything: users, groups, tokens, publishing; granted on the whole wiki only |

A new wiki has two groups: `editors` (edit everywhere) and `admins`. The
role given to `lore user add --role` is a shortcut: `edit` joins `editors`,
`admin` joins `admins`, `read` joins none. Reading needs no permission:
everyone who may read the wiki reads all of it.

```sh
lore group add handbook-team -d "the handbook"
lore group members handbook-team --add alice --add bob
lore group grant handbook-team "Handbook/" edit,review
lore group revoke handbook-team "Handbook/"
lore group list
```

A prefix ending in `/` covers the pages under it (`Handbook/` covers
`Handbook/Install`, not `Handbook` itself); without `/` it is one page; `""`
is the whole wiki. Prefixes ignore case and accents. Grants add up, and
there are no denials.

Admins and managers find the same on the **Groups** page in the browser.
The `admins` group, its grant and its last member cannot be removed, so a
wiki always has an admin.

## Requiring review

A part of the wiki can require review:

```sh
lore policy set "Handbook/" required
lore policy set "Handbook/Drafts/" inherit     # follow the prefix above
lore policy list
```

The longest prefix with a policy decides it for a page. Where review is
required, nobody publishes their own text: every change is a proposal, and
someone with `review` publishes it; moving, deleting and restoring need
`review` too.
