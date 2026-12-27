# Files and images

A wiki keeps files the way it keeps pages: each file is a page of its own,
stored in the database with every version, named like the file
(`Project1/schema.png`, `Handbook/Report.pdf`). It sits in a folder like any
page, next to the pages that use it.

## Uploading

**Upload the file**, on the page a link to a missing file leads to, or
**Upload a new version** on a file's page, opens the upload form; `/upload`
asks for the name too. The name's extension says the file's type, and an
image must be the image its extension says: a `.png` that is no PNG is
refused. A file is at most `files.max_mb` megabytes (10 by default).

Uploading needs the right to edit there, as saving a page does. The API
uploads with `PUT /api/v1/files/NAME`, the request's body being the file.

Photos often carry where they were taken and with which camera. lore drops
that from every JPEG and PNG it is given (the picture stays as it is),
unless `files.strip_metadata = false`.

## Using files in pages

A page shows an image and links to any file in its own format's syntax:

```markdown
![The schema](./schema.png)
[The yearly report](./Report.pdf)
```

`./` is the page's own folder, as for links between pages; a full name
(`Project1/schema.png`) works from anywhere. An image whose file is missing
is marked, and the file appears among the missing pages.

## Images of other sites

The browser does not load an image from another site
(`![A chart](https://example.org/chart.png)`): the page shows its alt text
instead. Loading it would tell that site who reads the page and when. Upload
the image to the wiki, or allow such images in `lore.toml`:

```toml
[files]
external_images = true
```

Only `https://` addresses are loaded then. The setting is for the wiki
itself: an HTML export keeps such images, and its web server decides.

## A file's page

A file's page shows the file (an image as itself), its type and size, its
history and **What links here**. Its text is a description, edited like any
page; uploading a new version keeps it.

## Serving

`/file/NAME` is the file itself, `/file/NAME?rev=3` as it was in revision 3.
Images, PDFs, audio, video and plain text are shown in the browser; every
other file is a download, so an uploaded HTML or SVG file never runs as part
of the wiki. Files are as private as the pages: in a `signed-in` wiki only
users get them.

## Files elsewhere

- **Exports**: a source export writes each file at its name, its description
  beside it as `NAME.md`; `lore import source` reads both back. The HTML
  export copies the files and shows the images. PDF, DOCX and ODT books
  embed the images (PNG and JPEG in a PDF).
- **Moving** a folder moves its files; **purging** a file's revision drops
  that version's bytes; `lore dump` holds every file.
