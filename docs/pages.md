# Writing pages

## Formats

Each page is written in one of three formats, chosen when it is created
(`default_format` in the configuration decides the first choice) and
changeable later:

| Format | For |
|---|---|
| Markdown | everyone: CommonMark with tables, footnotes, task lists and `$...$` maths |
| MyST | technical pages: Markdown with directives (admonitions, figures, numbered equations), roles and cross-references |
| reStructuredText | texts from Sphinx and Python documentation |

Raw HTML in a page never takes effect, in any format: in Markdown, `<b>` is
shown as the text `<b>`.

An address becomes a link when it is written as one: `<https://example.org>`
or `[Example](https://example.org)`.

## Names

A page's name is its title in the address: `Deck guide` lives at
`/wiki/Deck_guide`. In names:

- `_` and a space are the same: `[[Deck_guide]]` and `[[Deck guide]]` are
  one page.
- The first letter is a capital; the rest is as written.
- Two pages cannot differ only in case or accents: `Café` and `cafe` would
  be one page, so the second is refused.
- `/` makes a subpage: `Deck guide/Install`.
- Not allowed: `#`, `[`, `]`, `|`, `<`, `>`, `{`, `}`, `?`, `\`, control
  characters, a part starting with `.`, and more than 200 bytes.

An address written another way (`/wiki/deck%20guide`) sends the reader on to
the page's own (`/wiki/Deck_guide`).

## Folders

A name with `/` puts the page in a folder: `Project1/Schema`,
`Project2/Schema` and `Project1/Database/Schema` are three pages, and the
exports write them as folders too. A folder needs no page of its own.

- Above a page in a folder, its folders are shown as links:
  `Project1 / Database /`. A folder without a page leads to the list of its
  pages (`/all?prefix=Project1/`).
- A page with pages under it lists them below its text, with how many lie
  further down.
- On a page in a folder, the search box offers **in Project1/Database/** to
  search that folder only.
- Every user has a folder of their own, `User/NAME`: see
  [Users and permissions](users.md#a-personal-space).

## Links between pages

Every format links to pages in its own syntax:

| Format | Link |
|---|---|
| Markdown | `[[Deck guide]]`, `[[Deck guide\|the guide]]`, or `[the guide](Deck_guide)` |
| MyST | `` {doc}`the guide <Deck_guide>` `` or `[the guide](Deck_guide)` |
| reStructuredText | `` `the guide <Deck_guide>`__ `` |

In reStructuredText write the name with `_` for its spaces: reST drops the
spaces of a link target.

A link starting with `./` or `../` is **relative** to the page's folder, as
in a file system. On `Project1/Database/Index`:

| Link | Points at |
|---|---|
| `[[./Schema]]` | `Project1/Database/Schema` |
| `[[../Overview]]` | `Project1/Overview` |
| `[[Schema]]` | `Schema`: a link without `./` is always the full name |

A page's folder is its parent's: on `Project1`, `[[./Project1/Schema]]` is
`Project1/Schema`. `[[./Schema]]` shows as "Schema". Relative links keep
working when the folder moves, and moving a single page rewrites them so
they keep pointing where they did. A link that climbs above the top is
marked as broken.

A link to a page that does not exist yet is shown dimmed, and the page
**Missing pages** lists every such link. Following it offers to create the
page.

## Links to a heading

Every heading has an anchor made from its text, as on GitHub: lower case,
punctuation dropped, spaces as `-`. A second heading with the same text gets
`-1`, the next `-2`.

| Link | Points at |
|---|---|
| `[the steps](#setup-steps)` | "Setup steps" on the same page |
| `[[Deck guide#setup-steps\|the steps]]` | "Setup steps" on `Deck guide` |

A label the page sets itself (MyST's `(setup)=`) is used instead.

## Code

A code block with a language is coloured, in the theme's code colours:

````markdown
```python
print("hello")
```
````

Known are Jennifer, C, Dockerfile, Go, HTML and XML, JavaScript and
TypeScript, JSON, PHP, Python, shell, terminal sessions (`console`), SQL, TOML
and YAML. Other languages stay plain, as does code past the first 20,000
characters of a page. PDF, DOCX and ODT show code plain.

## Finding pages

- **Search**, in every page's header, finds the pages holding every word
  you type, in any case and with or without accents; pages with the words
  in their title come first.
- **What links here**, at the foot of each page, lists the pages linking
  to it.
- **All pages** lists every page, and **Recent changes** the latest
  revisions, also as an Atom feed (`/recent.xml`, when `base_url` is set).

## Documents

Every page can be downloaded as PDF, DOCX or ODT (the links at its foot),
drawn in the theme's print style. The whole wiki, or part of it, becomes one
document with `lore export` (see [Exporting and publishing](exports.md)).
