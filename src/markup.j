# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1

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
use crypto;
use encoding;
import "doctree.j" as doctree;
import "markdown.j" as markdown;
import "myst.j" as myst;
import "rst.j" as rst;
import "./links.j" as links;
import "./names.j" as names;
import "@jennifer/themes/highlight.j" as highlight;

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
 * A heading's anchor, as GitHub makes it: lower case, punctuation dropped,
 * each space a `-`. Letters of any script stay.
 * @param text {string} the heading's text
 * @return {string} the anchor, `section` for a heading without a letter or digit
 */
export func anchor(text as string) as string {
    def s as string init strings.lower(strings.trim($text));
    $s = strings.replace(regex.replace('[^\p{L}\p{M}\p{N}_ -]', $s, ""), " ", "-");
    if (strings.trimSet($s, "-_") == "") {
        return "section";
    }
    return $s;
}

# idsOf collects the ids a tree already holds: a label's, a footnote's.
func idsOf(n as doctree.Node, taken as map of string to bool) as map of string to bool {
    if (maps.has($n.attrs, "id")) {
        $taken[$n.attrs["id"]] = true;
    }
    for (def c in $n.children) {
        $taken = idsOf($c, $taken);
    }
    return $taken;
}

# One step of `anchored`: the node, and the ids in use after it.
def struct Anchored {
    node as doctree.Node,
    taken as map of string to bool
};

func anchorNode(n as doctree.Node, taken as map of string to bool) as Anchored {
    if ($n.kind == "heading") {
        if (not maps.has($n.attrs, "id")) {
            def base as string init anchor(doctree.textOf($n));
            def id as string init $base;
            def again as int init 0;
            while (maps.has($taken, $id)) {
                $again = $again + 1;
                $id = "{$base}-{$again}";
            }
            $taken[$id] = true;
            $n.attrs["id"] = $id;
        }
        return Anchored{node: $n, taken: $taken};
    }
    for (def k in 0..len($n.children)) {
        def step as Anchored init anchorNode($n.children[$k], $taken);
        $n.children[$k] = $step.node;
        $taken = $step.taken;
    }
    return Anchored{node: $n, taken: $taken};
}

/**
 * Give every heading without an id one from its text (`anchor`), so a link can
 * point at it: a repeated heading gets `-1`, `-2`, ... An id the page sets (a
 * MyST label, a reST section) is kept.
 * @param tree {doctree.Node} the document
 * @return {doctree.Node} the document, every heading with an id
 */
export func anchored(tree as doctree.Node) as doctree.Node {
    return anchorNode($tree, idsOf($tree, {})).node;
}

/**
 * How many characters of code a page has highlighted: its first blocks, until
 * the next one would pass this. The rest stays plain, so a page of code cannot
 * hold up the reader (about half a second at this size).
 */
export def const MAX_HIGHLIGHT as int init 20000;

# The code blocks taken out of a tree: the tree with a mark for each one's
# text, the blocks by mark number, and how many characters may still be highlighted.
def struct Marked {
    node as doctree.Node,
    codes as map of string to doctree.Node,
    left as int
};

func markCode(m as Marked, mark as string) as Marked {
    if ($m.node.kind == "code") {
        def size as int init len($m.node.text);
        if ($size <= $m.left and highlight.handles($m.node.lang)) {
            def key as string init "{len($m.codes)}";
            $m.codes[$key] = $m.node;
            $m.node.text = $mark + $key + ".";
            $m.left = $m.left - $size;
        }
        return $m;
    }
    for (def k in 0..len($m.node.children)) {
        def step as Marked init markCode(
            Marked{node: $m.node.children[$k], codes: $m.codes, left: $m.left},
            $mark);
        $m.node.children[$k] = $step.node;
        $m.codes = $step.codes;
        $m.left = $step.left;
    }
    return $m;
}

/**
 * The body as HTML: raw HTML in the page as text, each heading with an anchor
 * (`anchored`), code in a language `highlight` knows with highlight.js class
 * names.
 * @param tree {doctree.Node} the document, its links resolved
 * @return {string} the HTML
 */
export func toHtml(tree as doctree.Node) as string {
    # Each code block is rendered with a mark for its text, which the
    # highlighted text (escaped by `highlight`) then replaces. The mark is
    # random, so no page can hold it.
    def mark as string init "code" + encoding.toText("hex", crypto.randBytes(16)) + "x";
    def m as Marked init markCode(
        Marked{node: anchored($tree), codes: {}, left: MAX_HIGHLIGHT},
        $mark);
    def html as string init doctree.renderHtml($m.node, doctree.HtmlOptions{allowRawHtml: false});
    if (len($m.codes) == 0) {
        return $html;
    }
    def parts as list of string init strings.split($html, $mark);
    def out as list of string init [$parts[0]];
    for (def part in $parts[1..]) {
        def dot as int init strings.indexOf($part, ".");
        def c as doctree.Node init $m.codes[$part[..$dot]];
        $out[] = highlight.toHtml($c.text, $c.lang) + $part[$dot + 1..];
    }
    return strings.join($out, "");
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
