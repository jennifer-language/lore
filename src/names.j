# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

/**
 * Page names: the one place a name is checked, and every form a name takes
 * (its key, its URL, its export path).
 *
 * A name is normalized before anything else looks at it: `_` is a space, runs
 * of spaces collapse, each `/`-separated segment is trimmed, and the first
 * letter is upper-cased. `Deck_guide`, `deck guide` and ` Deck  guide ` are
 * one page, `Deck guide`. Two names that differ only in case or diacritics
 * share a key (`key`), and the store refuses a second page with a taken key.
 *
 * Every name is in Unicode NFC first (`strings.normalize`), so a precomposed
 * `é` and `e` + U+0301 are one name, and one page.
 * @module names
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use strings;
use regex;
use encoding;
import "uri.j" as uri;

/** The longest name, in bytes of UTF-8. */
export def const MAX_BYTES as int init 200;

# Characters a name may not hold: controls, the path and link syntax of the
# three formats (`\`, `#` starts a fragment, `[ ] |` are `[[a|b]]`, `< >` a
# Markdown link destination, `{ }` a MyST role), and `?`, which would end a URL
# path.
def const REFUSED as string init '[\p{Cc}\\#\[\]|<>{}?]';

/**
 * Normalize a name, or refuse it.
 * @param raw {string} the name as written: in a link, a URL, a path or a form
 * @return {string} the page name
 * @throws {Error} kind "name" naming what is wrong
 */
export func normalize(raw as string) as string {
    if (regex.matches(REFUSED, $raw)) {
        bad($raw, 'a control character or one of \ # [ ] | < > { } ?');
    }
    def nfc as string init strings.normalize("nfc", $raw);
    def segments as list of string;
    for (def s in strings.split(strings.replace($nfc, "_", " "), "/")) {
        def seg as string init strings.trim(regex.replace('\s+', $s, " "));
        if ($seg == "") {
            bad($raw, "an empty part (a leading, trailing or doubled /)");
        }
        if (strings.startsWith($seg, ".")) {
            bad($raw, "a part starting with a dot");
        }
        $segments[] = $seg;
    }
    def name as string init strings.join($segments, "/");
    $name = strings.upper($name[0..1]) + $name[1..];
    if (encoding.lenBytes($name) > MAX_BYTES) {
        bad($raw, "more than {MAX_BYTES} bytes");
    }
    return $name;
}

# bad throws the "name" error for `raw`.
func bad(raw as string, why as string) as null {
    throw Error{kind: "name", message: "page name \"" + $raw + "\": " + $why};
}

/**
 * Whether a name normalizes, without saying why not.
 * @param raw {string} the name as written
 * @return {bool} true when `normalize` accepts it
 */
export func isValid(raw as string) as bool {
    try {
        normalize($raw);
        return true;
    } catch (e) {
        if ($e.kind != "name") {
            throw $e;
        }
    }
    return false;
}

/**
 * The key two names must not share: case and Latin diacritics folded, so
 * `FOO` cannot sit next to `Foo`, nor `Cafe` next to `Café`.
 * @param name {string} a normalized name
 * @return {string} the key
 */
export func key(name as string) as string {
    return strings.lower(strings.fold($name));
}

/**
 * The name's path, spaces as `_`: the URL path under `/wiki/` before
 * encoding, and an export file's path before its extension.
 * @param name {string} a normalized name
 * @return {string} e.g. `Deck_guide/Install`
 */
export func slug(name as string) as string {
    return strings.replace($name, " ", "_");
}

/**
 * The name's URL path, each segment percent-encoded.
 * @param name {string} a normalized name
 * @return {string} e.g. `Deck_guide/Caf%C3%A9`
 */
export func urlPath(name as string) as string {
    def out as list of string;
    for (def s in strings.split(slug($name), "/")) {
        $out[] = uri.encode($s);
    }
    return strings.join($out, "/");
}

/**
 * The name an export file's path stands for.
 * @param file {string} a path relative to the export root, e.g. `Deck_guide/Install.md`
 * @return {string} the page name
 * @throws {Error} kind "name" when the path is not a page name
 */
export func fromPath(file as string) as string {
    def dot as int init strings.lastIndexOf($file, ".");
    def slash as int init strings.lastIndexOf($file, "/");
    def stem as string init $file;
    if ($dot > $slash + 1) {
        $stem = $file[..$dot];
    }
    return normalize($stem);
}

/**
 * A page link's target, split into the page and the fragment after `#`.
 * @field name {string} the page name as written (not yet normalized)
 * @field fragment {string} what follows `#`, without it; `""` for none
 */
export def struct Target {
    name as string,
    fragment as string
};

/**
 * Whether a link URL points at a page: it has no scheme and starts with
 * neither `/`, `#` nor `?`. Every format's relative link is one.
 * @param url {string} a link node's URL
 * @return {bool} true for a page link
 */
export func isPageUrl(url as string) as bool {
    if ($url == "" or regex.matches('^[A-Za-z][A-Za-z0-9+.-]*:', $url)) {
        return false;
    }
    return not (strings.startsWith($url, "/") or strings.startsWith($url, "#") or
        strings.startsWith($url, "?"));
}

/**
 * Split a page link's URL into its name and fragment, percent-decoding the
 * name (`Deck%20guide` is `Deck guide`).
 * @param url {string} a URL `isPageUrl` accepts
 * @return {Target} the name and the fragment
 */
export func target(url as string) as Target {
    def t as Target;
    $t.name = $url;
    def hash as int init strings.indexOf($url, "#");
    if ($hash >= 0) {
        $t.name = $url[..$hash];
        $t.fragment = $url[$hash + 1..];
    }
    # Decoded only when every % starts an escape: a stray % is part of the
    # name, and refused there.
    def escapes as int init len(regex.findAll('%[0-9A-Fa-f]{2}', $t.name));
    if ($escapes > 0 and $escapes == strings.count($t.name, "%")) {
        $t.name = uri.decode($t.name);
    }
    return $t;
}
