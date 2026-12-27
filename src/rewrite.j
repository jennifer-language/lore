# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

/**
 * Rewriting the link targets in a page's source text, nothing else: what a
 * move does to the moved pages' relative links and, asked to, to the links
 * that pointed at the old names. lore never writes a page out again from
 * its tree (that would reformat it); one pattern per link syntax finds the
 * targets in the text, and the result is checked against the parsed page.
 * @module rewrite
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use regex;
use maps;
use convert;
import "./links.j" as links;
import "./markup.j" as markup;

# The link syntaxes the rewriter edits, per format: each pattern's three
# groups are what comes before the target, the target, and what comes after,
# so the three together are the whole match.
def const MD_WIKI as string init '(\[\[[ \t]*)([^\[\]|\n]+?)([ \t]*(?:\|[^\[\]\n]*)?\]\])';
def const MD_ANGLE as string init '(\]\([ \t]*<)([^<>\n]*)(>)';
def const MD_BARE as string init '(\]\([ \t]*)([^\s()<>]+)()';
def const MD_REF as string init '(?m)(^[ ]{0,3}\[[^\]\n]+\]:[ \t]*<?)([^\s<>]+)()';
def const MYST_DOC as string init '(\{doc\}`(?:[^`<\n]*<)?)([^`<>\n]+)(>?`)';
def const RST_LINK as string init '(`[^`<\n]*<)([^<>`\n]+)(>`__?)';

# Code, where a link syntax is text: fenced blocks, inline code, indented
# lines (Markdown and MyST); inline literals and indented lines (reST).
# Masking too much is safe: a link left alone fails the read-back check.
def const FENCE_TICKS as string init '(?ms)^[ ]{0,3}```.*?^[ ]{0,3}```[^\n]*$';
def const FENCE_TILDES as string init '(?ms)^[ ]{0,3}~~~.*?^[ ]{0,3}~~~[^\n]*$';
def const INDENTED as string init '(?m)^(?: {4}|\t)[^\n]*$';
def const CODE_DOUBLE as string init '``[^`]*``';
def const CODE_SINGLE as string init '`[^`\n]*`';

# codeRegions is where in `text` the code is, as [start, end) rune pairs.
func codeRegions(format as string, text as string) as list of list of int {
    def out as list of list of int;
    def patterns as list of string init [INDENTED, CODE_DOUBLE];
    if ($format != "rst") {
        $patterns = [FENCE_TICKS, FENCE_TILDES, INDENTED, CODE_DOUBLE, CODE_SINGLE];
    }
    for (def p in $patterns) {
        for (def m in regex.findAll($p, $text)) {
            # MyST's {doc}`Page` is a role, not code.
            if ($p == CODE_SINGLE and $m.start > 0 and $text[$m.start - 1..$m.start] == '}') {
                continue;
            }
            $out[] = [$m.start, $m.end];
        }
    }
    return $out;
}

func inside(regions as list of list of int, at as int) as bool {
    for (def r in $regions) {
        if ($at >= $r[0] and $at < $r[1]) {
            return true;
        }
    }
    return false;
}

/**
 * A rewritten text.
 * @field text {string} the text, the original when `ok` is false
 * @field changed {int} how many link targets changed
 * @field ok {bool} whether the text reads back with exactly the links
 *     intended; false leaves it as it was
 */
export def struct Rewritten {
    text as string,
    changed as int,
    ok as bool
};

# replaceTargets rewrites every match of `pattern` whose target is one of the
# page's link URLs (`present`), by `fn`.
func replaceTargets(
    format as string,
    pattern as string,
    text as string,
    present as map of string to bool,
    bare as bool,
    fn as func(string) as string) as list of string {
    def out as string init "";
    def at as int init 0;
    def changed as int init 0;
    def code as list of list of int init codeRegions($format, $text);
    for (def m in regex.findAll($pattern, $text)) {
        def target as string init $m.groups[1];
        if (inside($code, $m.start) or not maps.has($present, $target)) {
            continue;
        }
        def fresh as string init $fn($target);
        if ($fresh == $target) {
            continue;
        }
        # A bare Markdown target holds no space or parenthesis; the angle form
        # holds them.
        if ($bare and regex.matches('[\s()<>]', $fresh)) {
            $fresh = "<" + $fresh + ">";
        }
        $out = $out + $text[$at..$m.start] + $m.groups[0] + $fresh + $m.groups[2];
        $at = $m.end;
        $changed = $changed + 1;
    }
    return [$out + $text[$at..], "{$changed}"];
}

/**
 * Rewrite a page's link targets in its source text, nothing else, by `fn`:
 * given a target as written (`Deck_guide/Install#x`, `./Schema`), it returns
 * the target to write instead, or the same to keep it. Only targets the
 * parsed page really links to are touched (not a `[[...]]` in code), and the
 * result is parsed again: unless its links are exactly the old ones through
 * `fn`, the text is kept as it was (`ok` false).
 * @param format {string} the text's format
 * @param text {string} the source
 * @param fn {func(string) as string} a target as written to its new one
 * @return {Rewritten} the text and what changed
 */
export func rewrite(format as string, text as string, fn as func(string) as string) as Rewritten {
    def before as list of string init links.urls(markup.parse($format, $text));
    def present as map of string to bool;
    def expected as list of string;
    def wanted as int init 0;
    for (def u in $before) {
        $present[$u] = true;
        def fresh as string init $fn($u);
        $expected[] = $fresh;
        if ($fresh != $u) {
            $wanted = $wanted + 1;
        }
    }
    if ($wanted == 0) {
        return Rewritten{text: $text, changed: 0, ok: true};
    }
    def patterns as list of string init [RST_LINK];
    if ($format == "markdown") {
        $patterns = [MD_WIKI, MD_ANGLE, MD_BARE, MD_REF];
    } elseif ($format == "myst") {
        $patterns = [MYST_DOC, MD_ANGLE, MD_BARE, MD_REF];
    }
    def out as string init $text;
    def changed as int init 0;
    for (def p in $patterns) {
        def r as list of string init replaceTargets(
            $format,
            $p,
            $out,
            $present,
            $p == MD_BARE,
            $fn);
        $out = $r[0];
        $changed = $changed + convert.toInt($r[1]);
    }
    # The angle form a bare target may have gained reads back without its <>.
    def after as list of string init links.urls(markup.parse($format, $out));
    if ($after != $expected) {
        return Rewritten{text: $text, changed: 0, ok: false};
    }
    return Rewritten{text: $out, changed: $changed, ok: true};
}
