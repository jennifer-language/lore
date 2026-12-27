# Importing

```sh
lore import source DIR                       # a folder of .md / .rst files
lore import docx Report.docx --name Reports/2026
lore import odt Minutes.odt
lore import dokuwiki /var/www/dokuwiki/data --prefix Old
```

Importing never overwrites a page with the same text: a page whose text is
unchanged is counted and left alone, so running an import again is safe.
Every imported revision is by `import`.

## A folder of pages

`lore import source DIR` reads every `.md` and `.rst` file below `DIR` into
a page: a source export of lore (front matter names the page and its
format), or any folder of Markdown and reStructuredText. The page's name is
the file's path (`Deck_guide/Install.md` is `Deck guide/Install`). Every
other file becomes a file page, and links between the files become page
links again.

## DOCX and ODT

`lore import docx FILE` (or `odt`) turns one document into a Markdown page,
named after the file unless `--name` says otherwise: headings, lists,
tables, links, footnotes and emphasis. Its pictures become file pages under
the page (`Reports/2026/image1.png`), and the page shows them.

## DokuWiki

`lore import dokuwiki DIR` reads a DokuWiki's `data` folder: every page in
`pages/` becomes a Markdown page, every file in `media/` a file page.
DokuWiki's namespaces become folders (`wiki:syntax` is `Wiki/syntax`), and
`--prefix Old` puts it all under `Old/`.

| DokuWiki | becomes |
|---|---|
| `====== Title ======` | `# Title` |
| `**bold**`, `//italic//`, `''code''` | `**bold**`, `*italic*`, `` `code` `` |
| `[[page]]` (the same namespace) | `[[./page]]` |
| `[[ns:page\|text]]` | `[[Ns/page\|text]]` |
| `{{ns:photo.png\|alt}}` | `![alt](Ns/photo.png)` |
| lists, `<code>`, tables, quotes | the same in Markdown |

What DokuWiki's plugins add (macros such as `~~NOTOC~~`, their own tags) is
left out; interwiki links keep their text.
