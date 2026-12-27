# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

/**
 * Full-text search: an inverted index in a `kv.Store`, one key per term, so
 * that indexing a page rewrites only that page's terms.
 *
 * - `w:<term>` holds the pages with the term: one `count<TAB>name` line each.
 * - `t:NAME` holds the page's terms, one per line, to remove them again.
 * - `s:NAME` holds the page's text, `h:NAME` its title, for the results.
 *
 * A term is a run of Unicode letters and digits, lower-cased and with its
 * Latin diacritics folded (`Café` is `cafe`). One task writes (the cache
 * task); readers may see a page between its old and new terms for a moment.
 * @module search
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use kv;
use strings;
use lists;
use maps;
use regex;
use convert;
import "doctree.j" as doctree;

/** The most results a search returns. */
export def const MAX_RESULTS as int init 50;

/** How much text a result shows around the first hit, in characters. */
export def const SNIPPET as int init 160;

/** How much of it comes before the hit. */
export def const LEAD as int init 50;

/**
 * One result.
 * @field name {string} the page
 * @field title {string} its title
 * @field snippet {string} plain text around the first hit
 * @field score {int} how many times the terms occur
 */
export def struct Hit {
    name as string,
    title as string,
    snippet as string,
    score as int
};

/**
 * The terms of a text, in order, repeats kept.
 * @param text {string} any text
 * @return {list of string} the terms
 */
export func terms(text as string) as list of string {
    def out as list of string;
    for (def m in regex.findAll('[\p{L}\p{N}]+', strings.lower(strings.fold($text)))) {
        $out[] = $m.text;
    }
    return $out;
}

/**
 * A document's text: every text, code and maths node, separated by spaces,
 * so that words of two blocks never run together.
 * @param tree {doctree.Node} the document
 * @return {string} the text
 */
export func plainText(tree as doctree.Node) as string {
    return strings.trim(regex.replace('\s+', strings.join(collect($tree, []), " "), " "));
}

func collect(n as doctree.Node, out as list of string) as list of string {
    def acc as list of string init $out;
    if ($n.text != "" and len($n.children) == 0) {
        $acc[] = $n.text;
    }
    for (def c in $n.children) {
        $acc = collect($c, $acc);
    }
    return $acc;
}

# entries reads `w:<term>` into page -> count.
func entries(store as kv.Store, term as string) as map of string to int {
    def out as map of string to int;
    for (def line in strings.split(kv.get($store, "w:" + $term), "\n")) {
        def tab as int init strings.indexOf($line, "\t");
        if ($tab > 0) {
            $out[$line[$tab + 1..]] = convert.toInt($line[..$tab]);
        }
    }
    return $out;
}

func writeEntries(store as kv.Store, term as string, pages as map of string to int) as null {
    if (len($pages) == 0) {
        kv.delete($store, "w:" + $term);
        return;
    }
    def lines as list of string;
    for (def name in lists.sort(maps.keys($pages))) {
        $lines[] = "{$pages[$name]}\t" + $name;
    }
    kv.set($store, "w:" + $term, strings.join($lines, "\n"), 0);
}

/**
 * Take a page out of the index (deleted, moved away, a redirect).
 * @param store {kv.Store} the index
 * @param name {string} the page
 */
export func drop(store as kv.Store, name as string) as null {
    for (def term in strings.split(kv.get($store, "t:" + $name), "\n")) {
        if ($term == "") {
            continue;
        }
        def pages as map of string to int init entries($store, $term);
        writeEntries($store, $term, maps.delete($pages, $name));
    }
    for (def k in ["t:", "s:", "h:"]) {
        kv.delete($store, $k + $name);
    }
}

/**
 * Index a page: its title and text, replacing what was indexed for it.
 * @param store {kv.Store} the index
 * @param name {string} the page
 * @param title {string} its title
 * @param text {string} its plain text (`plainText`)
 */
export func put(store as kv.Store, name as string, title as string, text as string) as null {
    drop($store, $name);
    def counts as map of string to int;
    for (def term in terms($title + " " + $name + " " + $text)) {
        if (maps.has($counts, $term)) {
            $counts[$term] = $counts[$term] + 1;
        } else {
            $counts[$term] = 1;
        }
    }
    for (def term in $counts) {
        def pages as map of string to int init entries($store, $term);
        $pages[$name] = $counts[$term];
        writeEntries($store, $term, $pages);
    }
    kv.set($store, "t:" + $name, strings.join(maps.keys($counts), "\n"), 0);
    kv.set($store, "s:" + $name, $text, 0);
    kv.set($store, "h:" + $name, $title, 0);
}

/**
 * Search: the pages holding every term of `query`, those with the terms in
 * their title or name first, then by how often the terms occur, then by
 * name.
 * @param store {kv.Store} the index
 * @param query {string} what the reader typed
 * @return {list of Hit} at most `MAX_RESULTS` results
 */
export func find(store as kv.Store, query as string) as list of Hit {
    def wanted as list of string init lists.unique(terms($query));
    if (len($wanted) == 0) {
        return [];
    }
    def found as map of string to int init entries($store, $wanted[0]);
    for (def term in $wanted[1..]) {
        def more as map of string to int init entries($store, $term);
        def both as map of string to int;
        for (def name in $found) {
            if (maps.has($more, $name)) {
                $both[$name] = $found[$name] + $more[$name];
            }
        }
        $found = $both;
    }
    def ranked as list of string;
    for (def name in $found) {
        def head as list of string init terms(kv.get($store, "h:" + $name) + " " + $name);
        def inTitle as int init 0;
        for (def term in $wanted) {
            if (lists.contains($head, $term)) {
                $inTitle = $inTitle + 1;
            }
        }
        # Sorted as text: the title hits and the counts, inverted and padded,
        # then the name.
        $ranked[] = pad(999 - $inTitle) + pad(999999 - $found[$name]) + "\t" + $name;
    }
    def out as list of Hit;
    for (def key in lists.sort($ranked)) {
        if (len($out) >= MAX_RESULTS) {
            break;
        }
        def name as string init $key[strings.indexOf($key, "\t") + 1..];
        $out[] = Hit{
            name: $name,
            title: kv.get($store, "h:" + $name),
            snippet: snippet(kv.get($store, "s:" + $name), $wanted),
            score: $found[$name]
        };
    }
    return $out;
}

func pad(n as int) as string {
    def s as string init "{$n}";
    while (len($s) < 6) {
        $s = "0" + $s;
    }
    return $s;
}

/**
 * The part of a text around the first of the terms, about `SNIPPET`
 * characters, cut at spaces.
 * @param text {string} the page's text
 * @param wanted {list of string} the terms
 * @return {string} the snippet, with `...` where it is cut
 */
export func snippet(text as string, wanted as list of string) as string {
    def at as int init 0;
    for (def term in $wanted) {
        def m as regex.Match init regex.find('(?i)' + regex.escape($term), $text);
        if ($m.start >= 0) {
            $at = $m.start;
            break;
        }
    }
    def start as int init $at - LEAD;
    def lead as string init "";
    if ($start <= 0) {
        $start = 0;
    } else {
        def space as int init strings.indexOf($text, " ", $start);
        if ($space >= 0 and $space < $at) {
            $start = $space + 1;
        }
        $lead = "...";
    }
    def end as int init $start + SNIPPET;
    if ($end >= len($text)) {
        return $lead + $text[$start..];
    }
    def cut as int init strings.lastIndexOf($text[..$end], " ");
    if ($cut > $start) {
        $end = $cut;
    }
    return $lead + $text[$start..$end] + "...";
}
