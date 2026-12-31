# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1

/**
 * Pages as documents: PDF (`doctree` and `pdf`), DOCX and ODT
 * (`@deckyard/docs`), drawn in the theme's `print` layer: one page, or a
 * book of many (`lore export pdf|docx|odt`).
 *
 * A book is one document tree: a title, a table of contents, then each page a
 * chapter (its headings one level down), page links pointing at the
 * chapters, links to pages outside the book plain text. What a format
 * cannot show is dropped and listed (`losses`).
 * @module books
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use strings;
use lists;

use maps;
use regex;
use convert;
use time;
use fs;
import "doctree.j" as doctree;
import "pdf.j" as pdf;
import "@deckyard/docs/docs.j" as docs;
import "@jennifer/themes/model.j" as model;
import "@jennifer/themes/themes.j" as themes;
import "./names.j" as names;
import "./markup.j" as markup;
import "./links.j" as links;
import "./export.j" as ex;
import "./store.j" as store;

/** The document formats. */
export def const FORMATS as list of string init ["pdf", "docx", "odt"];

/**
 * How a document looks and what it says about itself.
 * @field paper {model.Resolved} the theme's `print` layer
 * @field fontFile {string} a TrueType font for the PDF's text (`pdf_font`),
 *     `""` for the theme's standard-14 fonts
 * @field title {string} the document's title
 * @field date {string} when its text was saved, ISO 8601 UTC
 * @field lang {string} its language (BCP 47)
 * @field authors {list of string} its authors, `[]` to name no one
 * @field creator {string} what made it (`lore 0.1.0`)
 * @field pdfa {bool} claim PDF/A-2b (needs `fontFile`)
 * @field images {map of string to bytes} the pictures the document embeds,
 *     by their URL on the tree (`books.fileImages`)
 */
export def struct Look {
    paper as model.Resolved,
    fontFile as string,
    title as string,
    date as string,
    lang as string,
    authors as list of string,
    creator as string,
    pdfa as bool,
    images as map of string to bytes init {}
};

/**
 * The anchor of a page's chapter in a book.
 * @param name {string} the page
 * @return {string} e.g. `page-deck-guide-install`
 */
export func anchor(name as string) as string {
    return "page-" +
        strings.trimSet(regex.replace('[^a-z0-9]+', strings.lower(strings.fold($name)), "-"), "-");
}

# chapterLinks points each page link at its chapter when the page is in the
# book (`inBook`), and turns it into its text when it is not.
func chapterLinks(tree as doctree.Node, inBook as map of string to bool) as doctree.Node {
    return doctree.transformKinds(
        $tree,
        func(n as doctree.Node) as doctree.Node {
            if (not names.isPageUrl($n.url)) {
                return $n;
            }
            def t as names.Target init names.target($n.url);
            if (names.isValid($t.name) and maps.has($inBook, names.normalize($t.name))) {
                $n.url = "#" + anchor(names.normalize($t.name));
                return $n;
            }
            return doctree.Node{kind: "emphasis", children: $n.children};
        },
        ["link"]);
}

# headingIds collects a tree's heading ids, each with its name in the book
# (`--`, which no page's `anchor` holds, keeps the two apart).
func headingIds(
    n as doctree.Node,
    prefix as string,
    ids as map of string to string) as map of string to string {
    if ($n.kind == "heading") {
        $ids[$n.attrs["id"]] = $prefix + "--" + $n.attrs["id"];
    }
    for (def c in $n.children) {
        $ids = headingIds($c, $prefix, $ids);
    }
    return $ids;
}

# chapterAnchors gives every heading of a page an id no other chapter has, and
# points the page's links to its own headings at them. The page's top heading
# is the chapter's own (`anchor`).
func chapterAnchors(page as doctree.Node, name as string) as doctree.Node {
    def tree as doctree.Node init markup.anchored($page);
    def ids as map of string to string init headingIds($tree, anchor($name), {});
    if (len($tree.children) > 0 and $tree.children[0].kind == "heading" and
        $tree.children[0].level == 1) {
        $ids[$tree.children[0].attrs["id"]] = anchor($name);
    }
    return doctree.transformKinds(
        $tree,
        func(n as doctree.Node) as doctree.Node {
            if ($n.kind == "heading") {
                $n.attrs["id"] = $ids[$n.attrs["id"]];
            } elseif (strings.startsWith($n.url, "#") and maps.has($ids, $n.url[1..])) {
                $n.url = "#" + $ids[$n.url[1..]];
            }
            return $n;
        },
        ["heading", "link", "ref"]);
}

# shifted moves a chapter's headings down so that the shallowest is level 2,
# under the chapter's own.
func shifted(tree as doctree.Node) as doctree.Node {
    def top as int init 7;
    for (def k in $tree.children) {
        if ($k.kind == "heading" and $k.level < $top) {
            $top = $k.level;
        }
    }
    if ($top >= 2) {
        return $tree;
    }
    return doctree.transformKinds(
        $tree,
        func(n as doctree.Node) as doctree.Node {
            if ($n.level < 6) {
                $n.level = $n.level + 1;
            }
            return $n;
        },
        ["heading"]);
}

# steps lets no heading go more than one level below the one before it
# (`before` the level above the first): tagged PDF refuses a skipped level.
func steps(nodes as list of doctree.Node, before as int) as list of doctree.Node {
    def out as list of doctree.Node;
    def last as int init $before;
    for (def n in $nodes) {
        def k as doctree.Node init $n;
        if ($k.kind == "heading") {
            if ($k.level > $last + 1) {
                $k.level = $last + 1;
            }
            $last = $k.level;
        }
        $out[] = $k;
    }
    return $out;
}

func textNode(s as string) as doctree.Node {
    return doctree.Node{kind: "text", text: $s};
}

/**
 * One page as a document tree: its title on top when the text has no
 * heading of its own, links to other pages as their text (or under
 * `baseUrl` when it is set).
 * @param p {ex.Page} the page
 * @param baseUrl {string} the wiki's URL, `""` for none
 * @return {doctree.Node} the document
 */
export func pageTree(p as ex.Page, baseUrl as string) as doctree.Node {
    def tree as doctree.Node init markup.anchored(markup.parsePage($p.format, $p.body, $p.name));
    if ($baseUrl != "") {
        def base as string init strings.trimRightSet($baseUrl, "/") + "/wiki/";
        $tree = links.resolve($tree, {}, $base, "");
        $tree = doctree.transformKinds(
            $tree,
            func(n as doctree.Node) as doctree.Node {
                if (maps.has($n.attrs, "class")) {
                    $n.attrs = maps.delete($n.attrs, "class");
                }
                return $n;
            },
            ["link"]);
    } else {
        $tree = chapterLinks($tree, {});
    }
    def first as bool init len($tree.children) > 0 and $tree.children[0].kind == "heading";
    if (not $first) {
        def h as doctree.Node init doctree.Node{
            kind: "heading",
            level: 1,
            children: [textNode($p.title)]
        };
        def kids as list of doctree.Node init [$h];
        for (def k in $tree.children) {
            $kids[] = $k;
        }
        $tree.children = $kids;
    }
    $tree.children = steps($tree.children, 0);
    $tree.meta.title = $p.title;
    $tree.meta.date = $p.savedAt;
    return $tree;
}

/**
 * A book: a title, the date, a table of contents, then every page a
 * chapter, in the order given.
 * @param pages {list of ex.Page} the pages, in book order
 * @param title {string} the book's title
 * @param date {string} the date of the newest text, ISO 8601 UTC
 * @return {doctree.Node} the document
 */
export func bookTree(pages as list of ex.Page, title as string, date as string) as doctree.Node {
    def inBook as map of string to bool;
    for (def p in $pages) {
        $inBook[$p.name] = true;
    }
    def kids as list of doctree.Node init [
        doctree.Node{kind: "heading", level: 1, children: [textNode($title)]},
        doctree.Node{kind: "paragraph", children: [textNode("As of " + $date[..10] + ".")]},
        doctree.Node{kind: "toc", title: "Contents", attrs: {"depth": "1"}}
    ];
    for (def p in $pages) {
        def body as list of doctree.Node init chapterLinks(
            chapterAnchors(markup.parsePage($p.format, $p.body, $p.name), $p.name),
            $inBook).children;
        # The page's own top heading is the chapter's; else its title is.
        def head as doctree.Node init doctree.Node{
            kind: "heading",
            level: 1,
            children: [textNode($p.title)]
        };
        if (len($body) > 0 and $body[0].kind == "heading" and $body[0].level == 1) {
            $head = $body[0];
            $body = $body[1..];
        }
        $head.attrs["id"] = anchor($p.name);
        # reST marks its title heading `title`, which a table of contents skips.
        if (maps.has($head.attrs, "class")) {
            $head.attrs = maps.delete($head.attrs, "class");
        }
        $kids[] = $head;
        for (def k in steps(shifted(doctree.Node{kind: "document", children: $body}).children, 1)) {
            $kids[] = $k;
        }
    }
    def doc as doctree.Node init doctree.Node{kind: "document", children: $kids};
    $doc.meta.title = $title;
    $doc.meta.date = $date;
    return $doc;
}

/**
 * What a format cannot show of a document: dropped when it is written.
 * @param tree {doctree.Node} the document
 * @param format {string} `pdf`, `docx` or `odt`
 * @return {list of string} one line per kind of loss, with how often
 */
export func losses(tree as doctree.Node, format as string) as list of string {
    if ($format != "pdf") {
        # @deckyard/docs reports no losses; the PDF's are the closest guide.
        return [];
    }
    def counts as map of string to int;
    def order as list of string;
    for (def l in doctree.losses($tree, doctree.PDF_CAPS)) {
        # A link is kept as a link annotation, outside the tag structure, and
        # lore writes the date itself: neither is lost.
        if (($l.kind == "link" and $l.what == "kind") or $l.what == "meta/date") {
            continue;
        }
        def line as string init $l.kind + " " + $l.what;
        if (not maps.has($counts, $line)) {
            $counts[$line] = 0;
            $order[] = $line;
        }
        $counts[$line] = $counts[$line] + 1;
    }
    def out as list of string;
    for (def line in $order) {
        $out[] = $line + " ({$counts[$line]})";
    }
    return $out;
}

# rgb reads `#rrggbb` as a fill.
func rgb(hex as string) as doctree.Fill {
    if (not regex.matches('^#[0-9A-Fa-f]{6}$', $hex)) {
        return doctree.Fill{on: false, r: 0, g: 0, b: 0};
    }
    return doctree.Fill{
        on: true,
        r: convert.toInt($hex[1..3], 16),
        g: convert.toInt($hex[3..5], 16),
        b: convert.toInt($hex[5..7], 16)
    };
}

# variant names a standard-14 face of the family of `font`: `bold` or
# `italic`.
func variant(font as string, kind as string) as string {
    def family as string init strings.split($font, "-")[0];
    match ($family) {
        when "Times" { if ($kind == "bold") {
            return "Times-Bold";
        }
        return "Times-Italic"; }
        when "Courier" { if ($kind == "bold") {
            return "Courier-Bold";
        }
        return "Courier-Oblique"; }
        else { if ($kind == "bold") {
            return "Helvetica-Bold";
        }
        return "Helvetica-Oblique"; }
    }
}

# imageUrls collects the URLs of a tree's images.
func imageUrls(n as doctree.Node, out as list of string) as list of string {
    if ($n.kind == "image") {
        $out[] = $n.url;
    }
    for (def c in $n.children) {
        $out = imageUrls($c, $out);
    }
    return $out;
}

/**
 * The files a document's images show, from the store: what `Look.images`
 * takes. An image of no file page, or from elsewhere, is left out.
 * @param st {store.Store} the store
 * @param tree {doctree.Node} the document, its links absolute
 * @return {map of string to bytes} each image's file, by its URL
 */
export func fileImages(st as store.Store, tree as doctree.Node) as map of string to bytes {
    def out as map of string to bytes;
    for (def url in imageUrls($tree, [])) {
        if (maps.has($out, $url) or not names.isPageUrl($url)) {
            continue;
        }
        def raw as string init names.target($url).name;
        if (not names.isValid($raw)) {
            continue;
        }
        def f as store.File init store.file($st, names.normalize($raw), 0);
        if ($f.rev > 0) {
            $out[$url] = $f.data;
        }
    }
    return $out;
}

/**
 * The PDF options of a look: the print layer's fonts and colours, or a
 * TrueType font for all text. Only with that font is the PDF tagged
 * (PDF/UA-1) or PDF/A: both embed every font, which the standard-14 fonts
 * are not.
 * @param look {Look} the look
 * @return {doctree.PdfOptions} the options
 */
export func pdfOptions(look as Look) as doctree.PdfOptions {
    def o as doctree.PdfOptions;
    def p as model.Resolved init $look.paper;
    $o.bodyFont = $p.fontBody;
    $o.boldFont = variant($p.fontBody, "bold");
    $o.italicFont = variant($p.fontBody, "italic");
    $o.monoFont = $p.fontMono;
    $o.headingFont = variant($p.fontHeading, "bold");
    $o.codeFill = rgb($p.light.codeBg);
    $o.codeBorder = rgb($p.light.border);
    $o.quoteRule = rgb($p.light.border);
    $o.title = $look.title;
    $o.author = strings.join($look.authors, ", ");
    $o.creator = $look.creator;
    $o.producer = $look.creator;
    $o.bookmarkLevel = 2;
    # PNG and JPEG pictures; another kind of image is left out.
    def n as int init 0;
    for (def url in lists.sort(maps.keys($look.images))) {
        def data as bytes init $look.images[$url];
        if (len($data) < 12) {
            continue;
        }
        def isJpeg as bool init $data[0] == 0xFF and $data[1] == 0xD8;
        def isPng as bool init $data[0] == 0x89 and $data[1] == 0x50;
        if ($isJpeg or $isPng) {
            $n = $n + 1;
            $o.images[$url] = pdf.loadImage("LoreImage{$n}", $data);
        }
    }
    if ($look.fontFile == "") {
        if ($look.pdfa) {
            throw Error{
                kind: "value",
                message: "PDF/A embeds every font: set pdf_font to a TrueType font"
            };
        }
        return $o;
    }
    # One TrueType face for every role, embedded: what tagged PDF (PDF/UA-1)
    # and PDF/A need, and what Unicode text needs.
    def face as pdf.LoadedFont init pdf.loadFont("LoreText", fs.readBytes($look.fontFile));
    $o.bodyFace = $face;
    $o.boldFace = $face;
    $o.italicFace = $face;
    $o.headingFace = $face;
    $o.monoFace = $face;
    $o.tagged = true;
    if ($look.pdfa) {
        $o.pdfa = "2b";
    }
    return $o;
}

/**
 * A document as PDF, with its title, date, language and an outline of its
 * headings; tagged (PDF/UA-1) with `pdf_font`.
 * @param tree {doctree.Node} the document
 * @param look {Look} the look
 * @return {bytes} the PDF
 */
export func toPdf(tree as doctree.Node, look as Look) as bytes {
    def t as doctree.Node init $tree;
    # Tagged PDF needs the language on the tree.
    $t.meta.lang = $look.lang;
    def doc as pdf.Document init doctree.renderPdfDoc($t, pdfOptions($look));
    if ($look.date != "") {
        $doc = pdf.info($doc, "CreationDate", pdf.pdfDate(time.fromIso($look.date)));
    }
    return pdf.render($doc);
}

/**
 * A document as DOCX or ODT, in the print layer's office fonts.
 * @param tree {doctree.Node} the document
 * @param look {Look} the look
 * @param format {string} `docx` or `odt`
 * @return {bytes} the file
 */
export func toOffice(tree as doctree.Node, look as Look, format as string) as bytes {
    # A DOCX or ODT reader makes its own table of contents from the headings.
    def t as doctree.Node init $tree;
    def kids as list of doctree.Node;
    for (def k in $t.children) {
        if ($k.kind != "toc") {
            $kids[] = $k;
        }
    }
    $t.children = $kids;
    # An image without its file (from elsewhere, or missing) is its alt text.
    $t = doctree.transformKinds(
        $t,
        func(n as doctree.Node) as doctree.Node {
            if (maps.has($look.images, $n.url)) {
                return $n;
            }
            return doctree.Node{kind: "text", text: $n.text};
        },
        ["image"]);
    def d as docs.Document init docs.fromDoctree($t, docs.TreeOptions{images: $look.images});
    $d.meta.title = $look.title;
    $d.meta.author = strings.join($look.authors, ", ");
    $d.meta.language = $look.lang;
    $d.meta.created = $look.date;
    $d.meta.modified = $look.date;
    $d.fonts = docs.fonts(
        themes.officeFont($look.paper.fontBody),
        themes.officeFont($look.paper.fontHeading),
        themes.officeFont($look.paper.fontMono));
    return docs.write($d, $format);
}

/**
 * A document in one of `FORMATS`.
 * @param tree {doctree.Node} the document
 * @param look {Look} the look
 * @param format {string} `pdf`, `docx` or `odt`
 * @return {bytes} the file
 * @throws {Error} kind "value" for another format
 */
export func render(tree as doctree.Node, look as Look, format as string) as bytes {
    match ($format) {
        when "pdf" { return toPdf($tree, $look); }
        when "docx", "odt" { return toOffice($tree, $look, $format); }
        else { throw Error{kind: "value", message: "no document format " + $format}; }
    }
}

/**
 * The pages of a book, in order: the front page first, then by name.
 * @param s {ex.Snapshot} the snapshot
 * @param front {string} the front page
 * @return {list of ex.Page} the pages
 */
export func order(s as ex.Snapshot, front as string) as list of ex.Page {
    def out as list of ex.Page;
    for (def p in $s.pages) {
        if ($p.name == $front) {
            $out[] = $p;
        }
    }
    for (def p in $s.pages) {
        # A file page is a chapter only when it has a description.
        if ($p.name != $front and not ($p.file.rev > 0 and strings.trim($p.body) == "")) {
            $out[] = $p;
        }
    }
    return $out;
}
