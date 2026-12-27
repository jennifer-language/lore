# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1
# pragma-jennifer-capability: net
# pragma-jennifer-capability: sql
# pragma-jennifer-capability: exec

/**
 * The JSON API under `/api/v1`, on the bundled `webapi` module: everything
 * the browser can do, and the administration it cannot. Every write goes
 * through `src/ops.j`, the browser's operations, so the API allows nothing
 * the browser refuses.
 *
 * - Authentication is an API token in `Authorization: Bearer`, never a
 *   cookie: a request that carries lore's session cookie and no token is
 *   refused, so no page can make a browser call the API. In `sso` mode the
 *   proxy's identity headers are refused here too (the proxy must let
 *   `/api/` through without forward-auth).
 * - A token acts as its user, narrowed by its scope and its prefix
 *   (`ops.held`). In `sso` mode its user has the groups of their last
 *   browser request, none after `sso.groups_max_age`.
 * - The revision is the ETag: `GET` sends `ETag: "<rev>"`; a write sends
 *   `If-Match: "<rev>"` (missing: 428; stale: 412), a create
 *   `If-None-Match: *`.
 * - A page name may hold `/`, so it is the path's last part (`/pages/NAME`,
 *   `/history/NAME`, `/move/NAME`): `web` decodes `%2F` before routing.
 * @module api
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use strings;
use lists;
use json;
use regex;
use convert;
use time;
use fs;
use path;
use os;
use httpd;
use archive;
use hash;
use encoding;
import "web.j" as web;
import "webapi.j" as webapi;
import "kvstore.j" as kvstore;
import "ratelimit.j" as ratelimit;
import "log.j" as log;
import "doctree.j" as doctree;
import "./names.j" as names;
import "./markup.j" as markup;
import "./links.j" as links;
import "./store.j" as store;
import "./cache.j" as cache;
import "./auth.j" as auth;
import "./perm.j" as perm;
import "./ops.j" as ops;
import "./sso.j" as sso;
import "./config.j" as config;
import "./metrics.j" as metrics;
import "./export.j" as ex;
import "./books.j" as books;
import "./publish.j" as publish;

/** Where the API is mounted. */
export def const BASE as string init "/api/v1";

/**
 * What the API handlers need, built once at start.
 * @field st {store.Store} the database
 * @field cache {cache.Cache} the caches (search, backlinks, what exists)
 * @field auth {auth.Auth} sessions, for the session cookie the API refuses
 * @field limits {kvstore.Store} the rate limits' counters
 * @field sso {sso.Settings} `sso` mode's settings
 * @field ssoMaxAge {int} `sso.groups_max_age`, in seconds
 * @field publicRead {bool} whether reading needs no token
 * @field defaultFormat {string} a new page's format
 * @field frontPage {string} the front page
 * @field baseUrl {string} `base_url`
 * @field look {books.Look} how documents look
 * @field publisher {publish.Publisher} what a publish needs
 * @field targets {list of config.Target} the `[[publish]]` targets
 * @field logger {log.Logger} the log
 * @field cookie {string} the browser's session cookie's name
 * @field mode {string} `static` or `sso`
 * @field openapi {string} `static/openapi.json`, this API's description
 */
export def struct Ctx {
    st as store.Store,
    cache as cache.Cache,
    auth as auth.Auth,
    limits as kvstore.Store,
    sso as sso.Settings,
    ssoMaxAge as int,
    publicRead as bool,
    defaultFormat as string,
    frontPage as string,
    baseUrl as string,
    look as books.Look,
    publisher as publish.Publisher,
    targets as list of config.Target,
    logger as log.Logger,
    cookie as string,
    mode as string,
    openapi as string,
    stats as metrics.Stats,
    maxFileBytes as int init 10485760,
    stripMetadata as bool init true
};

/**
 * A token's SHA-256, what lore stores and looks it up by.
 * @param token {string} the token
 * @return {string} the hash, hex
 */
export func tokenSha(token as string) as string {
    return encoding.toText("hex", hash.compute("sha256", encoding.encode("utf-8", $token)));
}

# --- callers ------------------------------------------------------------------------

/**
 * Who a token is: its user, their groups, narrowed by the token.
 * @field ok {bool} whether the token is valid (known, not expired, its user
 *     there)
 * @field token {store.Token} the token
 * @field who {ops.Who} the user as `ops` sees them
 */
export def struct Caller {
    ok as bool,
    token as store.Token,
    who as ops.Who
};

/**
 * Who sent a token.
 * @param c {Ctx} the context
 * @param token {string} the bearer token, `""` for none
 * @return {Caller} the caller; `ok` false for no, an unknown, an expired
 *     token, or one whose user is gone
 */
export func caller(c as Ctx, token as string) as Caller {
    def out as Caller;
    if ($token == "") {
        return $out;
    }
    def t as store.Token init store.tokenBySha($c.st, tokenSha($token));
    if ($t.name == "" or ($t.expiresAt != "" and $t.expiresAt < store.now()) or
        not store.hasUser($c.st, $t.user)) {
        return $out;
    }
    $out.ok = true;
    $out.token = $t;
    $out.who = ops.Who{
        user: $t.user,
        groups: perm.withSelf(groupsOf($c, $t.user), $t.user),
        via: "token " + $t.name,
        scope: $t.scope,
        prefix: $t.prefix
    };
    return $out;
}

# groupsOf is a token's user's groups: lore's in static mode; in sso mode
# those of their last browser request, none when that is older than
# sso.groups_max_age.
func groupsOf(c as Ctx, user as string) as list of string {
    if ($c.mode != "sso" and $c.mode != "oidc") {
        return store.userGroups($c.st, $user);
    }
    def seen as list of string init store.ssoGroups($c.st, $user);
    if (len($seen) == 0) {
        return [];
    }
    def at as string init $seen[len($seen) - 1];
    def cutoff as time.Time init time.add(time.utc(), time.fromSeconds(-$c.ssoMaxAge));
    if ($at < regex.replace('\.[0-9]+Z$', time.iso($cutoff), "Z")) {
        return [];
    }
    return $seen[..len($seen) - 1];
}

# identity is the webapi authenticator: a token's scopes as webapi checks
# them per route (the per-page checks are ops').
func identity(c as Ctx, token as string) as webapi.Identity {
    def k as Caller init caller($c, $token);
    if (not $k.ok) {
        def none as webapi.Identity;
        return $none;
    }
    def scopes as list of string init auth.scopePerms($k.token.scope);
    $scopes[] = "read";
    return webapi.Identity{
        ok: true,
        subject: "token:" + $k.token.name,
        display: $k.token.user,
        scopes: $scopes
    };
}

# me is the caller of a request: what the guard already checked.
func me(c as Ctx, ctx as web.Context) as Caller {
    return caller($c, web.bearerToken($ctx));
}

# --- answers ------------------------------------------------------------------------

func send(ctx as web.Context, status as int, v as json.Value) as null {
    webapi.sendJson($ctx, $status, $v);
}

# failed answers an error from ops or the store with its status; it rethrows
# what is not the client's.
func failed(ctx as web.Context, e as Error) as null {
    match ($e.kind) {
        when "forbidden" { webapi.fail($ctx, 403, $e.message); }
        when "notfound" { webapi.fail($ctx, 404, $e.message); }
        when "conflict" { webapi.fail($ctx, 409, $e.message); }
        when "value", "name", "config", "publish", "dotenv" { webapi.fail($ctx, 422, $e.message); }
        else { throw $e; }
    }
}

# body is the request's JSON object; `{}` for none.
func body(ctx as web.Context) as json.Value {
    if (len(web.body($ctx)) == 0) {
        return json.map();
    }
    return web.bodyJson($ctx);
}

func str(v as json.Value, key as string) as string {
    if (not json.has($v, "/" + $key) or json.typeOf($v, "/" + $key) != "string") {
        return "";
    }
    return json.asString($v, "/" + $key);
}

# pageName reads `*name`: a page name, written any way the name rules accept.
func pageName(ctx as web.Context) as string {
    def raw as string init web.param($ctx, "name");
    if (not names.isValid($raw)) {
        webapi.fail($ctx, 422, "\"" + $raw + "\" is no page name");
        return "";
    }
    return names.normalize($raw);
}

# ifMatch reads `If-Match: "N"`: the base revision of a write. A missing one
# is answered 428 (-1); `If-None-Match: *` is a create (0).
func ifMatch(ctx as web.Context) as int {
    if (web.header($ctx, "If-None-Match") == "*") {
        return 0;
    }
    def m as string init strings.trimSet(strings.trim(web.header($ctx, "If-Match")), "\"W/");
    if (not regex.matches('^[0-9]{1,10}$', $m)) {
        webapi.fail($ctx, 428, "send If-Match: \"<rev>\" (or If-None-Match: * to create)");
        return -1;
    }
    return convert.toInt($m);
}

# stale answers a write on a base that is not the current revision.
func stale(c as Ctx, ctx as web.Context, name as string) as null {
    def env as json.Value init json.map({"error": "precondition failed: the page changed"});
    if (store.hasPage($c.st, $name)) {
        $env = json.set($env, "/currentRev", json.scalar(store.page($c.st, $name).rev));
    }
    send($ctx, 412, $env);
}

func stringList(xs as list of string) as json.Value {
    def out as list of json.Value;
    for (def x in $xs) {
        $out[] = json.scalar($x);
    }
    return json.list($out);
}

# --- pages --------------------------------------------------------------------------

func listPages(c as Ctx, ctx as web.Context) as null {
    def prefix as string init web.query($ctx, "prefix");
    def all as list of json.Value;
    for (def p in store.pages($c.st)) {
        if ($p.deleted or not strings.startsWith($p.name, $prefix)) {
            continue;
        }
        def row as json.Value init json.map({
            "name": $p.name,
            "title": $p.title,
            "updatedAt": $p.updatedAt
        });
        $row = json.set($row, "/rev", json.scalar($p.rev));
        if ($p.redirectTo != "") {
            $row = json.set($row, "/redirectTo", json.scalar($p.redirectTo));
        }
        $all[] = $row;
    }
    def win as webapi.Page init webapi.page($ctx, 100, 1000);
    def end as int init $win.offset + $win.limit;
    if ($end > len($all)) {
        $end = len($all);
    }
    def items as list of json.Value;
    if ($win.offset < len($all)) {
        $items = $all[$win.offset..$end];
    }
    webapi.sendPage($ctx, json.list($items), $win, len($all));
}

func getPage(c as Ctx, ctx as web.Context) as null {
    def name as string init pageName($ctx);
    if ($name == "") {
        return;
    }
    if (not store.hasPage($c.st, $name) or store.page($c.st, $name).deleted) {
        webapi.notFound($ctx, "no page " + $name);
        return;
    }
    def p as store.Page init store.page($c.st, $name);
    def rev as int init $p.rev;
    def asked as string init web.query($ctx, "rev");
    if ($asked != "") {
        if (not regex.matches('^[1-9][0-9]{0,9}$', $asked) or convert.toInt($asked) > $p.rev) {
            webapi.notFound($ctx, $name + " has revisions 1 to {$p.rev}");
            return;
        }
        $rev = convert.toInt($asked);
    }
    def r as store.Revision init store.revision($c.st, $name, $rev);
    def format as string init web.query($ctx, "format");
    if (lists.contains(books.FORMATS, $format)) {
        document($c, $ctx, $p, $r, $format);
        return;
    }
    def tree as doctree.Node init markup.parsePage($r.format, $r.body, $name);
    def out as json.Value init json.map({
        "name": $name,
        "title": markup.title($tree, $name),
        "format": $r.format,
        "createdAt": $r.createdAt,
        "comment": $r.comment
    });
    $out = json.set($out, "/rev", json.scalar($rev));
    $out = json.set($out, "/currentRev", json.scalar($p.rev));
    $out = json.set($out, "/links", stringList(links.targets($tree)));
    if ($r.purged) {
        $out = json.set($out, "/purged", json.scalar(true));
    }
    if ($p.redirectTo != "") {
        $out = json.set($out, "/redirectTo", json.scalar($p.redirectTo));
    }
    # Names go to token holders only, as in the browser to signed-in readers.
    if (me($c, $ctx).ok) {
        $out = json.set($out, "/author", json.scalar($r.author));
        $out = json.set($out, "/via", json.scalar($r.via));
    }
    if ($format == "html") {
        def existing as map of string to bool init cache.existing($c.cache, links.targets($tree));
        $out = json.set(
            $out,
            "/html",
            json.scalar(markup.toHtml(links.resolve($tree, $existing, "/wiki/", ""))));
    } else {
        $out = json.set($out, "/body", json.scalar($r.body));
    }
    web.setHeader($ctx, "ETag", "\"{$p.rev}\"");
    send($ctx, 200, $out);
}

# document answers a page as PDF, DOCX or ODT.
func document(
    c as Ctx,
    ctx as web.Context,
    p as store.Page,
    r as store.Revision,
    format as string) as null {
    def page as ex.Page init ex.Page{
        name: $p.name,
        title: $p.title,
        rev: $r.rev,
        format: $r.format,
        body: $r.body,
        savedAt: $r.createdAt,
        editor: $r.author,
        authors: [],
        file: store.file($c.st, $p.name, $r.rev)
    };
    def look as books.Look init $c.look;
    $look.title = $p.title;
    $look.date = $r.createdAt;
    def tree as doctree.Node init books.pageTree($page, $c.baseUrl);
    $look.images = books.fileImages($c.st, $tree);
    def file as bytes init books.render($tree, $look, $format);
    sendFile($ctx, $file, $format, names.slug($p.name));
}

func sendFile(ctx as web.Context, file as bytes, format as string, stem as string) as null {
    def types as map of string to string init {
        "pdf": "application/pdf",
        "docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "odt": "application/vnd.oasis.opendocument.text",
        "zip": "application/zip"
    };
    def leaf as list of string init strings.split($stem, "/");
    web.setHeader($ctx, "Content-Type", $types[$format]);
    web.setHeader(
        $ctx,
        "Content-Disposition",
        "attachment; filename=\"" + regex.replace('[^A-Za-z0-9._-]', $leaf[len($leaf) - 1], "_") +
            "." + $format + "\"");
    httpd.respond($ctx.req, 200, $file);
}

func putPage(c as Ctx, ctx as web.Context) as null {
    def name as string init pageName($ctx);
    if ($name == "") {
        return;
    }
    def base as int init ifMatch($ctx);
    if ($base < 0) {
        return;
    }
    def exists as bool init store.hasPage($c.st, $name);
    if ($base == 0 and $exists and not store.page($c.st, $name).deleted) {
        stale($c, $ctx, $name);
        return;
    }
    if ($base == 0 and $exists) {
        # A deleted page is written over its deleting revision.
        $base = store.page($c.st, $name).rev;
    }
    def b as json.Value init body($ctx);
    def text as string init str($b, "body");
    def format as string init str($b, "format");
    if ($format == "") {
        $format = $c.defaultFormat;
        if ($exists and store.page($c.st, $name).rev > 0) {
            $format = store.revision($c.st, $name, store.page($c.st, $name).rev).format;
        }
    }
    if (not markup.isFormat($format) or strings.trim($text) == "") {
        webapi.fail($ctx, 422, 'send {body, format?, comment?}: a text, and markdown, myst or rst');
        return;
    }
    def saved as store.Saved;
    try {
        $saved = ops.save(
            $c.st,
            me($c, $ctx).who,
            $name,
            $format,
            $text,
            str($b, "comment"),
            $base);
    } catch (e) {
        if ($e.kind == "conflict") {
            stale($c, $ctx, $name);
            return;
        }
        failed($ctx, $e);
        return;
    }
    cache.seen($c.cache, $saved.changeId);
    web.setHeader($ctx, "ETag", "\"{$saved.rev}\"");
    def status as int init 200;
    if ($saved.rev == 1) {
        $status = 201;
    }
    send($ctx, $status, saved($name, $saved));
}

# getFile is GET /files/NAME[?rev=N]: a file page's bytes, typed.
func getFile(c as Ctx, ctx as web.Context) as null {
    def name as string init pageName($ctx);
    if ($name == "") {
        return;
    }
    def rev as int init 0;
    if (regex.matches('^[1-9][0-9]{0,9}$', web.query($ctx, "rev"))) {
        $rev = convert.toInt(web.query($ctx, "rev"));
    }
    def f as store.File init store.file($c.st, $name, $rev);
    if ($f.rev == 0) {
        webapi.notFound($ctx, "no file " + $name);
        return;
    }
    web.setHeader($ctx, "Content-Type", $f.contentType);
    web.setHeader($ctx, "X-Content-Type-Options", "nosniff");
    web.setHeader($ctx, "Content-Disposition", "attachment");
    web.setHeader($ctx, "ETag", "\"" + $f.sha256 + "\"");
    httpd.respond($ctx.req, 200, $f.data);
}

# putFile is PUT /files/NAME: the request's body is the file (If-Match:
# "<rev>" for a new version, If-None-Match: * for a new file);
# `?comment=` the revision's comment.
func putFile(c as Ctx, ctx as web.Context) as null {
    def name as string init pageName($ctx);
    if ($name == "") {
        return;
    }
    def base as int init ifMatch($ctx);
    if ($base < 0) {
        return;
    }
    if ($base == 0 and store.hasPage($c.st, $name) and not store.page($c.st, $name).deleted) {
        stale($c, $ctx, $name);
        return;
    }
    def s as store.Saved;
    try {
        $s = ops.upload(
            $c.st,
            me($c, $ctx).who,
            $name,
            web.body($ctx),
            web.query($ctx, "comment"),
            $base,
            $c.maxFileBytes,
            $c.stripMetadata);
    } catch (e) {
        if ($e.kind == "conflict" and store.hasPage($c.st, $name) and
            store.page($c.st, $name).rev != $base) {
            stale($c, $ctx, $name);
            return;
        }
        failed($ctx, $e);
        return;
    }
    cache.seen($c.cache, $s.changeId);
    web.setHeader($ctx, "ETag", "\"{$s.rev}\"");
    def status as int init 200;
    if ($base == 0) {
        $status = 201;
    }
    send($ctx, $status, saved($name, $s));
}

func saved(name as string, s as store.Saved) as json.Value {
    def out as json.Value init json.map({"name": $name});
    $out = json.set($out, "/rev", json.scalar($s.rev));
    return json.set($out, "/change", json.scalar($s.changeId));
}

# changePage runs one of the edits that take If-Match: a delete, a move, a
# restore.
func changePage(c as Ctx, ctx as web.Context, what as string) as null {
    def name as string init pageName($ctx);
    if ($name == "") {
        return;
    }
    def base as int init ifMatch($ctx);
    if ($base <= 0) {
        if ($base == 0) {
            webapi.fail($ctx, 428, "send If-Match: \"<rev>\"");
        }
        return;
    }
    def b as json.Value init body($ctx);
    def who as ops.Who init me($c, $ctx).who;
    def s as store.Saved;
    def result as string init $name;
    def m as ops.Moved;
    try {
        match ($what) {
            when "delete" { $s = ops.remove($c.st, $who, $name, str($b, "comment"), $base); }
            when "move" {
                $m = ops.moveWith(
                    $c.st,
                    $who,
                    $name,
                    str($b, "to"),
                    str($b, "comment"),
                    $base,
                    ops.MoveOptions{
                        subpages: flag($b, "subpages"),
                        rewriteLinks: flag($b, "rewriteLinks")
                    });
                $s = $m.saved;
                $result = names.normalize(str($b, "to"));
            }
            else {
                if (not json.has($b, "/rev") or json.typeOf($b, "/rev") != "int") {
                    webapi.fail($ctx, 422, 'send {rev}: the revision to restore');
                    return;
                }
                $s = ops.restore($c.st, $who, $name, json.asInt($b, "/rev"), $base);
            }
        }
    } catch (e) {
        if ($e.kind == "conflict" and store.hasPage($c.st, $name) and
            store.page($c.st, $name).rev != $base) {
            stale($c, $ctx, $name);
            return;
        }
        failed($ctx, $e);
        return;
    }
    cache.seen($c.cache, $s.changeId);
    def out as json.Value init saved($result, $s);
    if ($what == "move") {
        $out = json.set($out, "/moved", stringList($m.moved));
        $out = json.set($out, "/rewritten", stringList($m.rewritten));
        $out = json.set($out, "/skipped", stringList($m.skipped));
    }
    send($ctx, 200, $out);
}

# flag reads a boolean member, false when it is missing or not one.
func flag(v as json.Value, key as string) as bool {
    return json.has($v, "/" + $key) and json.typeOf($v, "/" + $key) == "bool" and
        json.asBool($v, "/" + $key);
}

func history(c as Ctx, ctx as web.Context) as null {
    def name as string init pageName($ctx);
    if ($name == "") {
        return;
    }
    if (not store.hasPage($c.st, $name)) {
        webapi.notFound($ctx, "no page " + $name);
        return;
    }
    def names as bool init me($c, $ctx).ok;
    def lines as list of store.HistoryLine init store.history($c.st, $name);
    def win as webapi.Page init webapi.page($ctx, 50, 500);
    def items as list of json.Value;
    for (def i in $win.offset..$win.offset + $win.limit) {
        if ($i >= len($lines)) {
            break;
        }
        def l as store.HistoryLine init $lines[$i];
        def row as json.Value init json.map({
            "createdAt": $l.createdAt,
            "comment": $l.comment,
            "format": $l.format
        });
        $row = json.set($row, "/rev", json.scalar($l.rev));
        $row = json.set($row, "/size", json.scalar($l.size));
        if ($l.purged) {
            $row = json.set($row, "/purged", json.scalar(true));
        }
        if ($names) {
            $row = json.set($row, "/author", json.scalar($l.author));
            $row = json.set($row, "/via", json.scalar($l.via));
        }
        $items[] = $row;
    }
    webapi.sendPage($ctx, json.list($items), $win, len($lines));
}

func backlinks(c as Ctx, ctx as web.Context) as null {
    def name as string init pageName($ctx);
    if ($name != "") {
        send(
            $ctx,
            200,
            withList(json.map({"name": $name}), "/linkedFrom", cache.backlinks($c.cache, $name)));
    }
}

func withList(v as json.Value, key as string, xs as list of string) as json.Value {
    return json.set($v, $key, stringList($xs));
}

func searchPages(c as Ctx, ctx as web.Context) as null {
    def items as list of json.Value;
    metrics.count($c.stats, "lore_searches_total", {"via": "api"});
    def within as string init perm.prefix(web.query($ctx, "prefix"));
    for (def h in cache.find($c.cache, web.query($ctx, "q"))) {
        if (not perm.covers($within, $h.name)) {
            continue;
        }
        $items[] = json.map({"name": $h.name, "title": $h.title, "snippet": $h.snippet});
    }
    send($ctx, 200, json.set(json.map(), "/items", json.list($items)));
}

func changes(c as Ctx, ctx as web.Context) as null {
    def since as int init 0;
    def raw as string init web.query($ctx, "since");
    if ($raw != "") {
        if (not regex.matches('^[0-9]{1,18}$', $raw)) {
            webapi.fail($ctx, 422, "since is a change id");
            return;
        }
        $since = convert.toInt($raw);
    }
    def items as list of json.Value;
    for (def ch in store.changesSince($c.st, $since, 1000)) {
        def row as json.Value init json.map({"page": $ch.page});
        $row = json.set($row, "/id", json.scalar($ch.id));
        $items[] = json.set($row, "/rev", json.scalar($ch.rev));
    }
    def out as json.Value init json.set(json.map(), "/items", json.list($items));
    send($ctx, 200, json.set($out, "/last", json.scalar(store.lastChange($c.st))));
}

func render(c as Ctx, ctx as web.Context) as null {
    def b as json.Value init body($ctx);
    def format as string init str($b, "format");
    if (not markup.isFormat($format)) {
        webapi.fail($ctx, 422, 'send {body, format}');
        return;
    }
    # `page`: where the text would be, for its relative links.
    def page as string init str($b, "page");
    if (not names.isValid($page)) {
        $page = "";
    } else {
        $page = names.normalize($page);
    }
    def tree as doctree.Node init markup.parsePage($format, str($b, "body"), $page);
    def existing as map of string to bool init cache.existing($c.cache, links.targets($tree));
    def out as json.Value init json.map({
        "html": markup.toHtml(links.resolve($tree, $existing, "/wiki/", ""))
    });
    send(
        $ctx,
        200,
        json.set($out, "/diagnostics", stringList(markup.check($format, str($b, "body")))));
}

func convertText(c as Ctx, ctx as web.Context) as null {
    def b as json.Value init body($ctx);
    if (not markup.isFormat(str($b, "from")) or not markup.isFormat(str($b, "to"))) {
        webapi.fail($ctx, 422, 'send {body, from, to}');
        return;
    }
    def cv as markup.Converted init markup.convert(str($b, "from"), str($b, "to"), str($b, "body"));
    send($ctx, 200, json.set(json.map({"body": $cv.text}), "/losses", stringList($cv.losses)));
}

# --- administration -----------------------------------------------------------------

# admin answers 403 for a caller who is no admin (a token without the admin
# scope among them) and reports whether they are.
func admin(c as Ctx, ctx as web.Context) as bool {
    if (ops.held(store.rules($c.st), me($c, $ctx).who, "admin", "")) {
        return true;
    }
    webapi.denied($ctx, "only an admin's token with the admin scope may");
    return false;
}

# staticOnly answers 409 in sso mode, where the portal keeps users and members.
func staticOnly(c as Ctx, ctx as web.Context) as bool {
    if ($c.mode != "sso" and $c.mode != "oidc") {
        return true;
    }
    webapi.fail($ctx, 409, "in sso mode the sign-in portal keeps users and members");
    return false;
}

func listUsers(c as Ctx, ctx as web.Context) as null {
    if (not admin($c, $ctx)) {
        return;
    }
    def items as list of json.Value;
    for (def u in store.users($c.st)) {
        def row as json.Value init json.map({"name": $u.name, "lastSeenAt": $u.lastSeenAt});
        $items[] = json.set($row, "/groups", stringList(store.userGroups($c.st, $u.name)));
    }
    send($ctx, 200, json.set(json.map(), "/items", json.list($items)));
}

func addUser(c as Ctx, ctx as web.Context) as null {
    if (not admin($c, $ctx) or not staticOnly($c, $ctx)) {
        return;
    }
    def b as json.Value init body($ctx);
    def name as string init strings.lower(str($b, "name"));
    def role as string init str($b, "role");
    if ($role == "") {
        $role = "edit";
    }
    def pw as string init str($b, "password");
    def generated as bool init $pw == "";
    try {
        auth.checkName($name);
        if (not auth.isRole($role)) {
            throw Error{kind: "value", message: "role is read, edit or admin"};
        }
        if ($generated) {
            $pw = auth.generate();
        }
        store.addUser(
            $c.st,
            store.User{
                name: $name,
                passwordHash: auth.hash($pw),
                mustChange: $generated,
                email: str($b, "email"),
                lastSeenAt: ""
            });
        for (def g in perm.roleGroups($role)) {
            store.addMember($c.st, $g, $name);
        }
    } catch (e) {
        failed($ctx, $e);
        return;
    }
    def out as json.Value init json.map({"name": $name, "role": $role});
    if ($generated) {
        # Once: lore keeps only its hash.
        $out = json.set($out, "/password", json.scalar($pw));
    }
    send($ctx, 201, $out);
}

# removeUser is `DELETE /users/NAME`, with `?anonymize=true&reason=...` the
# name replaced on every revision (in sso mode too, where nothing else about
# users is lore's).
func removeUser(c as Ctx, ctx as web.Context) as null {
    def anonymizing as bool init web.query($ctx, "anonymize") == "true";
    if (not admin($c, $ctx) or (not $anonymizing and not staticOnly($c, $ctx))) {
        return;
    }
    def name as string init web.param($ctx, "name");
    try {
        if ($anonymizing) {
            def placeholder as string init store.anonymize(
                $c.st,
                $name,
                me($c, $ctx).who.user,
                web.query($ctx, "reason"));
            send($ctx, 200, json.map({"name": $name, "replacedBy": $placeholder}));
            return;
        }
        store.removeUser($c.st, $name);
    } catch (e) {
        failed($ctx, $e);
        return;
    }
    web.respond($ctx, 204, "");
}

# purge is `POST /purge/NAME` with `{rev, reason}`: one old revision's text
# blanked, for admins.
func purge(c as Ctx, ctx as web.Context) as null {
    if (not admin($c, $ctx)) {
        return;
    }
    def name as string init pageName($ctx);
    if ($name == "") {
        return;
    }
    def b as json.Value init body($ctx);
    if (not json.has($b, "/rev") or json.typeOf($b, "/rev") != "int") {
        webapi.fail($ctx, 422, 'send {rev, reason}: the revision to purge and why');
        return;
    }
    def rev as int init json.asInt($b, "/rev");
    try {
        store.purge($c.st, $name, $rev, me($c, $ctx).who.user, str($b, "reason"));
    } catch (e) {
        failed($ctx, $e);
        return;
    }
    def out as json.Value init json.map({"name": $name});
    $out = json.set($out, "/rev", json.scalar($rev));
    $out = json.set($out, "/purged", json.scalar(true));
    send($ctx, 200, $out);
}

# audit is `GET /audit`: every purge and anonymization, oldest first.
func auditList(c as Ctx, ctx as web.Context) as null {
    if (not admin($c, $ctx)) {
        return;
    }
    def lines as list of store.Audit init store.audit($c.st);
    def win as webapi.Page init webapi.page($ctx, 50, 500);
    def items as list of json.Value;
    for (def i in $win.offset..$win.offset + $win.limit) {
        if ($i >= len($lines)) {
            break;
        }
        def a as store.Audit init $lines[$i];
        def row as json.Value init json.map({
            "action": $a.action,
            "page": $a.page,
            "user": $a.user,
            "by": $a.by,
            "reason": $a.reason,
            "createdAt": $a.createdAt
        });
        $row = json.set($row, "/rev", json.scalar($a.rev));
        $items[] = $row;
    }
    webapi.sendPage($ctx, json.list($items), $win, len($lines));
}

func listGroups(c as Ctx, ctx as web.Context) as null {
    def items as list of json.Value;
    for (def g in store.groups($c.st)) {
        def row as json.Value init json.map({"name": $g.name, "description": $g.description});
        if (not $c.sso.on) {
            $row = json.set($row, "/members", stringList($g.members));
        }
        $items[] = $row;
    }
    def out as json.Value init json.set(json.map(), "/items", json.list($items));
    send($ctx, 200, $out);
}

func groupChange(c as Ctx, ctx as web.Context, what as string) as null {
    def who as ops.Who init me($c, $ctx).who;
    try {
        match ($what) {
            when "add" {
                def b as json.Value init body($ctx);
                ops.addGroup($c.st, $who, str($b, "name"), str($b, "description"));
            }
            when "remove" { ops.removeGroup($c.st, $who, web.param($ctx, "name")); }
            else {
                if (not staticOnly($c, $ctx)) {
                    return;
                }
                ops.setMember(
                    $c.st,
                    $who,
                    web.param($ctx, "name"),
                    web.param($ctx, "user"),
                    $what == "member");
            }
        }
    } catch (e) {
        failed($ctx, $e);
        return;
    }
    if ($what == "add") {
        send($ctx, 201, json.map({"name": str(body($ctx), "name")}));
        return;
    }
    web.respond($ctx, 204, "");
}

func listGrants(c as Ctx, ctx as web.Context) as null {
    def items as list of json.Value;
    for (def g in store.rules($c.st).grants) {
        $items[] = json.set(
            json.map({"group": $g.group, "prefix": $g.prefix}),
            "/perms",
            stringList($g.perms));
    }
    send($ctx, 200, json.set(json.map(), "/items", json.list($items)));
}

# putGrant sets a group's permissions on a prefix; `perms: []` takes the
# grant back.
func putGrant(c as Ctx, ctx as web.Context) as null {
    def b as json.Value init body($ctx);
    def perms as list of string;
    if (json.has($b, "/perms") and json.typeOf($b, "/perms") == "list") {
        $perms = json.asStrings($b, "/perms");
    }
    try {
        if (len($perms) == 0) {
            ops.revoke($c.st, me($c, $ctx).who, str($b, "group"), str($b, "prefix"));
        } else {
            ops.grant($c.st, me($c, $ctx).who, str($b, "group"), str($b, "prefix"), $perms);
        }
    } catch (e) {
        failed($ctx, $e);
        return;
    }
    listGrants($c, $ctx);
}

func listPolicies(c as Ctx, ctx as web.Context) as null {
    def items as list of json.Value;
    for (def p in store.policies($c.st)) {
        $items[] = json.map({"prefix": $p.prefix, "review": $p.review});
    }
    send($ctx, 200, json.set(json.map(), "/items", json.list($items)));
}

func putPolicy(c as Ctx, ctx as web.Context) as null {
    def b as json.Value init body($ctx);
    try {
        ops.setPolicy($c.st, me($c, $ctx).who, str($b, "prefix"), str($b, "review"));
    } catch (e) {
        failed($ctx, $e);
        return;
    }
    listPolicies($c, $ctx);
}

# --- proposals ----------------------------------------------------------------------

func proposalJson(p as store.Proposal) as json.Value {
    def out as json.Value init json.map({
        "page": $p.page,
        "owner": $p.owner,
        "format": $p.format,
        "body": $p.body,
        "comment": $p.comment,
        "state": $p.state,
        "createdAt": $p.createdAt,
        "updatedAt": $p.updatedAt
    });
    $out = json.set($out, "/id", json.scalar($p.id));
    $out = json.set($out, "/baseRev", json.scalar($p.baseRev));
    return json.set($out, "/editors", stringList($p.editors));
}

func listProposals(c as Ctx, ctx as web.Context) as null {
    def who as ops.Who init me($c, $ctx).who;
    def own as list of json.Value;
    for (def p in store.proposals($c.st, $who.user, "")) {
        $own[] = proposalJson($p);
    }
    def waiting as list of json.Value;
    for (def p in ops.toReview($c.st, $who)) {
        $waiting[] = proposalJson($p);
    }
    def out as json.Value init json.set(json.map(), "/own", json.list($own));
    send($ctx, 200, json.set($out, "/toReview", json.list($waiting)));
}

func proposalId(ctx as web.Context) as int {
    def raw as string init web.param($ctx, "id");
    if (not regex.matches('^[1-9][0-9]{0,9}$', $raw)) {
        webapi.notFound($ctx, "no proposal " + $raw);
        return 0;
    }
    return convert.toInt($raw);
}

func newProposal(c as Ctx, ctx as web.Context) as null {
    def b as json.Value init body($ctx);
    def raw as string init str($b, "page");
    def format as string init str($b, "format");
    if (not names.isValid($raw) or not markup.isFormat($format) or not json.has($b, "/base") or
        json.typeOf($b, "/base") != "int") {
        webapi.fail($ctx, 422, 'send {page, format, body, base, comment?}');
        return;
    }
    def id as int;
    try {
        $id = ops.draft(
            $c.st,
            me($c, $ctx).who,
            names.normalize($raw),
            $format,
            str($b, "body"),
            str($b, "comment"),
            json.asInt($b, "/base"));
    } catch (e) {
        failed($ctx, $e);
        return;
    }
    send($ctx, 201, proposalJson(store.proposal($c.st, $id)));
}

func proposal(c as Ctx, ctx as web.Context, what as string) as null {
    def id as int init proposalId($ctx);
    if ($id == 0) {
        return;
    }
    def who as ops.Who init me($c, $ctx).who;
    try {
        def p as store.Proposal init ops.see($c.st, $who, $id);
        match ($what) {
            when "get" {
                send($ctx, 200, proposalJson($p));
                return;
            }
            when "put" {
                def b as json.Value init body($ctx);
                def format as string init str($b, "format");
                if ($format == "") {
                    $format = $p.format;
                }
                ops.editProposal($c.st, $who, $id, $format, str($b, "body"), str($b, "comment"));
            }
            when "delete" {
                ops.discard($c.st, $who, $id);
                web.respond($ctx, 204, "");
                return;
            }
            when "review" { ops.setReview($c.st, $who, $id, true); }
            when "withdraw" { ops.setReview($c.st, $who, $id, false); }
            when "rebase" { ops.rebase($c.st, $who, $id); }
            else {
                def s as store.Saved init ops.publish($c.st, $who, $id);
                cache.seen($c.cache, $s.changeId);
                send($ctx, 200, saved($p.page, $s));
                return;
            }
        }
    } catch (e) {
        if ($e.kind == "conflict") {
            webapi.fail($ctx, 412, "the page changed since this proposal's base: rebase it");
            return;
        }
        failed($ctx, $e);
        return;
    }
    send($ctx, 200, proposalJson(store.proposal($c.st, $id)));
}

# --- tokens, publishing, export --------------------------------------------------------

func tokenJson(t as store.Token) as json.Value {
    return json.map({
        "name": $t.name,
        "user": $t.user,
        "scope": $t.scope,
        "prefix": $t.prefix,
        "createdAt": $t.createdAt,
        "expiresAt": $t.expiresAt,
        "lastUsedAt": $t.lastUsedAt
    });
}

func listTokens(c as Ctx, ctx as web.Context) as null {
    if (not admin($c, $ctx)) {
        return;
    }
    def items as list of json.Value;
    for (def t in store.tokens($c.st)) {
        $items[] = tokenJson($t);
    }
    send($ctx, 200, json.set(json.map(), "/items", json.list($items)));
}

/**
 * Make a token and keep its hash.
 * @param st {store.Store} the store
 * @param t {store.Token} what it is for (`name`, `user`, `scope`, `prefix`,
 *     `expiresAt`)
 * @return {string} the token, to show once
 * @throws {Error} kind "value" for a bad name, scope or prefix; "conflict"
 *     and "notfound" as `store.addToken`
 */
export func makeToken(st as store.Store, t as store.Token) as string {
    if (not regex.matches('^[a-z0-9][a-z0-9._-]{0,63}$', $t.name)) {
        throw Error{
            kind: "value",
            message: "a token's name is lower-case letters, digits, '.', '_' and '-'"
        };
    }
    if (not lists.contains(auth.TOKEN_SCOPES, $t.scope)) {
        throw Error{kind: "value", message: "a scope is " + strings.join(auth.TOKEN_SCOPES, ", ")};
    }
    def out as store.Token init $t;
    $out.prefix = perm.prefix($t.prefix);
    def token as string init auth.newToken();
    store.addToken($st, $out, tokenSha($token));
    return $token;
}

func addToken(c as Ctx, ctx as web.Context) as null {
    if (not admin($c, $ctx)) {
        return;
    }
    def b as json.Value init body($ctx);
    def t as store.Token init store.Token{
        name: str($b, "name"),
        user: str($b, "user"),
        scope: str($b, "scope"),
        prefix: str($b, "prefix"),
        createdAt: "",
        expiresAt: str($b, "expiresAt"),
        lastUsedAt: ""
    };
    def token as string;
    try {
        $token = makeToken($c.st, $t);
    } catch (e) {
        failed($ctx, $e);
        return;
    }
    send($ctx, 201, json.set(json.map({"name": $t.name}), "/token", json.scalar($token)));
}

func removeToken(c as Ctx, ctx as web.Context) as null {
    if (not admin($c, $ctx)) {
        return;
    }
    try {
        store.removeToken($c.st, web.param($ctx, "name"));
    } catch (e) {
        failed($ctx, $e);
        return;
    }
    web.respond($ctx, 204, "");
}

func publishNow(c as Ctx, ctx as web.Context, name as string) as null {
    if (not admin($c, $ctx)) {
        return;
    }
    def items as list of json.Value;
    try {
        for (def t in $c.targets) {
            if ($name == "" or $t.name == $name) {
                def o as publish.Outcome init publish.run($c.publisher, $t);
                def row as json.Value init json.map({"target": $t.name, "commit": $o.commit});
                $row = json.set($row, "/change", json.scalar($o.change));
                $items[] = json.set($row, "/notes", stringList($o.notes));
            }
        }
    } catch (e) {
        failed($ctx, $e);
        return;
    }
    if (len($items) == 0) {
        webapi.notFound($ctx, "no publish target " + $name);
        return;
    }
    send($ctx, 200, json.set(json.map(), "/items", json.list($items)));
}

# exportNow answers `/export`: the source as a zip (admins), or a book.
func exportNow(c as Ctx, ctx as web.Context) as null {
    def format as string init web.query($ctx, "format");
    if (lists.contains(books.FORMATS, $format)) {
        def s as ex.Snapshot init ex.snapshot($c.st, false, web.query($ctx, "prefix"));
        if (len($s.pages) == 0) {
            webapi.notFound($ctx, "no pages to put in a book");
            return;
        }
        def pages as list of ex.Page init books.order($s, $c.frontPage);
        def look as books.Look init $c.look;
        $look.date = $pages[0].savedAt;
        def tree as doctree.Node init books.bookTree($pages, $look.title, $look.date);
        $look.images = books.fileImages($c.st, $tree);
        sendFile($ctx, books.render($tree, $look, $format), $format, "wiki");
        return;
    }
    if ($format != "source" and $format != "markdown") {
        webapi.fail($ctx, 422, "format is source, markdown, pdf, docx or odt");
        return;
    }
    if (not admin($c, $ctx)) {
        return;
    }
    def dir as string init fs.makeTempDir(os.tempDir(), "lore-export-");
    def out as string init path.join($dir, "wiki");
    def rep as ex.Report init ex.writeSource(
        ex.snapshot($c.st, false, ""),
        $out,
        $c.frontPage,
        ex.SourceOptions{
            toMarkdown: $format == "markdown",
            lossy: false,
            authors: false,
            bare: false
        });
    if (len($rep.problems) > 0) {
        fs.removeAll($dir);
        webapi.fail($ctx, 422, strings.join($rep.problems, "; "));
        return;
    }
    def entries as list of archive.Entry;
    for (def f in $rep.files) {
        $entries[] = archive.Entry{name: "wiki/" + $f, data: fs.readBytes(path.join($out, $f))};
    }
    fs.removeAll($dir);
    sendFile($ctx, archive.pack("zip", $entries), "zip", "wiki");
}

# --- the routes ---------------------------------------------------------------------

func readSpec(c as Ctx, summary as string, limit as int) as webapi.Spec {
    if ($c.publicRead) {
        return webapi.Spec{summary: $summary, auth: webapi.Auth.None, rateLimit: $limit};
    }
    return webapi.Spec{
        summary: $summary,
        auth: webapi.Auth.Bearer,
        scopes: ["read"],
        rateLimit: $limit
    };
}

func tokenSpec(summary as string, scope as string, limit as int) as webapi.Spec {
    return webapi.Spec{
        summary: $summary,
        auth: webapi.Auth.Bearer,
        scopes: [$scope],
        rateLimit: $limit
    };
}

/**
 * The API's routes, each with what it needs (`webapi.Spec`): reads open in a
 * public wiki (a token in a private one), writes a token of a scope.
 * @param c {Ctx} the context
 * @return {webapi.Api} the API
 */
export func build(c as Ctx) as webapi.Api {
    def a as webapi.Api init webapi.new();
    $a = webapi.mount($a, 1, BASE);
    $a = webapi.authenticator($a, func(token as string) as webapi.Identity {
        return identity($c, $token);
    });
    $a = webapi.limiter($a, func(key as string, limit as int) as ratelimit.Result {
        return ratelimit.check(ratelimit.slidingWindow($c.limits, $limit, 60), $key);
    });
    $a = pageRoutes($a, $c);
    $a = adminRoutes($a, $c);
    $a = proposalRoutes($a, $c);
    return $a;
}

func pageRoutes(api as webapi.Api, c as Ctx) as webapi.Api {
    def a as webapi.Api init $api;
    $a = webapi.get(
        $a,
        "/pages",
        func(ctx as web.Context) as null {
            listPages($c, $ctx);
        },
        readSpec($c, "list the pages", $c.auth.limits.apiReads));
    $a = webapi.get(
        $a,
        "/pages/*name",
        func(ctx as web.Context) as null {
            getPage($c, $ctx);
        },
        readSpec(
            $c,
            "a page, or one revision; as html, pdf, docx or odt",
            $c.auth.limits.apiReads));
    $a = webapi.put(
        $a,
        "/pages/*name",
        func(ctx as web.Context) as null {
            putPage($c, $ctx);
        },
        tokenSpec("create or replace a page", "edit", $c.auth.limits.apiWrites));
    $a = webapi.get(
        $a,
        "/files/*name",
        func(ctx as web.Context) as null {
            getFile($c, $ctx);
        },
        readSpec($c, "a file page's file", $c.auth.limits.apiReads));
    $a = webapi.put(
        $a,
        "/files/*name",
        func(ctx as web.Context) as null {
            putFile($c, $ctx);
        },
        tokenSpec("upload a file (the body is the file)", "edit", $c.auth.limits.apiWrites));
    $a = webapi.delete(
        $a,
        "/pages/*name",
        func(ctx as web.Context) as null {
            changePage($c, $ctx, "delete");
        },
        tokenSpec("delete a page", "edit", $c.auth.limits.apiWrites));
    $a = webapi.post(
        $a,
        "/move/*name",
        func(ctx as web.Context) as null {
            changePage($c, $ctx, "move");
        },
        tokenSpec("move a page", "edit", $c.auth.limits.apiWrites));
    $a = webapi.post(
        $a,
        "/restore/*name",
        func(ctx as web.Context) as null {
            changePage($c, $ctx, "restore");
        },
        tokenSpec("restore a revision", "edit", $c.auth.limits.apiWrites));
    $a = webapi.get(
        $a,
        "/history/*name",
        func(ctx as web.Context) as null {
            history($c, $ctx);
        },
        readSpec($c, "a page's revisions", $c.auth.limits.apiReads));
    $a = webapi.get(
        $a,
        "/backlinks/*name",
        func(ctx as web.Context) as null {
            backlinks($c, $ctx);
        },
        readSpec($c, "the pages linking to a page", $c.auth.limits.apiReads));
    $a = webapi.get(
        $a,
        "/search",
        func(ctx as web.Context) as null {
            searchPages($c, $ctx);
        },
        readSpec($c, "search the pages", $c.auth.limits.apiHeavy));
    $a = webapi.get(
        $a,
        "/changes",
        func(ctx as web.Context) as null {
            changes($c, $ctx);
        },
        readSpec($c, "every change after one", $c.auth.limits.apiReads));
    $a = webapi.post(
        $a,
        "/render",
        func(ctx as web.Context) as null {
            render($c, $ctx);
        },
        readSpec($c, "a text as HTML, with its diagnostics", $c.auth.limits.apiHeavy));
    $a = webapi.post(
        $a,
        "/convert",
        func(ctx as web.Context) as null {
            convertText($c, $ctx);
        },
        readSpec($c, "a text in another format, and what it lost", $c.auth.limits.apiHeavy));
    $a = webapi.get(
        $a,
        "/export",
        func(ctx as web.Context) as null {
            exportNow($c, $ctx);
        },
        readSpec($c, "a book, or the source as a zip (admins)", $c.auth.limits.apiHeavy));
    $a = webapi.get(
        $a,
        "/openapi.json",
        func(ctx as web.Context) as null {
            web.setHeader($ctx, "Content-Type", "application/json");
            web.respond($ctx, 200, $c.openapi);
        },
        webapi.Spec{
            summary: "this API, as OpenAPI 3.1",
            auth: webapi.Auth.None,
            rateLimit: $c.auth.limits.apiReads
        });
    return $a;
}

func adminRoutes(api as webapi.Api, c as Ctx) as webapi.Api {
    def a as webapi.Api init $api;
    $a = webapi.get(
        $a,
        "/users",
        func(ctx as web.Context) as null {
            listUsers($c, $ctx);
        },
        tokenSpec("the users", "admin", $c.auth.limits.apiReads));
    $a = webapi.post(
        $a,
        "/users",
        func(ctx as web.Context) as null {
            addUser($c, $ctx);
        },
        tokenSpec("add a user (static mode)", "admin", $c.auth.limits.apiWrites));
    $a = webapi.delete(
        $a,
        "/users/:name",
        func(ctx as web.Context) as null {
            removeUser($c, $ctx);
        },
        tokenSpec(
            "remove a user (static mode), or anonymize one",
            "admin",
            $c.auth.limits.apiWrites));
    $a = webapi.post(
        $a,
        "/purge/*name",
        func(ctx as web.Context) as null {
            purge($c, $ctx);
        },
        tokenSpec("blank one old revision's text", "admin", $c.auth.limits.apiWrites));
    $a = webapi.get(
        $a,
        "/audit",
        func(ctx as web.Context) as null {
            auditList($c, $ctx);
        },
        tokenSpec("the purges and anonymizations", "admin", $c.auth.limits.apiReads));
    $a = webapi.get(
        $a,
        "/groups",
        func(ctx as web.Context) as null {
            listGroups($c, $ctx);
        },
        tokenSpec("the groups", "admin", $c.auth.limits.apiReads));
    $a = webapi.post(
        $a,
        "/groups",
        func(ctx as web.Context) as null {
            groupChange($c, $ctx, "add");
        },
        tokenSpec("add a group", "admin", $c.auth.limits.apiWrites));
    $a = webapi.delete(
        $a,
        "/groups/:name",
        func(ctx as web.Context) as null {
            groupChange($c, $ctx, "remove");
        },
        tokenSpec("remove a group", "admin", $c.auth.limits.apiWrites));
    $a = webapi.put(
        $a,
        "/groups/:name/members/:user",
        func(ctx as web.Context) as null {
            groupChange($c, $ctx, "member");
        },
        tokenSpec("put a user in a group (static mode)", "admin", $c.auth.limits.apiWrites));
    $a = webapi.delete(
        $a,
        "/groups/:name/members/:user",
        func(ctx as web.Context) as null {
            groupChange($c, $ctx, "nonmember");
        },
        tokenSpec("take a user out of a group (static mode)", "admin", $c.auth.limits.apiWrites));
    $a = webapi.get(
        $a,
        "/grants",
        func(ctx as web.Context) as null {
            listGrants($c, $ctx);
        },
        tokenSpec("every grant", "manage", $c.auth.limits.apiReads));
    $a = webapi.put(
        $a,
        "/grants",
        func(ctx as web.Context) as null {
            putGrant($c, $ctx);
        },
        tokenSpec("grant or take back a group's permissions", "manage", $c.auth.limits.apiWrites));
    $a = webapi.get(
        $a,
        "/policies",
        func(ctx as web.Context) as null {
            listPolicies($c, $ctx);
        },
        tokenSpec("every review policy", "manage", $c.auth.limits.apiReads));
    $a = webapi.put(
        $a,
        "/policies",
        func(ctx as web.Context) as null {
            putPolicy($c, $ctx);
        },
        tokenSpec("set a prefix's review policy", "manage", $c.auth.limits.apiWrites));
    $a = webapi.get(
        $a,
        "/tokens",
        func(ctx as web.Context) as null {
            listTokens($c, $ctx);
        },
        tokenSpec("the API tokens", "admin", $c.auth.limits.apiReads));
    $a = webapi.post(
        $a,
        "/tokens",
        func(ctx as web.Context) as null {
            addToken($c, $ctx);
        },
        tokenSpec("make an API token, shown once", "admin", $c.auth.limits.apiWrites));
    $a = webapi.delete(
        $a,
        "/tokens/:name",
        func(ctx as web.Context) as null {
            removeToken($c, $ctx);
        },
        tokenSpec("remove an API token", "admin", $c.auth.limits.apiWrites));
    $a = webapi.post(
        $a,
        "/publish",
        func(ctx as web.Context) as null {
            publishNow($c, $ctx, "");
        },
        tokenSpec("publish every target now", "admin", $c.auth.limits.apiHeavy));
    $a = webapi.post(
        $a,
        "/publish/:name",
        func(ctx as web.Context) as null {
            publishNow($c, $ctx, web.param($ctx, "name"));
        },
        tokenSpec("publish one target now", "admin", $c.auth.limits.apiHeavy));
    return $a;
}

func proposalRoutes(api as webapi.Api, c as Ctx) as webapi.Api {
    def a as webapi.Api init $api;
    $a = webapi.get(
        $a,
        "/proposals",
        func(ctx as web.Context) as null {
            listProposals($c, $ctx);
        },
        tokenSpec(
            "one's proposals, and those waiting for one's review",
            "read",
            $c.auth.limits.apiReads));
    $a = webapi.post(
        $a,
        "/proposals",
        func(ctx as web.Context) as null {
            newProposal($c, $ctx);
        },
        tokenSpec(
            "start a proposal (or save one's draft) for a page",
            "propose",
            $c.auth.limits.apiWrites));
    $a = webapi.get(
        $a,
        "/proposals/:id",
        func(ctx as web.Context) as null {
            proposal($c, $ctx, "get");
        },
        tokenSpec("a proposal", "read", $c.auth.limits.apiReads));
    $a = webapi.put(
        $a,
        "/proposals/:id",
        func(ctx as web.Context) as null {
            proposal($c, $ctx, "put");
        },
        tokenSpec("change a proposal's text", "read", $c.auth.limits.apiWrites));
    $a = webapi.delete(
        $a,
        "/proposals/:id",
        func(ctx as web.Context) as null {
            proposal($c, $ctx, "delete");
        },
        tokenSpec("discard a proposal", "read", $c.auth.limits.apiWrites));
    for (def step in ["review", "withdraw", "rebase", "publish"]) {
        $a = webapi.post(
            $a,
            "/proposals/:id/" + $step,
            func(ctx as web.Context) as null {
                proposal($c, $ctx, $step);
            },
            tokenSpec("a proposal: " + $step, "read", $c.auth.limits.apiWrites));
    }
    return $a;
}

# ssoHeader is the proxy identity header a request carries in sso mode, `""`
# for none.
func ssoHeader(c as Ctx, ctx as web.Context) as string {
    if (not $c.sso.on) {
        return "";
    }
    for (def h in [$c.sso.userHeader, $c.sso.groupsHeader]) {
        if (web.header($ctx, $h) != "") {
            return $h;
        }
    }
    return "";
}

/**
 * Add the API to the browser's app: its routes, and in front of them the
 * refusal of a request that sends lore's session cookie and no token (so no
 * page can make a browser call it) or, in `sso` mode, the proxy's identity
 * headers (the proxy must let `/api/` through without forward-auth). Only
 * `/openapi.json` answers either.
 * @param app {web.App} the browser's app
 * @param c {Ctx} the context
 * @return {web.App} the app with the API
 */
export func attach(app as web.App, c as Ctx) as web.App {
    def a as web.App init web.before($app, func(ctx as web.Context) as bool {
        if (not strings.startsWith(web.path($ctx), BASE + "/")) {
            return true;
        }
        # The API's description is the same for everyone: a signed-in reader's
        # browser may open it.
        if (web.path($ctx) == BASE + "/openapi.json") {
            return true;
        }
        if (web.header($ctx, "Authorization") == "" and web.cookie($ctx, $c.cookie) != "") {
            webapi.unauthorized(
                $ctx,
                "the API takes an API token (Authorization: Bearer), not a session cookie");
            return false;
        }
        def h as string init ssoHeader($c, $ctx);
        if ($h != "") {
            log.warn($c.logger, "sso headers on the API", {"path": web.path($ctx)});
            webapi.fail(
                $ctx,
                400,
                "the proxy sent " + $h + " to the API: let /api/ through without forward-auth");
            return false;
        }
        return true;
    });
    return webapi.attach($a, build($c));
}
