# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1
# pragma-jennifer-capability: sql
# pragma-jennifer-capability: net

/**
 * The Prometheus export, `GET /metrics` when `[metrics] enabled = true`.
 *
 * Two kinds of numbers:
 *
 * - **What the wiki holds**, counted in the database at each scrape
 *   (`store.counts`): pages, revisions, users, proposals, open edit forms,
 *   the newest change id (a counter of every save, so `rate()` of it is the
 *   saves per second, wiki-wide), and how far each publish target is behind.
 *   Every process answers the same.
 * - **Live usage**, counted in a `kv` store of this process: requests by kind
 *   of route, page views, searches, sign-ins, the errors lore answered, and
 *   the users seen in the last 15 minutes (one key per user, expiring).
 *   Prometheus scrapes each process, so these add up across them.
 *
 * Labels hold a fixed, small set of values (a route's kind, a result, a
 * status), never a page or a user name: the series stay few, and nothing in
 * the export names a person or a page.
 * @module metrics
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use kv;
use strings;
use lists;
use maps;
use convert;
use time;
import "@deckyard/prometheus/prometheus.j" as prometheus;
import "./store.j" as store;
import "./config.j" as config;

/** How long a user counts as active after their last request, in seconds. */
export def const ACTIVE_SECONDS as int init 900;

/** The kinds of route `lore_http_requests_total` counts by. */
export def const ROUTES as list of string init [
    "page",
    "edit",
    "history",
    "search",
    "feed",
    "document",
    "proposal",
    "account",
    "admin",
    "api",
    "static",
    "health",
    "metrics",
    "other"
];

/**
 * A process's live counters.
 * @field kv {kv.Store} the counters (`c:` keys) and active users (`u:` keys)
 * @field startedAt {int} when the process started, Unix seconds
 * @field on {bool} whether metrics are enabled: a zero `Stats` (metrics off)
 *     counts nothing, so callers never check
 */
export def struct Stats {
    kv as kv.Store,
    startedAt as int,
    on as bool init false
};

/**
 * Fresh counters for this process.
 * @return {Stats} the counters
 */
export func open() as Stats {
    return Stats{kv: kv.open(), startedAt: time.unix(time.now()), on: true};
}

# key is a counter's kv key: its name and its labels, sorted, tab-separated.
func key(name as string, labels as map of string to string) as string {
    def parts as list of string init ["c:" + $name];
    for (def k in lists.sort(maps.keys($labels))) {
        $parts[] = $k + "=" + $labels[$k];
    }
    return strings.join($parts, "\t");
}

/**
 * Add one to a counter.
 * @param s {Stats} the counters
 * @param name {string} the metric, `lore_..._total`
 * @param labels {map of string to string} its labels, each from a fixed set
 */
export func count(s as Stats, name as string, labels as map of string to string) as null {
    if (not $s.on) {
        return;
    }
    kv.incr($s.kv, key($name, $labels), 1);
}

/**
 * Note a signed-in user's request, for `lore_active_users`. The name is a kv
 * key that expires; it never reaches the export.
 * @param s {Stats} the counters
 * @param user {string} the user, `""` for none
 */
export func seen(s as Stats, user as string) as null {
    if ($s.on and $user != "") {
        kv.set($s.kv, "u:" + $user, "1", ACTIVE_SECONDS);
    }
}

/**
 * The kind of route a path is, for `lore_http_requests_total`.
 * @param path {string} the request's path
 * @return {string} one of `ROUTES`
 */
export func route(path as string) as string {
    if ($path == "/") {
        return "page";
    }
    def first as string init $path[1..];
    def slash as int init strings.indexOf($first, "/");
    if ($slash >= 0) {
        $first = $first[..$slash];
    }
    match ($first) {
        when "wiki", "all", "missing", "backlinks" { return "page"; }
        when "edit", "move", "delete", "restore", "presence", "preview" { return "edit"; }
        when "history", "recent" { return "history"; }
        when "search" { return "search"; }
        when "recent.xml" { return "feed"; }
        when "pdf", "docx", "odt", "book.pdf", "book.docx", "book.odt" { return "document"; }
        when "proposals" { return "proposal"; }
        when "login", "logout", "password" { return "account"; }
        when "groups", "audit", "purge" { return "admin"; }
        when "api" { return "api"; }
        when "static" { return "static"; }
        when "healthz" { return "health"; }
        when "metrics" { return "metrics"; }
        else { return "other"; }
    }
    return "other";
}

func gauge(name as string, help as string, value as int) as prometheus.Metric {
    def m as prometheus.Metric init prometheus.gauge($name, $help);
    return prometheus.observe($m, {}, convert.toFloat($value));
}

# counters is every counter named `name` this process has, by its labels.
func counters(s as Stats, name as string, help as string) as prometheus.Metric {
    def m as prometheus.Metric init prometheus.counter($name, $help);
    def prefix as string init "c:" + $name;
    for (def k in kv.keys($s.kv, $prefix)) {
        def parts as list of string init strings.split($k, "\t");
        if ($parts[0] != $prefix) {
            continue;
        }
        def labels as map of string to string;
        for (def p in $parts[1..]) {
            def eq as int init strings.indexOf($p, "=");
            $labels[$p[..$eq]] = $p[$eq + 1..];
        }
        $m = prometheus.observe($m, $labels, convert.toFloat(convert.toInt(kv.get($s.kv, $k))));
    }
    return $m;
}

/**
 * The export, in Prometheus's text format.
 * @param st {store.Store} the store
 * @param s {Stats} this process's counters
 * @param targets {list of config.Target} the publish targets
 * @param version {string} lore's version
 * @return {string} the text
 */
export func render(
    st as store.Store,
    s as Stats,
    targets as list of config.Target,
    version as string) as string {
    def c as store.Counts init store.counts($st);
    def info as prometheus.Metric init prometheus.gauge("lore_info", "lore's version, as a label");
    $info = prometheus.observe($info, {"version": $version}, 1.0);
    def pages as prometheus.Metric init prometheus.gauge("lore_pages", "pages, by state");
    $pages = prometheus.observe($pages, {"state": "live"}, convert.toFloat($c.pages));
    $pages = prometheus.observe($pages, {"state": "deleted"}, convert.toFloat($c.deleted));
    $pages = prometheus.observe($pages, {"state": "redirect"}, convert.toFloat($c.redirects));
    def proposals as prometheus.Metric init prometheus.gauge(
        "lore_proposals",
        "proposals, by state");
    $proposals = prometheus.observe($proposals, {"state": "draft"}, convert.toFloat($c.drafts));
    $proposals = prometheus.observe($proposals, {"state": "review"}, convert.toFloat($c.reviews));
    def changes as prometheus.Metric init prometheus.counter(
        "lore_changes_total",
        "every save, move, delete and restore ever (the newest change id)");
    $changes = prometheus.observe($changes, {}, convert.toFloat($c.lastChange));
    def behind as prometheus.Metric init prometheus.gauge(
        "lore_publish_behind_changes",
        "changes a publish target has not published yet");
    for (def t in $targets) {
        def last as int init store.lastPublished($st, $t.name);
        def lag as int init $c.lastChange;
        if ($last > 0) {
            $lag = $c.lastChange - $last;
        }
        $behind = prometheus.observe($behind, {"target": $t.name}, convert.toFloat($lag));
    }
    def metrics as list of prometheus.Metric init [
        $info,
        gauge("lore_start_time_seconds", "when this process started, Unix seconds", $s.startedAt),
        $pages,
        gauge("lore_revisions", "revisions of every page", $c.revisions),
        gauge("lore_revisions_purged", "revisions whose text was purged", $c.purged),
        gauge("lore_users", "users", $c.users),
        gauge("lore_groups", "groups", $c.groups),
        gauge("lore_tokens", "API tokens", $c.tokens),
        $proposals,
        gauge("lore_editing", "edit forms open now", $c.editing),
        $changes,
        gauge(
            "lore_active_users",
            "users signed in who made a request in the last 15 minutes (this process)",
            len(kv.keys($s.kv, "u:"))),
        counters($s, "lore_http_requests_total", "requests, by kind of route (this process)"),
        counters(
            $s,
            "lore_http_errors_total",
            "error pages lore answered, by status (this process)"),
        counters($s, "lore_page_views_total", "pages shown (this process)"),
        counters($s, "lore_searches_total", "searches, browser and API (this process)"),
        counters($s, "lore_sign_ins_total", "sign-ins, by result (this process)")
    ];
    if (len($targets) > 0) {
        $metrics[] = $behind;
    }
    return prometheus.render($metrics);
}
