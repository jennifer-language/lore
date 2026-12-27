# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0
# pragma-jennifer-capability: sql

/**
 * The per-process caches, in one in-process `kv.Store` rather than globals:
 * `web` runs handlers concurrently on workers, where assigning a global
 * throws, and a module holds no mutable state.
 *
 * One task, the cache task, polls `changes` for ids above the last it has
 * seen and is the only writer of what pages exist; handlers read it, and
 * cache the pages they render. A rendered page is keyed by its revision and
 * by the last change id, so every change retires every rendered page (a new
 * page turns other pages' "missing" links into links), and a render that
 * finishes after a change is stored under a key no one reads again.
 *
 * After a save the handler wakes the cache task (`seen`) and waits until the
 * task has applied the save, so the editor's next page already shows it.
 *
 * The cache task also keeps the search index (`search.j`, its own keys) and
 * the backlinks: `l:NAME` the pages a page links to, `back:NAME` the pages
 * linking to it, one per line.
 * @module cache
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use kv;
use time;
use convert;
use channel;
import "log.j" as log;
import "./store.j" as store;
import "./markup.j" as markup;
import "./search.j" as search;
use strings;
use lists;

/** How long a rendered page stays cached, in seconds. */
export def const RENDER_TTL as int init 600;

/** How often the cache task polls `changes`, in milliseconds. */
export def const POLL_MS as int init 2000;

/**
 * The caches: a shared handle, so copies and spawned tasks see one store.
 * @field kv {kv.Store} `p:NAME` -> the current revision of each live page,
 *     `last` -> the last change id seen, `html:NAME@REV#LAST` -> a rendered
 *     body
 * @field wake {channel of int} wakes the cache task before its next poll is
 *     due
 */
export def struct Cache {
    kv as kv.Store,
    wake as channel of int
};

/** How long a save waits for the cache task, in milliseconds. */
export def const SEEN_MS as int init 3000;

/**
 * A fresh, empty cache.
 * @return {Cache} the cache
 */
export func open() as Cache {
    return Cache{kv: kv.open(), wake: channel.make(64)};
}

/**
 * Fill the cache from the database: every live page, and the last change id.
 * @param c {Cache} the cache
 * @param st {store.Store} the store
 */
export func fill(c as Cache, st as store.Store) as null {
    def last as int init store.lastChange($st);
    for (def p in store.pages($st)) {
        refresh($c, $st, $p.name);
    }
    kv.set($c.kv, "last", "{$last}", 0);
}

# refresh brings everything the cache knows of one page up to date: whether
# it exists, its search terms, its links both ways.
func refresh(c as Cache, st as store.Store, name as string) as null {
    def live as bool;
    def p as store.Page;
    if (store.hasPage($st, $name)) {
        $p = store.page($st, $name);
        $live = not $p.deleted;
    }
    if (not $live) {
        kv.delete($c.kv, "p:" + $name);
        kv.delete($c.kv, "f:" + $name);
        search.drop($c.kv, $name);
        setLinks($c, $name, []);
        return;
    }
    kv.set($c.kv, "p:" + $name, "{$p.rev}", 0);
    # A file page: its name is a file `![...](...)` may embed.
    if (store.isFile($st, $name)) {
        kv.set($c.kv, "f:" + $name, "1", 0);
    } else {
        kv.delete($c.kv, "f:" + $name);
    }
    if ($p.redirectTo != "") {
        search.drop($c.kv, $name);
        setLinks($c, $name, []);
        return;
    }
    def r as store.Revision init store.revision($st, $name, $p.rev);
    search.put(
        $c.kv,
        $name,
        $p.title,
        search.plainText(markup.parsePage($r.format, $r.body, $name)));
    setLinks($c, $name, store.linksFrom($st, $name));
}

func lines(c as Cache, key as string) as list of string {
    def v as string init kv.get($c.kv, $key);
    if ($v == "") {
        return [];
    }
    return strings.split($v, "\n");
}

func setLines(c as Cache, key as string, items as list of string) as null {
    if (len($items) == 0) {
        kv.delete($c.kv, $key);
    } else {
        kv.set($c.kv, $key, strings.join(lists.sort(lists.unique($items)), "\n"), 0);
    }
}

func without(items as list of string, gone as string) as list of string {
    def out as list of string;
    for (def i in $items) {
        if ($i != $gone) {
            $out[] = $i;
        }
    }
    return $out;
}

# setLinks records what `name` links to now, and moves it in the backlinks of
# the pages it stopped or started linking to.
func setLinks(c as Cache, name as string, targets as list of string) as null {
    def before as list of string init lines($c, "l:" + $name);
    for (def t in $before) {
        if (not lists.contains($targets, $t)) {
            setLines($c, "back:" + $t, without(lines($c, "back:" + $t), $name));
        }
    }
    for (def t in $targets) {
        if (not lists.contains($before, $t)) {
            def back as list of string init lines($c, "back:" + $t);
            $back[] = $name;
            setLines($c, "back:" + $t, $back);
        }
    }
    setLines($c, "l:" + $name, $targets);
}

/**
 * The pages that link to a page, by name.
 * @param c {Cache} the cache
 * @param name {string} the page
 * @return {list of string} the linking pages
 */
export func backlinks(c as Cache, name as string) as list of string {
    return lines($c, "back:" + $name);
}

/**
 * Search the pages.
 * @param c {Cache} the cache
 * @param query {string} what the reader typed
 * @return {list of search.Hit} the results
 */
export func find(c as Cache, query as string) as list of search.Hit {
    return search.find($c.kv, $query);
}

/**
 * The last change id the cache has seen.
 * @param c {Cache} the cache
 * @return {int} the id, 0 before any
 */
export func last(c as Cache) as int {
    def v as string init kv.get($c.kv, "last");
    if ($v == "") {
        return 0;
    }
    return convert.toInt($v);
}

/**
 * Whether a page exists (and is not deleted).
 * @param c {Cache} the cache
 * @param name {string} a normalized name
 * @return {bool} true when it does
 */
export func exists(c as Cache, name as string) as bool {
    return kv.has($c.kv, "p:" + $name);
}

/**
 * Whether a page is a live file page.
 * @param c {Cache} the cache
 * @param name {string} a normalized name
 * @return {bool} true when it is
 */
export func isFile(c as Cache, name as string) as bool {
    return kv.has($c.kv, "f:" + $name);
}

/**
 * Which of `names` are live file pages: the map `links.resolveFiles` takes.
 * @param c {Cache} the cache
 * @param names {list of string} normalized names
 * @return {map of string to bool} the ones that are
 */
export func files(c as Cache, names as list of string) as map of string to bool {
    def out as map of string to bool;
    for (def n in $names) {
        if (kv.has($c.kv, "f:" + $n)) {
            $out[$n] = true;
        }
    }
    return $out;
}

/**
 * Which of `names` exist: the map `links.resolve` takes.
 * @param c {Cache} the cache
 * @param names {list of string} normalized names
 * @return {map of string to bool} the ones that exist
 */
export func existing(c as Cache, names as list of string) as map of string to bool {
    def out as map of string to bool;
    for (def n in $names) {
        if (exists($c, $n)) {
            $out[$n] = true;
        }
    }
    return $out;
}

/**
 * The names of the live pages, sorted.
 * @param c {Cache} the cache
 * @return {list of string} the names
 */
export func names(c as Cache) as list of string {
    def out as list of string;
    for (def k in kv.keys($c.kv, "p:")) {
        $out[] = $k[2..];
    }
    return $out;
}

func renderKey(c as Cache, name as string, rev as int) as string {
    return "html:" + $name + "@{$rev}#" + kv.get($c.kv, "last");
}

/**
 * A page's rendered body, if it is cached for the current state.
 * @param c {Cache} the cache
 * @param name {string} the page
 * @param rev {int} the revision
 * @return {string} the HTML, `""` when not cached
 */
export func rendered(c as Cache, name as string, rev as int) as string {
    return kv.get($c.kv, renderKey($c, $name, $rev));
}

/**
 * Cache a page's rendered body.
 * @param c {Cache} the cache
 * @param name {string} the page
 * @param rev {int} the revision
 * @param html {string} the rendered body
 */
export func keep(c as Cache, name as string, rev as int, html as string) as null {
    kv.set($c.kv, renderKey($c, $name, $rev), $html, RENDER_TTL);
}

/**
 * Apply the changes after the last one seen: the pages they touched exist (or,
 * deleted or moved away, no longer do) at their new revision. A redirect page
 * exists: a link to it is not missing.
 * @param c {Cache} the cache
 * @param st {store.Store} the store
 * @return {int} how many changes were applied
 */
export func poll(c as Cache, st as store.Store) as int {
    def changes as list of store.Change init store.changesSince($st, last($c), 1000);
    for (def ch in $changes) {
        # A page moved away (or under a name that differs only in case) has
        # no row any more; refresh forgets it.
        refresh($c, $st, $ch.page);
        kv.set($c.kv, "last", "{$ch.id}", 0);
    }
    return len($changes);
}

/**
 * The cache task's loop: poll every `POLL_MS`, or at once when woken, for ever. A failed poll (the
 * database gone for a moment) is logged and retried.
 * @param c {Cache} the cache
 * @param st {store.Store} the store
 * @param logger {log.Logger} where failures go
 */
export func run(c as Cache, st as store.Store, logger as log.Logger) as null {
    while (true) {
        try {
            channel.recvTimeout($c.wake, POLL_MS);
        } catch (e) {
            if ($e.kind != "timeout") {
                throw $e;
            }
        }
        try {
            def n as int init poll($c, $st);
            if ($n > 0) {
                def seen as int init last($c);
                log.debug($logger, "cache", {"changes": "{$n}", "last": "{$seen}"});
            }
        } catch (e) {
            if ($e.kind == "cancelled") {
                throw $e;
            }
            log.warn($logger, "cache poll failed", {"error": $e.message});
        }
    }
}

/**
 * Wake the cache task and wait until it has applied change `id`, at most
 * `SEEN_MS`: what a save handler calls before it redirects.
 * @param c {Cache} the cache
 * @param id {int} the save's change id
 * @return {bool} true when the cache has it, false after the wait
 */
export func seen(c as Cache, id as int) as bool {
    channel.send($c.wake, $id);
    def waited as int init 0;
    while (last($c) < $id) {
        if ($waited >= SEEN_MS) {
            return false;
        }
        time.sleep(time.fromMilliseconds(10));
        $waited = $waited + 10;
    }
    return true;
}
