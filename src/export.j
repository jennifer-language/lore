# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1
# pragma-jennifer-capability: sql

/**
 * The source export: every page as a file in its own format (or all as
 * CommonMark), page links turned into relative links to the exported files,
 * so GitHub, Forgejo, grimoire or any editor read the folder without lore;
 * and `lore import source` reads it back.
 *
 * Every export reads one snapshot (`snapshot`): the page list in one query,
 * then exactly those revisions, which are never rewritten. Every file is
 * checked by reading it back with its own reader.
 * @module export
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use fs;
use path;
use strings;
use lists;
use maps;
use json;
import "doctree.j" as doctree;
import "markdown.j" as markdown;
import "myst.j" as myst;
import "rst.j" as rst;
import "./names.j" as names;
import "./markup.j" as markup;
import "./store.j" as store;
import "./search.j" as search;

/**
 * One page as an export sees it.
 * @field name {string} the page
 * @field title {string} its title
 * @field rev {int} the revision exported
 * @field format {string} its format
 * @field body {string} its text
 * @field savedAt {string} when the revision was saved, ISO 8601 UTC
 * @field editor {string} who saved it
 * @field authors {list of string} everyone who saved a revision, first
 *     first (filled only when the export names authors)
 * @field file {store.File} a file page's file (`rev` 0 for a page)
 */
export def struct Page {
    name as string,
    title as string,
    rev as int,
    format as string,
    body as string,
    savedAt as string,
    editor as string,
    authors as list of string,
    file as store.File
};

/**
 * The wiki at one change: its live pages (redirects and deleted pages
 * aside), by name.
 * @field change {int} the change id it was read at
 * @field pages {list of Page} the pages
 * @field redirects {map of string to string} each redirect page's target
 */
export def struct Snapshot {
    change as int,
    pages as list of Page,
    redirects as map of string to string
};

/**
 * Read a snapshot.
 * @param st {store.Store} the store
 * @param withAuthors {bool} whether to read who edited each page
 * @param prefix {string} only the pages whose name starts with this, `""`
 *     for all
 * @return {Snapshot} the snapshot
 */
export func snapshot(st as store.Store, withAuthors as bool, prefix as string) as Snapshot {
    def out as Snapshot;
    $out.change = store.lastChange($st);
    for (def p in store.pages($st)) {
        if ($p.deleted or not strings.startsWith($p.name, $prefix)) {
            continue;
        }
        if ($p.redirectTo != "") {
            $out.redirects[$p.name] = $p.redirectTo;
            continue;
        }
        def r as store.Revision init store.revision($st, $p.name, $p.rev);
        def page as Page init Page{
            name: $p.name,
            title: $p.title,
            rev: $p.rev,
            format: $r.format,
            body: $r.body,
            savedAt: $r.createdAt,
            editor: $r.author,
            authors: [],
            file: store.file($st, $p.name, $p.rev)
        };
        if ($withAuthors) {
            $page.authors = authorsOf($st, $p.name);
        }
        $out.pages[] = $page;
    }
    return $out;
}

# authorsOf is everyone who saved a revision of a page, first first.
func authorsOf(st as store.Store, name as string) as list of string {
    def lines as list of store.HistoryLine init store.history($st, $name);
    def out as list of string;
    for (def i in 0..len($lines)) {
        def a as string init $lines[len($lines) - 1 - $i].author;
        if (not lists.contains($out, $a)) {
            $out[] = $a;
        }
    }
    return $out;
}

/**
 * How a source export writes.
 * @field toMarkdown {bool} every page as CommonMark (`--to markdown`)
 * @field lossy {bool} with `toMarkdown`, drop what CommonMark cannot hold
 *     instead of failing (`--lossy`)
 * @field authors {bool} name who edited (`--with-authors`)
 * @field bare {bool} no front matter or field list (`--bare`)
 */
export def struct SourceOptions {
    toMarkdown as bool,
    lossy as bool,
    authors as bool,
    bare as bool
};

/**
 * What an export did.
 * @field files {list of string} the files written, relative to the folder
 * @field problems {list of string} why it failed, one per page; empty when
 *     it did not
 * @field notes {list of string} what it dropped or could not do, without
 *     failing
 */
export def struct Report {
    files as list of string,
    problems as list of string,
    notes as list of string
};

/**
 * The format a page is written in by an export.
 * @param p {Page} the page
 * @param o {SourceOptions} the options
 * @return {string} `markdown`, `myst` or `rst`
 */
export func formatOf(p as Page, o as SourceOptions) as string {
    if ($o.toMarkdown) {
        return "markdown";
    }
    return $p.format;
}

/** The export format of a file page: the file itself, not a text. */
export def const FILE as string init "file";

/**
 * The file a page is exported to, relative to the export's folder.
 * @param name {string} the page
 * @param format {string} the format it is written in
 * @return {string} e.g. `Deck_guide/Install.md`
 */
export func fileOf(name as string, format as string) as string {
    return names.slug($name) + markup.extension($format);
}

/**
 * The relative path from one exported file to another.
 * @param from {string} the linking file, relative to the folder
 * @param target {string} the linked file, relative to the folder
 * @return {string} e.g. `../Home.md`
 */
export func relative(from as string, target as string) as string {
    def a as list of string init strings.split($from, "/");
    def b as list of string init strings.split($target, "/");
    def common as int init 0;
    while ($common < len($a) - 1 and $common < len($b) - 1 and $a[$common] == $b[$common]) {
        $common = $common + 1;
    }
    def parts as list of string;
    for (def i in $common..len($a) - 1) {
        $parts[] = "..";
    }
    for (def i in $common..len($b)) {
        $parts[] = $b[$i];
    }
    return strings.join($parts, "/");
}

# fileLinks points every page link of a page's tree at the exported file of its
# target (missing pages too: a file that may come later).
func fileLinks(
    tree as doctree.Node,
    file as string,
    formats as map of string to string) as doctree.Node {
    return doctree.transformKinds(
        $tree,
        func(n as doctree.Node) as doctree.Node {
            if (not names.isPageUrl($n.url)) {
                return $n;
            }
            def t as names.Target init names.target($n.url);
            if (not names.isValid($t.name)) {
                return $n;
            }
            def name as string init names.normalize($t.name);
            def format as string init "markdown";
            if (maps.has($formats, $name)) {
                $format = $formats[$name];
            }
            # A file page's link, and its image, are the file itself.
            if ($format == FILE) {
                $n.url = relative($file, names.slug($name));
                return $n;
            }
            $n.url = relative($file, fileOf($name, $format));
            if ($t.fragment != "") {
                $n.url = $n.url + "#" + $t.fragment;
            }
            return $n;
        },
        ["link", "image"]);
}

# metadata is a page's exported keys, in the order they are written.
func metadata(p as Page, format as string, o as SourceOptions) as list of list of string {
    def out as list of list of string;
    $out[] = ["title", $p.title];
    $out[] = ["date", $p.savedAt];
    $out[] = ["page", $p.name];
    $out[] = ["revision", "{$p.rev}"];
    if ($format == "myst") {
        $out[] = ["format", "myst"];
    }
    if ($o.authors) {
        $out[] = ["authors", json.encode(json.list(scalarList($p.authors)))];
        $out[] = ["editor", $p.editor];
    }
    return $out;
}

func scalarList(xs as list of string) as list of json.Value {
    def out as list of json.Value;
    for (def x in $xs) {
        $out[] = json.scalar($x);
    }
    return $out;
}

# header writes the metadata: YAML front matter for Markdown and MyST (each
# value a JSON string or list, which YAML reads as such), a field list of
# lore's keys for reST.
func header(keys as list of list of string, format as string) as string {
    def lines as list of string;
    for (def kv in $keys) {
        def value as string init $kv[1];
        if ($format == "rst") {
            if ($kv[0] == "authors") {
                $value = strings.join(json.asStrings(json.decode($value)), ", ");
            }
            $lines[] = ":" + $kv[0] + ": " + $value;
        } elseif ($kv[0] == "authors") {
            $lines[] = $kv[0] + ": " + $value;
        } else {
            $lines[] = $kv[0] + ": " + json.encode(json.scalar($value));
        }
    }
    if ($format == "rst") {
        return strings.join($lines, "\n") + "\n\n";
    }
    return "---\n" + strings.join($lines, "\n") + "\n---\n\n";
}

# write writes a tree in a format, with nothing it cannot hold.
func write(format as string, tree as doctree.Node) as string {
    match ($format) {
        when "markdown" { return markdown.write($tree, markdown.WriteOptions{onLoss: "drop"}); }
        when "myst" { return myst.write($tree, myst.WriteOptions{onLoss: "drop"}); }
        else { return rst.write($tree, rst.WriteOptions{onLoss: "drop"}); }
    }
}

/**
 * One page's exported file: its text, or why it cannot be exported.
 * @param p {Page} the page
 * @param formats {map of string to string} every page's export format, by name
 * @param o {SourceOptions} the options
 * @return {list of string} `[file, text]`, or `["", problem]` when the page
 *     cannot be exported (a loss without `lossy`, or a file that does not
 *     read back as the page)
 */
export func pageFile(
    p as Page,
    formats as map of string to string,
    o as SourceOptions) as list of string {
    def format as string init formatOf($p, $o);
    def file as string init fileOf($p.name, $format);
    def tree as doctree.Node init markup.parsePage($p.format, $p.body, $p.name);
    if ($format != $p.format and not $o.lossy) {
        def lost as list of doctree.Loss init doctree.losses($tree, markdown.WRITE_CAPS);
        if (len($lost) > 0) {
            return [
                "",
                $p.name + ": CommonMark cannot hold " + $lost[0].kind + " (" + $lost[0].what +
                    "); --lossy drops it"
            ];
        }
    }
    $tree.meta = doctree.Meta{};
    def body as string init write($format, fileLinks($tree, $file, $formats));
    def text as string init $body;
    if (not $o.bare) {
        $text = header(metadata($p, $format, $o), $format) + $body;
    }
    def why as string init readsBack($p, $file, $text, $format, $o);
    if ($why != "") {
        return ["", $p.name + ": " + $why];
    }
    return [$file, $text];
}

# readsBack checks an exported file: read with its own reader it gives the page's
# text (its links aside: they point at files now) and its metadata.
func readsBack(
    p as Page,
    file as string,
    text as string,
    format as string,
    o as SourceOptions) as string {
    def f as markup.PageFile init markup.splitFile(path.ext($file), $text);
    if (not $o.bare and
        (not maps.has($f.meta, "page") or $f.meta["page"] != $p.name or
        $f.meta["revision"] != "{$p.rev}")) {
        return "the exported file does not read back with its page and revision";
    }
    def before as string init search.plainText(markup.parse($p.format, $p.body));
    def after as string init search.plainText(markup.parse($format, $f.body));
    if ($before != $after and not $o.lossy) {
        return "the exported file does not read back as the page";
    }
    return "";
}

/**
 * The page tree, for `SUMMARY.md`: the front page first, then every page by
 * name, a subpage under its parent.
 * @param s {Snapshot} the snapshot
 * @param front {string} the front page
 * @param formats {map of string to string} every page's export format
 * @return {string} the Markdown
 */
export func summary(s as Snapshot, front as string, formats as map of string to string) as string {
    def lines as list of string init ["# Summary", ""];
    def order as list of string;
    if (maps.has($formats, $front)) {
        $order[] = $front;
    }
    for (def p in $s.pages) {
        if ($p.name != $front and $formats[$p.name] != FILE) {
            $order[] = $p.name;
        }
    }
    for (def name in $order) {
        def parts as list of string init strings.split($name, "/");
        def indent as string init strings.replicate("  ", len($parts) - 1);
        $lines[] = $indent + "- [" + $parts[len($parts) - 1] + "](<" +
            fileOf($name, $formats[$name]) + ">)";
    }
    return strings.join($lines, "\n") + "\n";
}

/**
 * Export the source into a folder that must not exist (a publish writes
 * into a fresh folder and swaps it in): one file per page and `SUMMARY.md`.
 * Nothing is written when a page cannot be exported.
 * @param s {Snapshot} the snapshot
 * @param out {string} the folder
 * @param front {string} the front page
 * @param o {SourceOptions} the options
 * @return {Report} the files, or the problems
 */
export func writeSource(
    s as Snapshot,
    out as string,
    front as string,
    o as SourceOptions) as Report {
    def rep as Report;
    def formats as map of string to string;
    for (def p in $s.pages) {
        $formats[$p.name] = formatOf($p, $o);
        if ($p.file.rev > 0) {
            $formats[$p.name] = FILE;
        }
    }
    def files as list of list of string;
    def raws as list of Page;
    for (def p in $s.pages) {
        if ($p.file.rev > 0) {
            # The file at its name; its description, if it has one, beside it.
            $raws[] = $p;
            if (strings.trim($p.body) == "") {
                continue;
            }
            def described as map of string to string init $formats;
            $described[$p.name] = formatOf($p, $o);
            def d as list of string init pageFile($p, $described, $o);
            if ($d[0] == "") {
                $rep.problems[] = $d[1];
            } else {
                $files[] = $d;
            }
            continue;
        }
        def f as list of string init pageFile($p, $formats, $o);
        if ($f[0] == "") {
            $rep.problems[] = $f[1];
        } else {
            $files[] = $f;
        }
    }
    if (len($rep.problems) > 0) {
        return $rep;
    }
    fs.mkdirAll($out);
    for (def p in $raws) {
        def raw as string init names.slug($p.name);
        fs.mkdirAll(path.dir(path.join($out, $raw)));
        fs.writeBytes(path.join($out, $raw), $p.file.data);
        $rep.files[] = $raw;
    }
    for (def f in $files) {
        def target as string init path.join($out, $f[0]);
        fs.mkdirAll(path.dir($target));
        fs.writeString($target, $f[1]);
        $rep.files[] = $f[0];
    }
    fs.writeString(path.join($out, "SUMMARY.md"), summary($s, $front, $formats));
    $rep.files[] = "SUMMARY.md";
    return $rep;
}
