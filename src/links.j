# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1

/**
 * Page links, decided once on the tree for all three formats: a `link` node
 * whose URL has no scheme and starts with neither `/`, `#` nor `?` points at a
 * page (`names.isPageUrl`). MyST's `{doc}` and every relative link already
 * parse to one; Markdown's `[[Page]]` and `[[Page|text]]` are turned into one
 * here (`wikiLinks`).
 * @module links
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use strings;
use lists;
use regex;
use maps;
import "doctree.j" as doctree;
import "./names.j" as names;

# `[[Page]]` or `[[Page|text]]`; neither part holds a bracket, the page no `|`.
def const WIKI_LINK as string init '\[\[([^\[\]|]+)(?:\|([^\[\]]*))?\]\]';

/** The class of a link to a page that does not exist. */
export def const MISSING_CLASS as string init "lore-missing";

/** The class of a link whose target is not a valid page name. */
export def const BAD_CLASS as string init "lore-bad-link";

func textNode(s as string) as doctree.Node {
    return doctree.Node{kind: "text", text: $s};
}

/**
 * Turn Markdown's `[[Page]]` and `[[Page|text]]` into link nodes. Only text
 * is searched, so a `[[...]]` in code stays as written, and so does one that
 * emphasis splits (`[[a *b* c]]`).
 * @param tree {doctree.Node} a Markdown document
 * @return {doctree.Node} the document with the links
 */
export func wikiLinks(tree as doctree.Node) as doctree.Node {
    return doctree.transform($tree, expandChildren);
}

# expandChildren replaces each text child holding `[[...]]` by text and link
# nodes; a link's own children are left alone (links do not nest).
func expandChildren(n as doctree.Node) as doctree.Node {
    if ($n.kind == "link") {
        return $n;
    }
    def found as bool init false;
    for (def c in $n.children) {
        if ($c.kind == "text" and strings.contains($c.text, "[[")) {
            $found = true;
            break;
        }
    }
    if (not $found) {
        return $n;
    }
    def kids as list of doctree.Node;
    for (def c in $n.children) {
        if ($c.kind != "text" or not strings.contains($c.text, "[[")) {
            $kids[] = $c;
            continue;
        }
        for (def piece in splitText($c.text)) {
            $kids[] = $piece;
        }
    }
    $n.children = $kids;
    return $n;
}

# splitText cuts one text into text and link nodes at each `[[...]]`.
func splitText(s as string) as list of doctree.Node {
    def out as list of doctree.Node;
    def at as int init 0;
    for (def m in regex.findAll(WIKI_LINK, $s)) {
        if ($m.start > $at) {
            $out[] = textNode($s[$at..$m.start]);
        }
        def label as string init strings.trim($m.groups[1]);
        if ($label == "") {
            # [[./Schema]] reads as "Schema": the path is how to get there.
            $label = regex.replace('^(\.\.?/)+', strings.trim($m.groups[0]), "");
            if ($label == "") {
                $label = strings.trim($m.groups[0]);
            }
        }
        $out[] = doctree.Node{
            kind: "link",
            url: strings.trim($m.groups[0]),
            children: [textNode($label)]
        };
        $at = $m.end;
    }
    if ($at < len($s)) {
        $out[] = textNode($s[$at..]);
    }
    return $out;
}

/**
 * Whether a page link is relative: its target starts with `./` or `../`.
 * @param url {string} a link node's URL
 * @return {bool} true for a relative page link
 */
export func isRelative(url as string) as bool {
    return names.isPageUrl($url) and
        (strings.startsWith($url, "./") or strings.startsWith($url, "../"));
}

/**
 * The page a relative target points at, from the page it is written on: the
 * target's leading `./` and `../` walk from that page's folder (the parts of
 * its name before the last `/`), as in a file system.
 * @param page {string} the page the link is on, normalized
 * @param written {string} the target as written (`./Schema`, `../Overview`),
 *     its fragment already split off
 * @return {string} the page's name, not yet normalized; `""` when it climbs
 *     above the top or names no page (`./`)
 */
export func resolveName(page as string, written as string) as string {
    def folder as list of string;
    def parts as list of string init strings.split($page, "/");
    for (def i in 0..len($parts) - 1) {
        $folder[] = $parts[$i];
    }
    def rest as list of string init strings.split($written, "/");
    def at as int init 0;
    while ($at < len($rest) and ($rest[$at] == "." or $rest[$at] == "..")) {
        if ($rest[$at] == "..") {
            if (len($folder) == 0) {
                return "";
            }
            $folder = $folder[..len($folder) - 1];
        }
        $at = $at + 1;
    }
    if ($at >= len($rest) or strings.join($rest[$at..], "/") == "") {
        return "";
    }
    for (def i in $at..len($rest)) {
        $folder[] = $rest[$i];
    }
    return strings.join($folder, "/");
}

/**
 * The shortest relative target from one page to another: what a link on
 * `from` writes to reach `target` (`./Schema`, `../Overview`), or `target` itself
 * when the two share no folder.
 * @param from {string} the page the link is on
 * @param target {string} the page it points at
 * @return {string} the target, spaces as `_`
 */
export func relativeName(from as string, target as string) as string {
    def a as list of string init strings.split($from, "/");
    def b as list of string init strings.split($target, "/");
    def common as int init 0;
    while ($common < len($a) - 1 and $common < len($b) - 1 and $a[$common] == $b[$common]) {
        $common = $common + 1;
    }
    if ($common == 0) {
        return names.slug($target);
    }
    def out as string init "";
    def ups as int init len($a) - 1 - $common;
    if ($ups == 0) {
        $out = "./";
    }
    for (def i in 0..$ups) {
        $out = $out + "../";
    }
    def tail as list of string;
    for (def i in $common..len($b)) {
        $tail[] = $b[$i];
    }
    return $out + names.slug(strings.join($tail, "/"));
}

/**
 * Write every relative page link of a page as the page it points at, so
 * everything after (the link rows, the rendering, the existence check, the
 * exports) sees absolute names. A link that climbs above the top is left as
 * written: no page name, it renders as a bad link and `lore check` lists it.
 * @param tree {doctree.Node} the page's document
 * @param page {string} the page's name, normalized
 * @return {doctree.Node} the document, its relative links absolute
 */
export func absolute(tree as doctree.Node, page as string) as doctree.Node {
    return doctree.transformKinds(
        $tree,
        func(n as doctree.Node) as doctree.Node {
            if (not isRelative($n.url)) {
                return $n;
            }
            def t as names.Target init names.target($n.url);
            def name as string init resolveName($page, $t.name);
            if ($name == "" or not names.isValid($name)) {
                return $n;
            }
            $n.url = names.urlPath(names.normalize($name));
            if ($t.fragment != "") {
                $n.url = $n.url + "#" + $t.fragment;
            }
            return $n;
        },
        ["link", "image"]);
}

# walkLinks collects every link's and image's URL below `n`, in document
# order: an image of a file page links to it as a link does.
func walkLinks(n as doctree.Node, out as list of string) as list of string {
    if ($n.kind == "link" or $n.kind == "image") {
        $out[] = $n.url;
    }
    for (def c in $n.children) {
        $out = walkLinks($c, $out);
    }
    return $out;
}

/**
 * Every link's URL in a document, in order.
 * @param tree {doctree.Node} the document
 * @return {list of string} the URLs
 */
export func urls(tree as doctree.Node) as list of string {
    return walkLinks($tree, []);
}

/**
 * The pages a document links to, each once, in the order first linked:
 * what the `links` rows hold. A link whose target is not a valid name is
 * left out.
 * @param tree {doctree.Node} the document
 * @return {list of string} the normalized page names
 */
export func targets(tree as doctree.Node) as list of string {
    def seen as map of string to bool;
    def out as list of string;
    for (def url in walkLinks($tree, [])) {
        if (not names.isPageUrl($url)) {
            continue;
        }
        def raw as string init names.target($url).name;
        if (not names.isValid($raw)) {
            continue;
        }
        def name as string init names.normalize($raw);
        if (not maps.has($seen, $name)) {
            $seen[$name] = true;
            $out[] = $name;
        }
    }
    return $out;
}

/**
 * The page links whose target is no page name (`[[a<b]]`, a reST target
 * with `#` in the name): what renders as a struck-out link.
 * @param tree {doctree.Node} the document
 * @return {list of string} the targets as written, each once
 */
export func badTargets(tree as doctree.Node) as list of string {
    def out as list of string;
    for (def url in walkLinks($tree, [])) {
        if (names.isPageUrl($url) and not names.isValid(names.target($url).name) and
            not lists.contains($out, $url)) {
            $out[] = $url;
        }
    }
    return $out;
}

/**
 * Point every page link at its page: `base` + the name's URL path (+ the
 * fragment), with `MISSING_CLASS` when the page does not exist, and `"#"`
 * with `BAD_CLASS` when the target is no valid name. Other links are kept.
 * @param tree {doctree.Node} the document
 * @param existing {map of string to bool} the names of the pages that exist
 *     (redirects count)
 * @param base {string} what a page's URL path is appended to: `/wiki/` live,
 *     a relative prefix in an export
 * @param suffix {string} appended after the path: `""` live, `.html` in an
 *     export
 * @return {doctree.Node} the document with its links resolved
 */
export func resolve(
    tree as doctree.Node,
    existing as map of string to bool,
    base as string,
    suffix as string) as doctree.Node {
    return doctree.transformKinds(
        $tree,
        func(n as doctree.Node) as doctree.Node {
            if (not names.isPageUrl($n.url)) {
                return $n;
            }
            def t as names.Target init names.target($n.url);
            if (not names.isValid($t.name)) {
                $n.url = "#";
                $n.attrs["class"] = BAD_CLASS;
                return $n;
            }
            def name as string init names.normalize($t.name);
            $n.url = $base + names.urlPath($name) + $suffix;
            if ($t.fragment != "") {
                $n.url = $n.url + "#" + $t.fragment;
            }
            if (not maps.has($existing, $name)) {
                $n.attrs["class"] = MISSING_CLASS;
            }
            return $n;
        },
        ["link"]);
}

/** The class of an image whose file does not exist. */
export def const MISSING_FILE_CLASS as string init "lore-missing-file";

/**
 * Point every image of a page's file at the file's bytes: `base` + the name's
 * URL path (`/file/Project1/schema.png` live, a relative path in an export).
 * An image of a file that does not exist keeps no source and is marked
 * `MISSING_FILE_CLASS`; an image from elsewhere (`https://...`) is kept.
 * @param tree {doctree.Node} the document, its links absolute
 * @param files {map of string to bool} the names of the file pages
 * @param base {string} what a file's URL path is appended to
 * @return {doctree.Node} the document with its images resolved
 */
export func resolveFiles(
    tree as doctree.Node,
    files as map of string to bool,
    base as string) as doctree.Node {
    return doctree.transformKinds(
        $tree,
        func(n as doctree.Node) as doctree.Node {
            if (not names.isPageUrl($n.url)) {
                return $n;
            }
            def t as names.Target init names.target($n.url);
            if (not names.isValid($t.name)) {
                $n.url = "";
                $n.attrs["class"] = BAD_CLASS;
                return $n;
            }
            def name as string init names.normalize($t.name);
            if (not maps.has($files, $name)) {
                $n.url = "";
                $n.attrs["class"] = MISSING_FILE_CLASS;
                return $n;
            }
            $n.url = $base + names.urlPath($name);
            return $n;
        },
        ["image"]);
}
