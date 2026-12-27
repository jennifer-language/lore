# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

/**
 * The three page formats, each a reader into a `doctree`: everything after
 * the reader (links, titles, HTML) works on the tree.
 *
 * Raw HTML is never rendered in any of them (`allowRawHtml` stays off), and
 * reST's `include` is refused by `rst` itself.
 * @module markup
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use strings;
use lists;
use maps;
use regex;
import "doctree.j" as doctree;
import "markdown.j" as markdown;
import "myst.j" as myst;
import "rst.j" as rst;
import "./links.j" as links;
import "./names.j" as names;

/** The formats a page may be written in. */
export def const FORMATS as list of string init ["markdown", "myst", "rst"];

/**
 * Whether `format` is one of `FORMATS`.
 * @param format {string} a format name
 * @return {bool} true when it is one
 */
export func isFormat(format as string) as bool {
    return lists.contains(FORMATS, $format);
}

/**
 * A format's file extension in a source export: MyST is Markdown, told apart
 * by its front matter.
 * @param format {string} one of `FORMATS`
 * @return {string} `.md` or `.rst`
 */
export func extension(format as string) as string {
    if ($format == "rst") {
        return ".rst";
    }
    return ".md";
}

/**
 * A page's text as a document tree, page links already link nodes
 * (Markdown's `[[...]]` included).
 * @param format {string} one of `FORMATS`
 * @param text {string} the page's source
 * @return {doctree.Node} the document
 * @throws {Error} kind "value" for an unknown format; "limit" for a page past
 *     a reader's caps
 */
export func parse(format as string, text as string) as doctree.Node {
    match ($format) {
        when "markdown" {
            return links.wikiLinks(markdown.parse($text, markdown.ParseOptions{math: true}));
        }
        when "myst" { return myst.parse($text); }
        when "rst" { return rst.parse($text); }
        else { throw Error{kind: "value", message: "unknown page format " + $format}; }
    }
}

/**
 * Parse a page's text: as `parse`, its relative links (`./Schema`,
 * `../Overview`) then written as the pages they point at, from `page`.
 * @param format {string} one of `FORMATS`
 * @param text {string} the page's source
 * @param page {string} the page's name, normalized
 * @return {doctree.Node} the document
 */
export func parsePage(format as string, text as string, page as string) as doctree.Node {
    return links.absolute(parse($format, $text), $page);
}

/**
 * The reader's diagnostics for a page: an unknown directive or role, a bad
 * table. Markdown has none; every text is Markdown.
 * @param format {string} one of `FORMATS`
 * @param text {string} the page's source
 * @return {list of string} one `line N: message` per diagnostic
 */
export func check(format as string, text as string) as list of string {
    def out as list of string;
    if ($format == "myst") {
        for (def d in myst.check($text)) {
            $out[] = "line {$d.line}: {$d.message}";
        }
    } elseif ($format == "rst") {
        for (def d in rst.check($text)) {
            $out[] = "line {$d.line}: {$d.message}";
        }
    }
    return $out;
}

/**
 * A page's title: the document's own (front matter, reST's promoted title),
 * else its first heading, else the page name.
 * @param tree {doctree.Node} the page's document
 * @param name {string} the page name
 * @return {string} the title
 */
export func title(tree as doctree.Node, name as string) as string {
    if ($tree.meta.title != "") {
        return $tree.meta.title;
    }
    for (def n in $tree.children) {
        if ($n.kind == "heading") {
            return doctree.textOf($n);
        }
    }
    return $name;
}

/**
 * The body as HTML, raw HTML in the page dropped.
 * @param tree {doctree.Node} the document, its links resolved
 * @return {string} the HTML
 */
export func toHtml(tree as doctree.Node) as string {
    return doctree.renderHtml($tree, doctree.HtmlOptions{allowRawHtml: false});
}

/**
 * A text moved to another format by `convert`.
 * @field text {string} the text in the new format
 * @field losses {list of string} what the new format cannot hold, one line
 *     each (`a table cell's alignment`, ...); empty when nothing is lost
 */
export def struct Converted {
    text as string,
    losses as list of string
};

# writeCaps is a format's writer's table of what it can hold.
func writeCaps(format as string) as doctree.Caps {
    match ($format) {
        when "markdown" { return markdown.WRITE_CAPS; }
        when "myst" { return myst.WRITE_CAPS; }
        else { return rst.WRITE_CAPS; }
    }
}

# writeAs writes a tree in a format, leaving out what it cannot hold (the
# losses `convert` lists).
func writeAs(format as string, tree as doctree.Node) as string {
    match ($format) {
        when "markdown" { return markdown.write($tree, markdown.WriteOptions{onLoss: "drop"}); }
        when "myst" { return myst.write($tree, myst.WriteOptions{onLoss: "drop"}); }
        else { return rst.write($tree, rst.WriteOptions{onLoss: "drop"}); }
    }
}

# slugLinks writes each page link's target the way every format keeps it: the
# name with `_` for spaces (reST drops spaces from a link target).
func slugLinks(tree as doctree.Node) as doctree.Node {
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
            $n.url = names.slug(names.normalize($t.name));
            if ($t.fragment != "") {
                $n.url = $n.url + "#" + $t.fragment;
            }
            return $n;
        },
        ["link"]);
}

/**
 * Write a document in a format, leaving out what the format cannot hold.
 * @param format {string} one of `FORMATS`
 * @param tree {doctree.Node} the document
 * @return {string} the text
 */
export func write(format as string, tree as doctree.Node) as string {
    return writeAs($format, $tree);
}

/**
 * Move a page's text to another format: read with `source`'s reader, written
 * with `target`'s writer, page links kept. What `target` cannot hold
 * (`doctree.losses` against its writer) is listed, for the editor to confirm.
 * @param source {string} the text's format
 * @param target {string} the new format
 * @param text {string} the text
 * @return {Converted} the new text and the losses
 * @throws {Error} kind "value" for an unknown format
 */
export func convert(source as string, target as string, text as string) as Converted {
    if (not isFormat($target)) {
        throw Error{kind: "value", message: "unknown page format " + $target};
    }
    def tree as doctree.Node init slugLinks(parse($source, $text));
    def out as Converted;
    def counts as map of string to int;
    def order as list of string;
    for (def l in doctree.losses($tree, writeCaps($target))) {
        def line as string init lossLine($l);
        if (not maps.has($counts, $line)) {
            $counts[$line] = 0;
            $order[] = $line;
        }
        $counts[$line] = $counts[$line] + 1;
    }
    for (def line in $order) {
        if ($counts[$line] > 1) {
            $out.losses[] = $line + ", {$counts[$line]} times";
        } else {
            $out.losses[] = $line;
        }
    }
    $out.text = writeAs($target, $tree);
    return $out;
}

# lossLine says one loss in words: `a cell's align (left out)`.
func lossLine(l as doctree.Loss) as string {
    def kind as string init strings.replace($l.kind, "_", " ");
    def article as string init "a ";
    if (regex.matches('^[aeiou]', $kind)) {
        $article = "an ";
    }
    if ($l.what == "kind") {
        return $article + $kind + " (only its content is kept)";
    }
    if ($l.what == "extension") {
        return $article + $kind + " (left out)";
    }
    return $article + $kind + "'s " + strings.replace($l.what, "attrs/", "") + " (left out)";
}

/**
 * A page file split into its metadata and its body, as `lore import source`
 * reads one: YAML front matter in Markdown and MyST, a leading field list of
 * lore's keys in reST.
 * @field meta {map of string to string} `page`, `format`, `title`, ...
 * @field body {string} the text without them
 */
export def struct PageFile {
    meta as map of string to string,
    body as string
};

# The keys an export writes into a reST page's docinfo.
def const RST_KEYS as string init '^:(page|title|date|revision|format|authors|editor): ?(.*)$';

/**
 * Split a page file's metadata from its body.
 * @param ext {string} `.md` or `.rst`
 * @param text {string} the file's text
 * @return {PageFile} the metadata and the body
 */
export func splitFile(ext as string, text as string) as PageFile {
    def f as PageFile;
    $f.body = $text;
    if ($ext == ".rst") {
        return splitRst($text);
    }
    if (not strings.startsWith($text, "---\n")) {
        return $f;
    }
    def end as int init strings.indexOf($text, "\n---\n", 3);
    if ($end < 0) {
        return $f;
    }
    def m as doctree.Meta init markdown.frontMatterMeta($text[4..$end + 1]);
    for (def k in $m.extra) {
        $f.meta[$k] = $m.extra[$k];
    }
    if ($m.title != "") {
        $f.meta["title"] = $m.title;
    }
    $f.body = strings.trimLeftSet($text[$end + 5..], "\n");
    return $f;
}

# splitRst takes the leading `:key: value` lines that are lore's keys.
func splitRst(text as string) as PageFile {
    def f as PageFile;
    def lines as list of string init strings.split($text, "\n");
    def i as int init 0;
    while ($i < len($lines) and regex.matches(RST_KEYS, $lines[$i])) {
        def m as regex.Match init regex.find(RST_KEYS, $lines[$i]);
        $f.meta[$m.groups[0]] = strings.trim($m.groups[1]);
        $i = $i + 1;
    }
    while ($i < len($lines) and strings.trim($lines[$i]) == "") {
        $i = $i + 1;
    }
    $f.body = strings.join($lines[$i..], "\n");
    if ($i == 0) {
        $f.body = $text;
    }
    return $f;
}
