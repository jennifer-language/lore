# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1
# pragma-jennifer-capability: sql

/**
 * Pages from files: `lore import source DIR` reads a folder of `.md` and
 * `.rst` files (a previous source export, or any such folder) into pages.
 *
 * The page name comes from the front matter's `page`, else from the path,
 * which encodes it (`Deck_guide/Install.md` is `Deck guide/Install`); the
 * format from `format`, else the extension. An import makes new revisions:
 * the other front matter keys are for readers and are not imported, and a
 * file whose text equals the page's current one changes nothing.
 * @module importer
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use fs;
use path;
use strings;
use maps;
use regex;
import "uri.j" as uri;
import "doctree.j" as doctree;
import "./names.j" as names;
import "./markup.j" as markup;
import "./links.j" as links;
import "./files.j" as files;
import "@deckyard/docs/docs.j" as docs;
import "./dokuwiki.j" as dokuwiki;
import "./store.j" as store;

/**
 * What an import did.
 * @field created {list of string} the pages it created
 * @field updated {list of string} the pages it gave a new revision
 * @field unchanged {int} how many files matched their page already
 * @field failed {list of string} one `path: reason` per file it could not import
 */
export def struct Report {
    created as list of string,
    updated as list of string,
    unchanged as int,
    failed as list of string
};

/**
 * A file read as a page: what `importFile` would save.
 * @field name {string} the page name
 * @field format {string} its format
 * @field body {string} its text, without the front matter
 * @field title {string} its title
 * @field links {list of string} the pages it links to
 */
export def struct Imported {
    name as string,
    format as string,
    body as string,
    title as string,
    links as list of string
};

/**
 * Read one file as a page, without saving it.
 * @param rel {string} its path relative to the import root, `/`-separated
 * @param text {string} its text
 * @return {Imported} the page it holds
 * @throws {Error} kind "name" for a path or `page` that is no page name,
 *     "value" for an unknown `format`
 */
export func readPage(rel as string, text as string) as Imported {
    return readPageWith($rel, $text, {});
}

/**
 * Read one file as a page, its links to the export's other files (`raws`:
 * the files that are no pages, by path) made links to their file pages.
 * @param rel {string} its path relative to the import root
 * @param text {string} its text
 * @param raws {map of string to bool} the export's files that are no pages
 * @return {Imported} the page it holds
 * @throws {Error} as `readPage`
 */
export func readPageWith(rel as string, text as string, raws as map of string to bool) as Imported {
    def ext as string init path.ext($rel);
    def f as markup.PageFile init markup.splitFile($ext, $text);
    def p as Imported;
    if (maps.has($f.meta, "page")) {
        $p.name = names.normalize($f.meta["page"]);
    } else {
        $p.name = names.fromPath($rel);
    }
    $p.format = "markdown";
    if ($ext == ".rst") {
        $p.format = "rst";
    }
    if (maps.has($f.meta, "format")) {
        $p.format = $f.meta["format"];
    }
    if (not markup.isFormat($p.format) or ($ext == ".rst") != ($p.format == "rst")) {
        throw Error{kind: "value", message: "format " + $p.format + " in a " + $ext + " file"};
    }
    $p.body = $f.body;
    # File links first, on the tree as written: `../Home.md` is a file, not a
    # relative page link.
    def tree as doctree.Node init markup.parse($p.format, $p.body);
    # A source export links to the exported files; they are page links again.
    def exported as bool;
    for (def url in links.urls($tree)) {
        if (fileTargetIn($rel, $url, $raws) != "") {
            $exported = true;
        }
    }
    if ($exported) {
        $tree = pageLinks($tree, $rel, $raws);
        $p.body = markup.write($p.format, $tree);
    }
    $tree = markup.parsePage($p.format, $p.body, $p.name);
    $p.title = markup.title($tree, $p.name);
    $p.links = links.targets($tree);
    return $p;
}

/**
 * Save one page as `author` via `import`: a new page, or a new revision when
 * its text or format differs from the current one.
 * @param st {store.Store} the store
 * @param p {Imported} the page
 * @param author {string} who imports
 * @return {string} `created`, `updated` or `unchanged`
 */
export func savePage(st as store.Store, p as Imported, author as string) as string {
    def base as int init 0;
    if (store.hasPage($st, $p.name)) {
        def cur as store.Page init store.page($st, $p.name);
        def r as store.Revision init store.revision($st, $p.name, $cur.rev);
        if ($r.body == $p.body and $r.format == $p.format and not $cur.deleted) {
            return "unchanged";
        }
        $base = $cur.rev;
    }
    store.save(
        $st,
        store.Save{
            name: $p.name,
            format: $p.format,
            body: $p.body,
            title: $p.title,
            links: $p.links,
            author: $author,
            via: "import",
            comment: "imported",
            baseRev: $base
        });
    if ($base == 0) {
        return "created";
    }
    return "updated";
}

/**
 * Import every `.md` and `.rst` file below `dir`, `SUMMARY.md` and hidden
 * files aside. One file that fails is reported and skipped; the others are
 * imported.
 * @param st {store.Store} the store
 * @param dir {string} the folder
 * @param author {string} who imports
 * @return {Report} what happened
 * @throws {Error} kind "fs" when `dir` is not a readable folder
 */
export func importSource(st as store.Store, dir as string, author as string) as Report {
    def rep as Report;
    if (not fs.isDir($dir)) {
        throw Error{kind: "fs", message: $dir + " is not a folder"};
    }
    def root as string init path.clean($dir);
    # Files first: they are file pages, and a page's description (NAME.md)
    # then becomes their text.
    def raws as map of string to bool;
    for (def entry in fs.walk($root)) {
        def rel as string init strings.trimPrefix(strings.trimPrefix($entry.path, $root), "/");
        if ($entry.isDir or isPageFile($rel) or not isRawFile($rel)) {
            continue;
        }
        $raws[$rel] = true;
        try {
            match (saveFile($st, $rel, fs.readBytes($entry.path), $author)) {
                when "created" { $rep.created[] = names.normalize($rel); }
                when "updated" { $rep.updated[] = names.normalize($rel); }
                else { $rep.unchanged = $rep.unchanged + 1; }
            }
        } catch (e) {
            if ($e.kind == "cancelled" or $e.kind == "runtime") {
                throw $e;
            }
            $rep.failed[] = $rel + ": " + $e.message;
        }
    }
    for (def entry in fs.walk($root)) {
        def rel as string init strings.trimPrefix(strings.trimPrefix($entry.path, $root), "/");
        if ($entry.isDir or not isPageFile($rel)) {
            continue;
        }
        try {
            def p as Imported init readPageWith($rel, fs.readString($entry.path), $raws);
            match (savePage($st, $p, $author)) {
                when "created" { $rep.created[] = $p.name; }
                when "updated" { $rep.updated[] = $p.name; }
                else { $rep.unchanged = $rep.unchanged + 1; }
            }
        } catch (e) {
            if ($e.kind == "cancelled" or $e.kind == "runtime") {
                throw $e;
            }
            $rep.failed[] = $rel + ": " + $e.message;
        }
    }
    return $rep;
}

# pageLinks turns a file's links to exported files into page links.
func pageLinks(tree as doctree.Node, rel as string, raws as map of string to bool) as doctree.Node {
    return doctree.transformKinds(
        $tree,
        func(n as doctree.Node) as doctree.Node {
            def name as string init fileTargetIn($rel, $n.url, $raws);
            if ($name == "") {
                return $n;
            }
            def parts as list of string init strings.split($n.url, "#");
            $n.url = names.slug($name);
            if (len($parts) > 1) {
                $n.url = $n.url + "#" + $parts[1];
            }
            return $n;
        },
        ["link", "image"]);
}

/**
 * The page a link of an exported file points at: a page's file, or one of
 * the export's other files (`raws`), whose page is named as the file is.
 * @param rel {string} the linking file
 * @param url {string} the link
 * @param raws {map of string to bool} the export's files that are no pages
 * @return {string} the page name, `""` for no such link
 */
export func fileTargetIn(rel as string, url as string, raws as map of string to bool) as string {
    def name as string init fileTarget($rel, $url);
    if ($name != "" or len($raws) == 0) {
        return $name;
    }
    def target as string init strings.split($url, "#")[0];
    if (regex.matches('^[A-Za-z][A-Za-z0-9+.-]*:', $target) or strings.startsWith($target, "/")) {
        return "";
    }
    def joined as string init path.clean(path.join(path.dir($rel), uri.decode($target)));
    if (not maps.has($raws, $joined) or not names.isValid($joined)) {
        return "";
    }
    return names.normalize($joined);
}

/**
 * The page an exported file's link points at: a relative link to a `.md`
 * or `.rst` file inside the export, read from the linking file's folder.
 * @param rel {string} the linking file, relative to the export
 * @param url {string} the link
 * @return {string} the page name, `""` when the link is no such file link
 */
export func fileTarget(rel as string, url as string) as string {
    def target as string init strings.split($url, "#")[0];
    if (regex.matches('^[A-Za-z][A-Za-z0-9+.-]*:', $target) or strings.startsWith($target, "/")) {
        return "";
    }
    def ext as string init path.ext($target);
    if ($ext != ".md" and $ext != ".rst") {
        return "";
    }
    def joined as string init path.clean(path.join(path.dir($rel), uri.decode($target)));
    if (strings.startsWith($joined, "..")) {
        return "";
    }
    try {
        return names.fromPath($joined);
    } catch (e) {
        if ($e.kind != "name") {
            throw $e;
        }
    }
    return "";
}

# isRawFile reports whether `rel` is a file of an export to import as a file
# page: no part hidden, not lore's marker, not SUMMARY.md.
func isRawFile(rel as string) as bool {
    if ($rel == "SUMMARY.md" or not files.looksLikeFile($rel)) {
        return false;
    }
    for (def part in strings.split($rel, "/")) {
        if (strings.startsWith($part, ".")) {
            return false;
        }
    }
    return names.isValid($rel);
}

# saveFile imports one file as a file page; "unchanged" when the page has
# that file already.
func saveFile(st as store.Store, rel as string, data as bytes, author as string) as string {
    def name as string init names.normalize($rel);
    # The command line is trusted: an export's files come back as they were.
    def c as files.Checked init files.check($name, $data, 1073741824, false);
    def base as int init 0;
    if (store.hasPage($st, $name)) {
        def cur as store.Page init store.page($st, $name);
        def f as store.File init store.file($st, $name, $cur.rev);
        if ($f.rev > 0 and $f.data == $c.data and not $cur.deleted) {
            return "unchanged";
        }
        $base = $cur.rev;
    }
    store.addFile(
        $st,
        store.Upload{
            name: $name,
            contentType: $c.contentType,
            data: $c.data,
            width: $c.width,
            height: $c.height,
            author: $author,
            via: "import",
            comment: "imported",
            baseRev: $base
        });
    if ($base == 0) {
        return "created";
    }
    return "updated";
}

# isPageFile reports whether `rel` is a page: `.md` or `.rst`, no part hidden,
# not the export's SUMMARY.md.
func isPageFile(rel as string) as bool {
    def ext as string init path.ext($rel);
    if (($ext != ".md" and $ext != ".rst") or $rel == "SUMMARY.md") {
        return false;
    }
    for (def part in strings.split($rel, "/")) {
        if (strings.startsWith($part, ".")) {
            return false;
        }
    }
    return true;
}

/**
 * Import a DOCX or ODT document as one Markdown page: its text, headings,
 * lists, tables, footnotes and links (`@deckyard/docs`), its pictures as
 * file pages in the page's folder (`Report/image1.png`), which the page's
 * images show.
 * @param st {store.Store} the store
 * @param data {bytes} the document
 * @param kind {string} `docx` or `odt`
 * @param name {string} the page, normalized
 * @param author {string} who imports
 * @return {Report} what was created or updated
 * @throws {Error} kind "docs" for a file that is no such document
 */
export func importDocument(
    st as store.Store,
    data as bytes,
    kind as string,
    name as string,
    author as string) as Report {
    def d as docs.Document;
    if ($kind == "odt") {
        $d = docs.readOdt($data);
    } else {
        $d = docs.readDocx($data);
    }
    def rep as Report;
    # Each picture a file page under the page: its name the media's last part.
    def renamed as map of string to string;
    def n as int init 0;
    for (def m in $d.media) {
        $n = $n + 1;
        def leaf as string init path.base($m.name);
        if (not names.isValid($leaf) or not files.looksLikeFile($leaf)) {
            $leaf = "image{$n}" + path.ext($m.name);
        }
        def target as string init names.normalize($name + "/" + $leaf);
        $renamed[$m.name] = names.slug($target);
        match (saveFile($st, $target, $m.data, $author)) {
            when "created" { $rep.created[] = $target; }
            when "updated" { $rep.updated[] = $target; }
            else { $rep.unchanged = $rep.unchanged + 1; }
        }
    }
    def tree as doctree.Node init doctree.transformKinds(
        docs.toDoctree($d),
        func(node as doctree.Node) as doctree.Node {
            if (maps.has($renamed, $node.url)) {
                $node.url = $renamed[$node.url];
            }
            return $node;
        },
        ["image"]);
    def body as string init markup.write("markdown", $tree);
    def parsed as doctree.Node init markup.parsePage("markdown", $body, $name);
    def p as Imported init Imported{
        name: $name,
        format: "markdown",
        body: $body,
        title: markup.title($parsed, $name),
        links: links.targets($parsed)
    };
    match (savePage($st, $p, $author)) {
        when "created" { $rep.created[] = $name; }
        when "updated" { $rep.updated[] = $name; }
        else { $rep.unchanged = $rep.unchanged + 1; }
    }
    return $rep;
}

/**
 * Import a DokuWiki: its `data` folder (`pages/` and `media/` in it), or a
 * folder of its pages alone. Each `pages/ns/name.txt` becomes the Markdown
 * page `Ns/name` (under `prefix`), each `media/ns/pic.png` the file page
 * `Ns/pic.png`, which the pages' `{{ns:pic.png}}` show. DokuWiki's own
 * namespaces of attic, meta and cache are not read.
 * @param st {store.Store} the store
 * @param dir {string} the `data` folder, or the pages folder
 * @param prefix {string} the folder the pages go under (`Old/`), `""` for the
 *     top
 * @param author {string} who imports
 * @return {Report} what was created, updated or failed
 * @throws {Error} kind "fs" when `dir` is no folder
 */
export func importDokuwiki(
    st as store.Store,
    dir as string,
    prefix as string,
    author as string) as Report {
    if (not fs.isDir($dir)) {
        throw Error{kind: "fs", message: $dir + " is not a folder"};
    }
    def pre as string init strings.trim($prefix);
    if ($pre != "" and not strings.endsWith($pre, "/")) {
        $pre = $pre + "/";
    }
    def pages as string init path.clean($dir);
    def mediaDir as string init "";
    if (fs.isDir(path.join($dir, "pages"))) {
        $pages = path.join(path.clean($dir), "pages");
        if (fs.isDir(path.join($dir, "media"))) {
            $mediaDir = path.join(path.clean($dir), "media");
        }
    }
    def rep as Report;
    # Media first: the pages' images then find their files.
    if ($mediaDir != "") {
        for (def entry in fs.walk($mediaDir)) {
            def rel as string init strings.trimPrefix(
                strings.trimPrefix($entry.path, $mediaDir),
                "/");
            if ($entry.isDir or not isRawFile($rel)) {
                continue;
            }
            def name as string init $pre + $rel;
            try {
                match (saveFile($st, $name, fs.readBytes($entry.path), $author)) {
                    when "created" { $rep.created[] = names.normalize($name); }
                    when "updated" { $rep.updated[] = names.normalize($name); }
                    else { $rep.unchanged = $rep.unchanged + 1; }
                }
            } catch (e) {
                if ($e.kind == "cancelled" or $e.kind == "runtime") {
                    throw $e;
                }
                $rep.failed[] = "media/" + $rel + ": " + $e.message;
            }
        }
    }
    for (def entry in fs.walk($pages)) {
        def rel as string init strings.trimPrefix(strings.trimPrefix($entry.path, $pages), "/");
        if ($entry.isDir or not strings.endsWith($rel, ".txt")) {
            continue;
        }
        try {
            def name as string init names.normalize($pre + $rel[..len($rel) - 4]);
            def body as string init dokuwiki.toMarkdown(fs.readString($entry.path), $pre);
            def tree as doctree.Node init markup.parsePage("markdown", $body, $name);
            def p as Imported init Imported{
                name: $name,
                format: "markdown",
                body: $body,
                title: markup.title($tree, $name),
                links: links.targets($tree)
            };
            match (savePage($st, $p, $author)) {
                when "created" { $rep.created[] = $name; }
                when "updated" { $rep.updated[] = $name; }
                else { $rep.unchanged = $rep.unchanged + 1; }
            }
        } catch (e) {
            if ($e.kind == "cancelled" or $e.kind == "runtime") {
                throw $e;
            }
            $rep.failed[] = $rel + ": " + $e.message;
        }
    }
    return $rep;
}
