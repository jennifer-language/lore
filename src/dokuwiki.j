# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1

/**
 * DokuWiki's text format, converted to Markdown: what `lore import dokuwiki`
 * writes. DokuWiki's namespaces are lore's folders (`wiki:syntax` is
 * `Wiki/syntax`), its media (`{{wiki:logo.png}}`) lore's file pages.
 *
 * | DokuWiki | Markdown |
 * |---|---|
 * | `====== Title ======` (6 to 2 `=`) | `#` to `#####` |
 * | `**b**`, `//i//`, `__u__`, `''m''`, `<del>s</del>` | `**b**`, `*i*`, `*u*`, `` `m` ``, `~~s~~` |
 * | `[[page]]` (the same namespace) | `[[./page]]` |
 * | `[[ns:page\|text]]`, `[[:page]]` (from the root) | `[[Ns/page\|text]]` |
 * | `[[.:page]]`, `[[..:page]]` | `[[./page]]`, `[[../page]]` |
 * | `[[https://...\|text]]` | `[text](https://...)` |
 * | `{{ns:pic.png\|alt}}` | `![alt](Ns/pic.png)`, any other file a link |
 * | `  * a`, `  - a` (two spaces a level) | `- a`, `1. a` |
 * | `<code php>`, `<file>`, two-space indented lines | fenced code |
 * | `^ h ^ h ^` / `\| a \| b \|` | a pipe table |
 * | `((note))` | ` (note)` |
 * | `\\` at a line's end or before a space | a hard line break |
 * | `----` | `---` |
 *
 * Macros (`~~NOTOC~~`), plugins' tags and interwiki links (`[[wp>X]]`, as
 * their text) are left out; what is lost is never more than markup.
 * @module dokuwiki
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use strings;
use regex;
import "./names.j" as names;

/**
 * A DokuWiki page name (or namespace path) as a lore page name: `:` is `/`,
 * `_` a space, each part's first letter upper-cased only for the first.
 * @param id {string} e.g. `wiki:syntax_guide`
 * @return {string} e.g. `Wiki/syntax guide`, not yet normalized
 */
export func pageName(id as string) as string {
    def parts as list of string;
    for (def p in strings.split(strings.trimSet($id, ":"), ":")) {
        if ($p != "") {
            $parts[] = $p;
        }
    }
    return strings.join($parts, "/");
}

# target is a link's or a media reference's target as a lore name: from the
# root when it holds a namespace (`ns:page`, `:page`), relative (`./page`)
# when it is a bare name, `../` for each `..:`.
func target(raw as string, prefix as string) as string {
    def t as string init strings.trim($raw);
    if (strings.startsWith($t, "..:")) {
        def ups as string init "";
        while (strings.startsWith($t, "..:")) {
            $ups = $ups + "../";
            $t = $t[3..];
        }
        return $ups + names.slug(pageName($t));
    }
    if (strings.startsWith($t, ".:")) {
        return "./" + names.slug(pageName($t[2..]));
    }
    if (strings.startsWith($t, ":") or strings.contains($t, ":")) {
        return names.slug($prefix + pageName($t));
    }
    return "./" + names.slug(pageName($t));
}

# media is a `{{...}}` reference: an image as `![alt](...)`, another file as a
# link, an external one as written.
func media(inner as string, prefix as string) as string {
    def body as string init strings.trim($inner);
    def alt as string init "";
    def bar as int init strings.indexOf($body, "|");
    if ($bar >= 0) {
        $alt = strings.trim($body[$bar + 1..]);
        $body = strings.trim($body[..$bar]);
    }
    # A size or option after `?` (`?200`, `?nolink`) is left out.
    def q as int init strings.indexOf($body, "?");
    if ($q >= 0) {
        $body = $body[..$q];
    }
    def url as string init $body;
    if (not regex.matches('^[a-z][a-z0-9+.-]*://', $body)) {
        $url = target($body, $prefix);
    }
    if ($alt == "") {
        $alt = regex.replace('^.*[:/]', $body, "");
    }
    if (regex.matches('(?i)\.(png|jpe?g|gif|webp|svg)$', $body)) {
        return "![" + $alt + "](" + $url + ")";
    }
    return "[" + $alt + "](" + $url + ")";
}

# link is a `[[...]]` link.
func link(inner as string, prefix as string) as string {
    def t as string init $inner;
    def text as string init "";
    def bar as int init strings.indexOf($t, "|");
    if ($bar >= 0) {
        $text = strings.trim($t[$bar + 1..]);
        $t = strings.trim($t[..$bar]);
    }
    if (regex.matches('^[a-z][a-z0-9+.-]*://', $t) or strings.startsWith($t, "mailto:")) {
        if ($text == "") {
            return "<" + $t + ">";
        }
        return "[" + $text + "](" + $t + ")";
    }
    # Interwiki (`wp>Page`): its text.
    if (strings.contains($t, ">")) {
        if ($text != "") {
            return $text;
        }
        return $t[strings.indexOf($t, ">") + 1..];
    }
    def frag as string init "";
    def hash as int init strings.indexOf($t, "#");
    if ($hash >= 0) {
        $frag = "#" + $t[$hash + 1..];
        $t = $t[..$hash];
    }
    if ($t == "") {
        # `[[#section]]`: the page itself.
        return "[" + $text + "](" + $frag + ")";
    }
    def dest as string init target($t, $prefix) + $frag;
    if ($text == "") {
        return "[[" + $dest + "]]";
    }
    return "[[" + $dest + "|" + $text + "]]";
}

# inline converts one line's inline markup.
func inline(line as string, prefix as string) as string {
    # Code first: nothing inside it is markup.
    def codes as list of string;
    def s as string init $line;
    for (def pattern in ["%%(.*?)%%", "''(.*?)''", "<nowiki>(.*?)</nowiki>"]) {
        for (def m in regex.findAll($pattern, $s)) {
            $codes[] = $m.groups[0];
            $s = strings.replace($s, $m.text, "\u0000{len($codes) - 1}\u0000");
        }
    }
    for (def m in regex.findAll('\[\[(.*?)\]\]', $s)) {
        $s = strings.replace($s, $m.text, link($m.groups[0], $prefix));
    }
    for (def m in regex.findAll('\{\{(.*?)\}\}', $s)) {
        $s = strings.replace($s, $m.text, media($m.groups[0], $prefix));
    }
    $s = regex.replace('\(\((.*?)\)\)', $s, " ($1)");
    $s = regex.replace('<del>(.*?)</del>', $s, "~~$1~~");
    $s = regex.replace('__(.+?)__', $s, "*$1*");
    # `//` of a URL (`https://`) is no italic.
    $s = regex.replace('(^|[^:])//(.+?[^:])//', $s, "$1*$2*");
    $s = regex.replace('\\\\(\s|$)', $s, "  \n");
    $s = regex.replace('~~[A-Z]+~~', $s, "");
    for (def i in 0..len($codes)) {
        $s = strings.replace($s, "\u0000{$i}\u0000", "`" + $codes[$i] + "`");
    }
    return $s;
}

# heading converts `====== x ======` (6 `=` is level 1), `""` for no heading.
func heading(line as string, prefix as string) as string {
    def m as regex.Match init regex.find('^\s*(={2,6})\s*(.*?)\s*={2,6}\s*$', $line);
    if ($m.start < 0) {
        return "";
    }
    def level as int init 7 - len($m.groups[0]);
    return strings.replicate("#", $level) + " " + inline($m.groups[1], $prefix);
}

# tableRow converts `^ a ^ b ^` or `| a | b |`; `""` for no table row.
func tableRow(line as string, prefix as string) as list of string {
    def t as string init strings.trim($line);
    if (not (strings.startsWith($t, "^") or strings.startsWith($t, "|"))) {
        return [];
    }
    def cells as list of string;
    for (def c in regex.split('[\^|]', $t)) {
        $cells[] = strings.replace(inline(strings.trim($c), $prefix), "|", "\\|");
    }
    # The split leaves an empty cell before the first and after the last bar.
    if (len($cells) > 2) {
        $cells = $cells[1..len($cells) - 1];
    }
    return $cells;
}

/**
 * Convert one DokuWiki page to Markdown.
 * @param text {string} the page's DokuWiki text
 * @param prefix {string} the folder the wiki is imported under (`Old/`), `""`
 *     for the top: a link from DokuWiki's root starts there
 * @return {string} the Markdown
 */
export func toMarkdown(text as string, prefix as string) as string {
    def out as list of string;
    def lines as list of string init strings.split(strings.replace($text, "\r\n", "\n"), "\n");
    def i as int init 0;
    def fence as string init "";
    def table as list of list of string;
    while ($i < len($lines)) {
        def line as string init $lines[$i];
        $i = $i + 1;
        # Inside <code> or <file>: as written, to the closing tag.
        if ($fence != "") {
            if (regex.matches('^\s*</(code|file)>\s*$', $line)) {
                $out[] = "```";
                $fence = "";
            } else {
                $out[] = $line;
            }
            continue;
        }
        def open as regex.Match init regex.find('^\s*<(code|file)\b([^>]*)>(.*)$', $line);
        if ($open.start >= 0) {
            def lang as string init strings.trim(strings.split(strings.trim($open.groups[1]), " ")[0]);
            if ($lang == "-") {
                $lang = "";
            }
            # One-line <code>x</code>.
            def rest as string init $open.groups[2];
            def close as int init strings.indexOf($rest, "</" + $open.groups[0] + ">");
            $out[] = "```" + $lang;
            if ($close >= 0) {
                $out[] = $rest[..$close];
                $out[] = "```";
            } else {
                $fence = $open.groups[0];
                if (strings.trim($rest) != "") {
                    $out[] = $rest;
                }
            }
            continue;
        }
        # A table: rows until a line that is none.
        def row as list of string init tableRow($line, $prefix);
        if (len($row) > 0) {
            $table[] = $row;
            if ($i < len($lines) and len(tableRow($lines[$i], $prefix)) > 0) {
                continue;
            }
            def width as int init 0;
            for (def r in $table) {
                if (len($r) > $width) {
                    $width = len($r);
                }
            }
            def head as list of string init $table[0];
            while (len($head) < $width) {
                $head[] = "";
            }
            $out[] = "| " + strings.join($head, " | ") + " |";
            $out[] = "|" + strings.replicate(" --- |", $width);
            for (def r in $table[1..]) {
                def cells as list of string init $r;
                while (len($cells) < $width) {
                    $cells[] = "";
                }
                $out[] = "| " + strings.join($cells, " | ") + " |";
            }
            $table = [];
            continue;
        }
        def h as string init heading($line, $prefix);
        if ($h != "") {
            $out[] = $h;
            continue;
        }
        if (regex.matches('^\s*-{4,}\s*$', $line)) {
            $out[] = "---";
            continue;
        }
        # A list item: two spaces a level, `*` or `-`.
        def item as regex.Match init regex.find('^((?:  |\t)+)([*-])\s?(.*)$', $line);
        if ($item.start >= 0) {
            def depth as int init len(strings.replace($item.groups[0], "\t", "  ")) // 2;
            def mark as string init "- ";
            if ($item.groups[1] == "-") {
                $mark = "1. ";
            }
            $out[] = strings.replicate("   ", $depth - 1) + $mark +
                inline($item.groups[2], $prefix);
            continue;
        }
        # Two-space indented lines are preformatted.
        if (regex.matches('^(  |\t)\S', $line)) {
            $out[] = "```";
            $out[] = strings.trimPrefix(strings.trimPrefix($line, "  "), "\t");
            while ($i < len($lines) and regex.matches('^(  |\t)\S', $lines[$i]) and
                not regex.matches('^((?:  |\t)+)[*-]\s', $lines[$i])) {
                $out[] = strings.trimPrefix(strings.trimPrefix($lines[$i], "  "), "\t");
                $i = $i + 1;
            }
            $out[] = "```";
            continue;
        }
        def quote as regex.Match init regex.find('^(>+)\s?(.*)$', $line);
        if ($quote.start >= 0) {
            $out[] = strings.replicate("> ", len($quote.groups[0])) +
                inline($quote.groups[1], $prefix);
            continue;
        }
        $out[] = inline($line, $prefix);
    }
    if ($fence != "") {
        $out[] = "```";
    }
    return strings.trimRightSet(strings.join($out, "\n"), "\n") + "\n";
}
