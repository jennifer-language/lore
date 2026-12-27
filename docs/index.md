# Jennifer's Lore

Jennifer's Lore is a small wiki. Pages are written in **Markdown**, **MyST** or
**reStructuredText**, each in its own format, and kept in **PostgreSQL**,
**MySQL** or **MariaDB** with every revision. It is written in [Jennifer](https://jennifer-lang.dev/)
and shares its look with [grimoire](https://grimoire.jennifer-lang.dev/) and
[cantrip](https://cantrip.jennifer-lang.dev/): the same themes.

What it does:

- **Pages and links.** Three formats, links between pages in each format's
  own syntax (`[[Page]]` in Markdown), missing pages marked and listed,
  backlinks, full-text search, recent changes and an Atom feed.
- **Editing.** A plain text editor with preview, the format's warnings, a
  switch between formats that says what would be lost, and a history of
  every page with restore, move and delete. Two people never overwrite
  each other: a save made from an outdated revision is refused with both
  texts shown.
- **Drafts and review.** Work in progress can be saved as a draft that
  nobody else sees, or shared for proofreading; where review is required,
  every change is published by a reviewer.
- **Users and permissions.** lore's own accounts, or a single sign-on
  portal such as Authelia in front of it. Groups get permissions (propose,
  edit, review, manage, admin) on the whole wiki or on part of it.
- **Exports.** The pages as Markdown, MyST and reST files, a static HTML
  site, and PDF, DOCX and ODT books, published to folders and git
  repositories as the wiki changes.
- **An API.** JSON under `/api/v1`, with tokens that act for a user,
  narrowed to what they need.

To try it, see [Installation](installation.md): `docker compose up` gives a
running wiki in a minute.

lore is free software under the GNU LGPL, version 3.
