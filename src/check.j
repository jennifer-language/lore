# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0
# pragma-jennifer-capability: sql

/**
 * `lore check`: what can be wrong with a wiki, found and named.
 *
 * - errors: the schema is not current; a revision's text does not match its
 *   checksum; a page row and its revisions disagree; a site's own template
 *   is malformed or prints a value without `| html`.
 * - warnings: page links whose target is no page name; a redirect to a page
 *   that does not exist.
 * - notes: how many pages are linked to but missing.
 *
 * And `settings`: the merged configuration, each value with where it came
 * from, secrets hidden.
 * @module check
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use fs;
use path;
use strings;
use lists;
use maps;
use regex;
import "doctree.j" as doctree;
import "./config.j" as config;
import "./markup.j" as markup;
import "./links.j" as links;
import "./store.j" as store;
import "./view.j" as view;

/**
 * One thing found.
 * @field level {string} `error`, `warning` or `note`
 * @field what {string} one sentence
 */
export def struct Finding {
    level as string,
    what as string
};

func error(what as string) as Finding {
    return Finding{level: "error", what: $what};
}

func warning(what as string) as Finding {
    return Finding{level: "warning", what: $what};
}

/**
 * The schema: migrations pending, or applied by a newer lore.
 * @param st {store.Store} the store
 * @return {list of Finding} the findings
 */
export func schema(st as store.Store) as list of Finding {
    def out as list of Finding;
    def s as store.Status init store.status($st);
    if (len($s.pending) > 0) {
        $out[] = error(
            "the schema is not current: " + strings.join($s.pending, ", ") +
                " pending (lore serve --migrate)");
    }
    if (len($s.unknown) > 0) {
        $out[] = error("the database was migrated by a newer lore: " +
            strings.join($s.unknown, ", "));
    }
    return $out;
}

/**
 * The revisions: each text against its checksum.
 * @param st {store.Store} the store
 * @return {list of Finding} the findings
 */
export func checksums(st as store.Store) as list of Finding {
    def out as list of Finding;
    for (def r in store.badChecksums($st)) {
        $out[] = error($r + " does not match its checksum: its text was changed outside lore");
    }
    return $out;
}

/**
 * The pages: each row's revision is its newest, a redirect points at a page,
 * and the links of the current text.
 * @param st {store.Store} the store
 * @return {list of Finding} the findings
 */
export func pages(st as store.Store) as list of Finding {
    def out as list of Finding;
    def live as map of string to bool;
    def all as list of store.Page init store.pages($st);
    for (def p in $all) {
        if (not $p.deleted) {
            $live[$p.name] = true;
        }
    }
    def missing as map of string to bool;
    for (def p in $all) {
        def newest as int init store.newestRevision($st, $p.name);
        if ($newest != $p.rev) {
            $out[] = error(
                $p.name + " is at revision {$p.rev}, but its newest revision is {$newest}");
            continue;
        }
        if ($p.redirectTo != "") {
            if (not maps.has($live, $p.redirectTo)) {
                $out[] = warning(
                    $p.name + " redirects to " + $p.redirectTo + ", which does not exist");
            }
            continue;
        }
        if ($p.deleted) {
            continue;
        }
        def r as store.Revision init store.revision($st, $p.name, $p.rev);
        def tree as doctree.Node init markup.parsePage($r.format, $r.body, $r.page);
        for (def bad in links.badTargets($tree)) {
            $out[] = warning($p.name + " links to \"" + $bad + "\", which is no page name");
        }
        for (def t in links.targets($tree)) {
            if (not maps.has($live, $t)) {
                $missing[$t] = true;
            }
        }
    }
    if (len($missing) > 0) {
        $out[] = Finding{
            level: "note",
            what: count(len($missing), "page is", "pages are") +
                " linked to but missing (see /missing)"
        };
    }
    return $out;
}

/**
 * A site's own templates (`templates_dir`): each loads, and prints every
 * value through `| html` (`.bodyHtml` and `.previewHtml` aside).
 * @param shipped {string} lore's `templates/`
 * @param override {string} `templates_dir`, `""` for none
 * @return {list of Finding} the findings
 */
export func templates(shipped as string, override as string) as list of Finding {
    def out as list of Finding;
    if ($override == "") {
        return $out;
    }
    if (not fs.isDir($override)) {
        $out[] = error("templates_dir " + $override + " is not a folder");
        return $out;
    }
    for (def name in lists.sort(fs.list($override))) {
        if (not strings.endsWith($name, ".tmpl")) {
            continue;
        }
        def page as string init strings.trimSuffix($name, ".tmpl");
        if ($page != "layout" and not lists.contains(view.PAGES, $page)) {
            $out[] = warning("templates_dir has " + $name + ", which lore does not use");
            continue;
        }
        for (def bare in view.unescaped(fs.readString(path.join($override, $name)))) {
            $out[] = error($name + " prints " + $bare + " without | html");
        }
    }
    try {
        view.load($shipped, $override);
    } catch (e) {
        if ($e.kind != "tengine") {
            throw $e;
        }
        $out[] = error("a template in templates_dir does not load: " + $e.message);
    }
    return $out;
}

# The settings whose value is never printed.
def const SECRETS as list of string init ["LORE_DATABASE", "LORE_OIDC_CLIENT_SECRET"];

/**
 * The merged configuration, one `name = value  (source)` line each, secrets
 * shown only as set or not.
 * @param c {config.Config} the configuration
 * @return {list of string} the lines, by name
 */
export func settings(c as config.Config) as list of string {
    def out as list of string;
    for (def name in lists.sort(maps.keys($c.values))) {
        def value as string init $c.values[$name];
        if (lists.contains(SECRETS, $name) and $value != "") {
            $value = "(set, not shown)";
        } elseif (regex.matches('://[^/@]*:[^/@]*@', $value)) {
            $value = regex.replace('(://[^/@:]*):[^/@]*@', $value, "$1:***@");
        }
        $out[] = $name + " = " + $value + "  (" + $c.sources[$name] + ")";
    }
    return $out;
}

/**
 * A number with its noun: `1 error`, `2 errors`.
 * @param n {int} the number
 * @param one {string} the noun for one
 * @param many {string} the noun for more, or none
 * @return {string} e.g. `3 pages are`
 */
export func count(n as int, one as string, many as string) as string {
    if ($n == 1) {
        return "1 " + $one;
    }
    return "{$n} " + $many;
}
