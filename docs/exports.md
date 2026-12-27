# Exporting and publishing

Every export reads the wiki at one moment, so it is consistent even while
people edit.

## Source

```sh
lore export source OUT                   # each page in its own format
lore export source OUT --to markdown     # every page as CommonMark
```

Each page becomes a file named after it (`Deck_guide/Install.md`, `.rst` for
reStructuredText), with its title, date, name and revision at its top
(`--bare` leaves them out, `--with-authors` adds who edited). Links between
pages become links between the files, so GitHub, Forgejo, grimoire or an
editor read the folder without lore. `SUMMARY.md` lists the pages.

`--to markdown` stops on a page CommonMark cannot hold, naming what would be
lost; `--lossy` drops it instead.

Every file is read back and must give the page it came from. `lore import
source OUT` reads such a folder into a wiki again, links and all.

## A static site

```sh
lore export html OUT
```

A site in the wiki's look, without editing or sign-in: one file per page,
the front page as `index.html`, all pages, recent changes and their feed
(with `base_url`), and the search, which works in the browser from
`search.json`. Each page lists the pages that link to it; a moved page's old
name leads on to the new one. Links to missing pages become plain text and
are listed (`--strict` fails instead). Every link of the site is checked,
and every link is relative, so the site works from any folder.

## PDF, DOCX and ODT

```sh
lore export pdf wiki.pdf
lore export docx handbook.docx --prefix "Handbook/"
```

A book: a title page, a table of contents, then each page as a chapter, with
links between chapters. It is drawn in the theme's print style. What a
format cannot show is listed; `--strict` refuses instead.

With `pdf_font` (DejaVu Sans in the Docker image) PDFs show any Unicode text
and are tagged for accessibility (PDF/UA); `--pdfa` makes PDF/A for
archiving. Without it they use the standard PDF fonts, untagged.

## Publishing

Publish targets in `lore.toml` say where exports go:

```toml
[[publish]]
name = "site"
format = "html"                 # or "source", "markdown"
out = "/srv/www/wiki"

[[publish]]
name = "repo"
format = "markdown"
out = "/srv/git/wiki"           # a git working tree
git = { commit = true, push = "origin" }
after = "systemctl reload nginx"
```

`lore publish` publishes every target (or the one named); `lore serve
--publish` publishes the targets the wiki has changed for, every few
seconds. As variables, a target is `LORE_PUBLISH_<NAME>_FORMAT`, `_OUT`,
`_AUTHORS`, `_AFTER`, `_GIT_COMMIT` and `_GIT_PUSH`.

- A target's folder is **replaced** by each publish, never added to, so a
  deleted page is gone from it. The new folder is written beside it and
  swapped in, so a web server never serves half a site.
- lore marks every folder it publishes with a `.lore-export` file and only
  replaces a folder that is new, empty or marked: a mistyped `out` cannot
  wipe another folder. A fresh git repository, holding only `.git`, counts
  as empty.
- A git target keeps its `.git`; lore commits the change as `lore`
  ("publish: change 812") and pushes it. A deleted page is a deletion in
  git, a moved one a rename.
- `after` runs in the folder once a publish finished, with `sh -c`; a
  failure is reported and it runs again with the next publish.
- Names of who edited go into a published export only with `authors = true`,
  since a published export is public.
