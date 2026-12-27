# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0
# pragma-jennifer-capability: net
# pragma-jennifer-capability: sql

/**
 * The browser routes. Handlers run concurrently on `web`'s workers; each is
 * a func literal capturing the `Wiki`, whose handles (the database, the
 * cache) are shared.
 *
 * Every response carries the security headers (`headers`), set in one
 * `web.before` middleware, which also checks every POST's CSRF token, sends
 * a reader who is not signed in to the sign-in form when the wiki is not
 * public, and a user with a generated password to change it.
 *
 * Who is reading (`who`) is worked out once per request and kept in the
 * request's notes.
 * @module web
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use strings;
use lists;
use maps;
use convert;
use path;
use json;
use regex;
use kv;
use encoding;
use time;
use math;
use os;
use httpd;
import "web.j" as web;
import "multipart.j" as formdata;
import "password.j" as password;
import "uri.j" as uri;
import "log.j" as log;
import "doctree.j" as doctree;
import "./names.j" as names;
import "./markup.j" as markup;
import "./links.j" as links;
import "./store.j" as store;
import "./cache.j" as cache;
import "./view.j" as view;
import "./auth.j" as auth;
import "./ops.j" as ops;
import "./perm.j" as perm;
import "./sso.j" as sso;
import "./books.j" as books;
import "./api.j" as api;
import "./metrics.j" as metrics;
import "./files.j" as files;
import "./oidc.j" as oidc;
import "./export.j" as ex;
import "feed.j" as feed;

/**
 * Everything the handlers need, built once at start.
 * @field st {store.Store} the database
 * @field cache {cache.Cache} the caches
 * @field view {view.View} the templates
 * @field site {view.Site} what every page shares
 * @field staticDir {string} lore's `static/`
 * @field themeCss {string} the generated `theme.css`
 * @field themeDir {string} a theme file's directory, `""` for a shipped theme
 * @field themeFiles {list of string} the files a theme file names, relative
 *     to `themeDir`, served under `static/theme/`
 * @field logger {log.Logger} the log
 * @field auth {auth.Auth} sessions and the sign-in lock-out
 * @field publicRead {bool} whether readers who are not signed in may read
 * @field rules {password.Schema} the password rules
 * @field rulesText {string} the rules in one sentence
 * @field defaultFormat {string} a new page's format
 * @field baseUrl {string} the wiki's public URL (`base_url`), `""` when
 *     unset: the feed needs it
 * @field sso {sso.Settings} `sso` mode's settings; `on` false in `static`
 *     mode
 * @field look {books.Look} how a page looks as PDF, DOCX or ODT
 * @field api {api.Ctx} the API's context; `st` unset for no API (tests)
 * @field hasApi {bool} whether the app serves the API
 */
export def struct Wiki {
    st as store.Store,
    cache as cache.Cache,
    view as view.View,
    site as view.Site,
    staticDir as string,
    themeCss as string,
    themeDir as string,
    themeFiles as list of string,
    logger as log.Logger,
    auth as auth.Auth,
    publicRead as bool init true,
    rules as password.Schema,
    rulesText as string,
    defaultFormat as string init "markdown",
    baseUrl as string,
    sso as sso.Settings,
    look as books.Look,
    api as api.Ctx,
    hasApi as bool init false,
    stats as metrics.Stats,
    maxFileBytes as int init 10485760,
    stripMetadata as bool init true,
    externalImages as bool init false,
    oidc as oidc.Settings,
    oidcProvider as oidc.Provider,
    oidcPending as kv.Store
};

/** How long lore goes without writing down an sso user it has seen, in seconds. */
export def const SSO_SEEN_SECONDS as int init 3600;

/** How long opening the edit form counts as editing, without a heartbeat. */
export def const EDIT_SECONDS as int init 600;

/** How long one heartbeat of an open edit form counts, in seconds. */
export def const HEARTBEAT_SECONDS as int init 60;

/** How many changes the recent changes page and the feed show. */
export def const RECENT as int init 100;

/** The longest edit comment kept, in characters. */
export def const MAX_COMMENT as int init 300;

/**
 * The headers every response carries: no script or style from elsewhere, no
 * framing, no MIME sniffing, no referrer to other sites, and no image from
 * elsewhere unless `files.external_images` allows it (over HTTPS).
 * @param externalImages {bool} whether pages may show images of other sites
 * @return {map of string to string} header to value
 */
export func headers(externalImages as bool) as map of string to string {
    def images as string init "";
    if ($externalImages) {
        $images = "img-src 'self' https:; ";
    }
    return {
        "Content-Security-Policy": "default-src 'self'; {$images}object-src 'none'; " +
            "frame-ancestors 'none'; base-uri 'none'",
        "X-Content-Type-Options": "nosniff",
        "Referrer-Policy": "same-origin"
    };
}

# --- who is reading -----------------------------------------------------------

/**
 * The session cookie's name: `__Host-lore`, which a browser only takes from
 * a secure origin for the whole site, unless `web`'s cookies are made
 * insecure for plain-HTTP development (`JENNIFER_WEB_INSECURE_COOKIES=1`),
 * where it is `lore`.
 * @return {string} the name
 */
export func cookieName() as string {
    if (os.getEnv("JENNIFER_WEB_INSECURE_COOKIES") == "") {
        return "__Host-lore";
    }
    return "lore";
}

/**
 * Who is reading.
 * @field visit {auth.Visit} the browser's session, `id` `""` for none
 * @field user {string} the signed-in user, `""` for none
 * @field groups {list of string} their groups
 * @field mustChange {bool} whether they must change their password first
 */
export def struct Who {
    visit as auth.Visit,
    user as string,
    groups as list of string,
    mustChange as bool,
    refused as string
};

def const NOTE as string init "lore.who";

# remember keeps `who` in the request's notes.
func remember(ctx as web.Context, who as Who) as null {
    httpd.setRequestValue($ctx.req, NOTE, "1");
    httpd.setRequestValue($ctx.req, NOTE + ".sid", $who.visit.id);
    httpd.setRequestValue($ctx.req, NOTE + ".csrf", $who.visit.csrf);
    httpd.setRequestValue($ctx.req, NOTE + ".token", $who.visit.token);
    httpd.setRequestValue($ctx.req, NOTE + ".user", $who.user);
    httpd.setRequestValue($ctx.req, NOTE + ".groups", strings.join($who.groups, ","));
    def must as string init "";
    if ($who.mustChange) {
        $must = "1";
    }
    httpd.setRequestValue($ctx.req, NOTE + ".must", $must);
    httpd.setRequestValue($ctx.req, NOTE + ".refused", $who.refused);
}

/**
 * Who is reading: the session the cookie names, and its user as the
 * database has them now (a removed user is no one).
 * @param w {Wiki} the wiki
 * @param ctx {web.Context} the request
 * @return {Who} the reader
 */
export func who(w as Wiki, ctx as web.Context) as Who {
    def out as Who;
    if (httpd.requestValue($ctx.req, NOTE) == "1") {
        $out.visit = auth.Visit{
            id: httpd.requestValue($ctx.req, NOTE + ".sid"),
            user: httpd.requestValue($ctx.req, NOTE + ".user"),
            csrf: httpd.requestValue($ctx.req, NOTE + ".csrf"),
            token: httpd.requestValue($ctx.req, NOTE + ".token")
        };
        $out.user = $out.visit.user;
        def gs as string init httpd.requestValue($ctx.req, NOTE + ".groups");
        if ($gs != "") {
            $out.groups = strings.split($gs, ",");
        }
        $out.mustChange = httpd.requestValue($ctx.req, NOTE + ".must") == "1";
        $out.refused = httpd.requestValue($ctx.req, NOTE + ".refused");
        return $out;
    }
    $out.visit = auth.visit($w.auth, web.cookie($ctx, cookieName()));
    if ($w.sso.on) {
        # The session carries only the CSRF secret; the portal names the user
        # on every request.
        def id as sso.Identity init sso.identity(
            $w.sso,
            web.remoteHost($ctx),
            func(h as string) as string {
                return web.header($ctx, $h);
            });
        $out.refused = $id.refused;
        $out.user = $id.user;
        $out.groups = perm.withSelf($id.groups, $id.user);
        if ($id.user != "") {
            seen($w, $id);
        }
        $out.visit.user = $out.user;
        remember($ctx, $out);
        return $out;
    }
    if ($out.visit.user != "" and store.hasUser($w.st, $out.visit.user)) {
        def u as store.User init store.user($w.st, $out.visit.user);
        $out.user = $u.name;
        $out.groups = perm.withSelf(store.userGroups($w.st, $u.name), $u.name);
        if ($w.oidc.on) {
            $out.groups = perm.withSelf(signedInGroups($w, $u.name), $u.name);
        }
        $out.mustChange = $u.mustChange;
    }
    $out.visit.user = $out.user;
    remember($ctx, $out);
    return $out;
}

# seen records an sso user in the database: when they change (groups,
# address), else once every SSO_SEEN_SECONDS, not on every request.
func seen(w as Wiki, id as sso.Identity) as null {
    def mark as string init strings.join($id.groups, ",") + "|" + $id.email;
    if (kv.get($w.cache.kv, "sso:" + $id.user) == $mark) {
        return;
    }
    store.ssoSeen($w.st, $id.user, $id.email, $id.groups);
    kv.set($w.cache.kv, "sso:" + $id.user, $mark, SSO_SEEN_SECONDS);
}

# setSession sends the session cookie for `v`.
func setSession(ctx as web.Context, v as auth.Visit) as null {
    web.setCookie(
        $ctx,
        cookieName(),
        $v.id,
        web.CookieOptions{
            path: "/",
            domain: "",
            maxAgeSec: auth.SESSION_TTL,
            httpOnly: true,
            secure: cookieName() != "lore",
            sameSite: "Lax"
        });
}

# ensureVisit gives the reader a session, for a form's CSRF token.
func ensureVisit(w as Wiki, ctx as web.Context) as Who {
    def me as Who init who($w, $ctx);
    if ($me.visit.id != "") {
        return $me;
    }
    $me.visit = auth.begin($w.auth);
    setSession($ctx, $me.visit);
    remember($ctx, $me);
    return $me;
}

# csrfCookie is the name `web` gives its CSRF cookie.
func csrfCookie() as string {
    if (cookieName() == "lore") {
        return "csrf";
    }
    return "__Host-csrf";
}

# formToken is the CSRF token for the reader's forms: the session's own while
# the browser still holds it in the CSRF cookie, else a new one. `web` would
# mint a new token on every page, and each new cookie would void the forms
# open in other tabs.
func formToken(w as Wiki, ctx as web.Context, me as Who) as string {
    if ($me.visit.id == "") {
        return "";
    }
    if ($me.visit.token != "" and web.cookie($ctx, csrfCookie()) == $me.visit.token) {
        return $me.visit.token;
    }
    def out as Who init $me;
    $out.visit = auth.keepToken($w.auth, $me.visit, web.csrfToken($ctx, $me.visit.csrf));
    remember($ctx, $out);
    return $out.visit.token;
}

# external reports whether users and their groups are kept outside lore: a
# sign-in portal (sso) or an OpenID Connect provider (oidc). lore keeps no
# passwords and no members then.
func external(w as Wiki) as bool {
    return $w.sso.on or $w.oidc.on;
}

# signedInGroups is an oidc user's groups, from their last sign-in.
func signedInGroups(w as Wiki, user as string) as list of string {
    def seen as list of string init store.ssoGroups($w.st, $user);
    if (len($seen) == 0) {
        return [];
    }
    # The last entry is when they were seen.
    return $seen[..len($seen) - 1];
}

# viewer is the reader as the templates see them.
func viewer(w as Wiki, ctx as web.Context) as view.Viewer {
    def me as Who init who($w, $ctx);
    def token as string init formToken($w, $ctx, $me);
    return view.Viewer{
        user: $me.user,
        canManage: $me.user != "" and manages($w, $me),
        csrf: $token,
        signIn: true,
        passwords: not external($w)
    };
}

# manages reports whether a user may change some grant or policy: an admin,
# or a manager somewhere.
func manages(w as Wiki, me as Who) as bool {
    def r as perm.Rules init store.rules($w.st);
    for (def g in $r.grants) {
        if (lists.contains($me.groups, $g.group) and
            (lists.contains($g.perms, "manage") or lists.contains($g.perms, "admin"))) {
            return true;
        }
    }
    return false;
}

# actor is the reader as `ops` sees them.
func actor(w as Wiki, ctx as web.Context) as ops.Who {
    def me as Who init who($w, $ctx);
    return ops.Who{user: $me.user, groups: $me.groups, via: "web"};
}

# withRights adds to a page's data what the reader may do with it: `mayEdit`
# (save it or propose a change), `mayChange` (move, delete, restore).
func withRights(w as Wiki, ctx as web.Context, data as json.Value, name as string) as json.Value {
    def me as ops.Who init actor($w, $ctx);
    def edit as bool;
    def change as bool;
    if ($me.user != "") {
        def r as perm.Rules init store.rules($w.st);
        # The edit form offers saving or proposing, whichever is allowed.
        $edit = ops.whyNotSave($r, $me, $name) == "" or
            perm.holds($r, $me.groups, "propose", $name);
        $change = ops.whyNotChange($r, $me, $name) == "";
    }
    def out as json.Value init json.set($data, "/mayEdit", json.scalar($edit));
    return json.set($out, "/mayChange", json.scalar($change));
}

# --- answers ------------------------------------------------------------------

func sendPage(
    w as Wiki,
    ctx as web.Context,
    status as int,
    page as string,
    data as json.Value) as null {
    web.setHeader($ctx, "Content-Type", "text/html; charset=utf-8");
    web.setHeader($ctx, "Cache-Control", "no-store");
    web.respond(
        $ctx,
        $status,
        view.render($w.view, $page, view.withViewer($data, viewer($w, $ctx))));
}

func sendError(
    w as Wiki,
    ctx as web.Context,
    status as int,
    heading as string,
    message as string) as null {
    metrics.count($w.stats, "lore_http_errors_total", {"code": "{$status}"});
    sendPage($w, $ctx, $status, "error", view.errorData($w.site, $heading, $message));
}

# localTarget keeps `next` when it is a path on this site, else `/`: a sign-in
# never sends a reader elsewhere.
func localTarget(w as Wiki, next as string) as string {
    if (not strings.startsWith($next, "/") or strings.startsWith($next, "//") or
        strings.contains($next, "\\") or regex.matches('[\x00-\x1f]', $next)) {
        return $w.site.root;
    }
    return $next;
}

# toSignIn sends a reader who is not signed in to the sign-in form, to come
# back to this page.
func toSignIn(w as Wiki, ctx as web.Context) as null {
    def back as string init web.path($ctx);
    if (web.rawQuery($ctx) != "") {
        $back = $back + "?" + web.rawQuery($ctx);
    }
    web.redirect($ctx, 303, $w.site.root + "login?next=" + uri.encode($back));
}

/**
 * A page's text rendered for the browser: its links resolved against the
 * pages that exist, raw HTML dropped.
 * @param w {Wiki} the wiki
 * @param format {string} the text's format
 * @param text {string} the text
 * @param page {string} the page it is (or would be), for its relative links
 * @return {string} the body's HTML
 */
export func renderText(w as Wiki, format as string, text as string, page as string) as string {
    def tree as doctree.Node init markup.parsePage($format, $text, $page);
    def targets as list of string init links.targets($tree);
    $tree = links.resolveFiles($tree, cache.files($w.cache, $targets), $w.site.root + "file/");
    def existing as map of string to bool init cache.existing($w.cache, $targets);
    return markup.toHtml(links.resolve($tree, $existing, $w.site.root + "wiki/", ""));
}

/**
 * A revision rendered for the browser.
 * @param w {Wiki} the wiki
 * @param rev {store.Revision} the revision
 * @return {string} the body's HTML
 */
export func renderBody(w as Wiki, rev as store.Revision) as string {
    return renderText($w, $rev.format, $rev.body, $rev.page);
}

# --- reading ------------------------------------------------------------------

# showPage answers for page `name`: its current revision, or `rev` when it is
# above 0.
func showPage(w as Wiki, ctx as web.Context, name as string) as null {
    if (not store.hasPage($w.st, $name)) {
        # A name that differs only in case finds its page.
        def same as string init store.byKey($w.st, $name);
        if ($same != "") {
            web.redirect($ctx, 301, withQuery($ctx, view.pageUrl($w.site, $same)));
            return;
        }
        sendPage(
            $w,
            $ctx,
            404,
            "missing",
            withRights($w, $ctx, missingData($w, $ctx, $name), $name));
        return;
    }
    def p as store.Page init store.page($w.st, $name);
    if ($p.redirectTo != "" and web.query($ctx, "redirect") != "no" and web.query($ctx, "rev") ==
        "") {
        web.redirect(
            $ctx,
            301,
            view.pageUrl($w.site, $p.redirectTo) + "?from=" + uri.encode(names.slug($name)));
        return;
    }
    def rev as int init $p.rev;
    def asked as string init web.query($ctx, "rev");
    if ($asked != "") {
        if (not regex.matches('^[1-9][0-9]{0,9}$', $asked) or convert.toInt($asked) > $p.rev) {
            sendError($w, $ctx, 404, "No such revision", $name + " has revisions 1 to {$p.rev}.");
            return;
        }
        $rev = convert.toInt($asked);
    }
    if ($p.deleted and $rev == $p.rev) {
        sendPage(
            $w,
            $ctx,
            404,
            "missing",
            withRights($w, $ctx, missingData($w, $ctx, $name), $name));
        return;
    }
    def r as store.Revision init store.revision($w.st, $name, $rev);
    # The row is read every time, so a purge (from any process) wins over a
    # rendering cached before it.
    def body as string init "";
    if (not $r.purged) {
        $body = cache.rendered($w.cache, $name, $rev);
        if ($body == "") {
            $body = renderBody($w, $r);
            cache.keep($w.cache, $name, $rev, $body);
        }
    }
    def heading as string init $p.title;
    if ($rev != $p.rev) {
        $heading = markup.title(markup.parse($r.format, $r.body), $name);
    }
    def data as json.Value init view.pageData(
        $w.site,
        $name,
        $heading,
        $body,
        $rev,
        $r.createdAt,
        $r.format);
    $data = view.withFolder($w.site, $data, $name, cache.names($w.cache));
    if (cache.isFile($w.cache, $name)) {
        $data = view.withFile($data, fileView($w, $ctx, $name, $rev, $rev == $p.rev));
    }
    if ($rev != $p.rev) {
        def notice as string init "This is revision {$rev}, of " + $r.createdAt;
        if (who($w, $ctx).user != "") {
            $notice = $notice + " by " + $r.author;
        }
        $notice = $notice + "; the current one is {$p.rev}.";
        if ($r.purged) {
            $notice = $notice + " Its text was purged.";
        }
        $data = json.set($data, "/notice", json.scalar($notice));
    } elseif ($p.redirectTo != "") {
        $data = json.set(
            $data,
            "/notice",
            json.scalar("This page was moved: it sends readers on to " + $p.redirectTo + "."));
        $data = json.set($data, "/redirect", json.scalar(true));
    } elseif (redirectedFrom($w, $ctx, $name) != "") {
        $data = json.set(
            $data,
            "/notice",
            json.scalar("Redirected from " + redirectedFrom($w, $ctx, $name) + "."));
    }
    $data = json.set($data, "/editing", json.scalar(editingNotice($w, $ctx, $name)));
    def note as list of string init proposalNotice($w, $ctx, $name);
    $data = json.set($data, "/proposalNote", json.scalar($note[0]));
    $data = json.set($data, "/proposalUrl", json.scalar($note[1]));
    metrics.count($w.stats, "lore_page_views_total", {});
    sendPage($w, $ctx, 200, "page", withRights($w, $ctx, $data, $name));
}

# withQuery appends the request's query to `target`.
func withQuery(ctx as web.Context, target as string) as string {
    if (web.rawQuery($ctx) == "") {
        return $target;
    }
    return $target + "?" + web.rawQuery($ctx);
}

# redirectedFrom is the page `?from=` names when it is a redirect to `name`,
# else `""`: the notice never repeats an arbitrary query.
func redirectedFrom(w as Wiki, ctx as web.Context, name as string) as string {
    def raw as string init web.query($ctx, "from");
    if ($raw == "" or not names.isValid($raw)) {
        return "";
    }
    def from as string init names.normalize($raw);
    if (not store.hasPage($w.st, $from) or store.page($w.st, $from).redirectTo != $name) {
        return "";
    }
    return $from;
}

# editingNotice says who else has the page's edit form open: by name to a
# signed-in reader, without names to anyone else.
func editingNotice(w as Wiki, ctx as web.Context, name as string) as string {
    def me as string init who($w, $ctx).user;
    def parts as list of string;
    for (def e in store.editors($w.st, $name)) {
        if ($e.user != $me) {
            $parts[] = $e.user + " (since " + $e.since[11..16] + " UTC)";
        }
    }
    if (len($parts) == 0) {
        return "";
    }
    if ($me == "") {
        return "This page is being edited.";
    }
    if (len($parts) == 1) {
        return $parts[0] + " is editing this page.";
    }
    return strings.join($parts, ", ") + " are editing this page.";
}

# pageName reads `*name` and answers for a name that is no page name (400) or
# not written the canonical way (a redirect to the way it is, the query kept).
# It returns the name, or `""` when it has answered.
func pageName(w as Wiki, ctx as web.Context, route as string) as string {
    def raw as string init web.param($ctx, "name");
    if (not names.isValid($raw)) {
        sendError($w, $ctx, 400, "Not a page name", "\"" + $raw + "\" cannot be a page name.");
        return "";
    }
    def name as string init names.normalize($raw);
    if ($raw != names.slug($name)) {
        def target as string init $w.site.root + $route + "/" + names.urlPath($name);
        if (web.rawQuery($ctx) != "") {
            $target = $target + "?" + web.rawQuery($ctx);
        }
        web.redirect($ctx, 301, $target);
        return "";
    }
    return $name;
}

func allPages(w as Wiki, ctx as web.Context) as null {
    # `prefix`: one folder's pages, as a tree.
    def raw as string init web.query($ctx, "prefix");
    def within as string init "";
    if ($raw != "" and names.isValid(strings.trimRightSet($raw, "/"))) {
        $within = perm.prefix(strings.trimRightSet($raw, "/") + "/");
    }
    def items as list of view.Item;
    for (def p in store.pages($w.st)) {
        if ($p.deleted or not perm.covers($within, $p.name)) {
            continue;
        }
        def depth as int init strings.count($p.name, "/") - strings.count($within, "/");
        def it as view.Item init view.Item{
            url: view.pageUrl($w.site, $p.name),
            label: $p.name,
            note: "",
            class: ""
        };
        if ($within != "") {
            $it.label = $p.name[len($within)..];
            $it.class = "lore-depth-{$depth}";
            if ($depth > 4) {
                $it.class = "lore-depth-4";
            }
        }
        if ($p.redirectTo != "") {
            $it.url = $it.url + "?redirect=no";
            $it.note = "moved to " + $p.redirectTo;
        }
        $items[] = $it;
    }
    def heading as string init "All pages";
    if ($within != "") {
        $heading = "Pages in " + $within;
    }
    sendPage($w, $ctx, 200, "list", view.listData($w.site, $heading, "", $items, "No pages yet."));
}

func missingPages(w as Wiki, ctx as web.Context) as null {
    def wanted as map of string to list of string;
    def all as map of string to list of string init store.links($w.st);
    for (def from in $all) {
        if (not cache.exists($w.cache, $from)) {
            continue;
        }
        for (def to2 in $all[$from]) {
            if (cache.exists($w.cache, $to2)) {
                continue;
            }
            if (not maps.has($wanted, $to2)) {
                $wanted[$to2] = [];
            }
            $wanted[$to2][] = $from;
        }
    }
    def items as list of view.Item;
    for (def n in lists.sort(maps.keys($wanted))) {
        def from as list of string init lists.sort($wanted[$n]);
        $items[] = view.Item{
            url: view.pageUrl($w.site, $n),
            label: $n,
            note: "linked from " + strings.join($from, ", "),
            class: links.MISSING_CLASS
        };
    }
    sendPage(
        $w,
        $ctx,
        200,
        "list",
        view.listData(
            $w.site,
            "Missing pages",
            "Pages that are linked to but do not exist.",
            $items,
            "No page is missing."));
}

# history answers `/history/NAME`: every revision, newest first, with who
# saved each for a signed-in reader only.
func history(w as Wiki, ctx as web.Context, name as string) as null {
    if (not store.hasPage($w.st, $name)) {
        sendPage(
            $w,
            $ctx,
            404,
            "missing",
            withRights($w, $ctx, missingData($w, $ctx, $name), $name));
        return;
    }
    def lines as list of store.HistoryLine init store.history($w.st, $name);
    def authors as bool init who($w, $ctx).user != "";
    def rows as list of view.HistoryRow;
    for (def i in 0..len($lines)) {
        def l as store.HistoryLine init $lines[$i];
        def before as int init 0;
        if ($i + 1 < len($lines)) {
            $before = $lines[$i + 1].size;
        }
        def r as view.HistoryRow init view.HistoryRow{
            rev: $l.rev,
            when: $l.createdAt,
                 author: "",
                 via: "",
                 comment: $l.comment,
                 format: $l.format,
                 size: $l.size,
                 delta: $l.size - $before,
                 purged: $l.purged
        };
        if ($authors) {
            $r.author = $l.author;
            if ($l.via != "web") {
                $r.via = $l.via;
            }
        }
        $rows[] = $r;
    }
    sendPage(
        $w,
        $ctx,
        200,
        "history",
        withRights(
            $w,
            $ctx,
            view.historyData(
                $w.site,
                $name,
                $rows,
                $authors,
                store.page($w.st, $name).rev,
                isAdmin($w, who($w, $ctx))),
            $name));
}

# --- editing ------------------------------------------------------------------

# signedIn sends a reader who is not signed in to the sign-in form, and
# reports whether they are signed in.
func signedIn(w as Wiki, ctx as web.Context) as bool {
    if (who($w, $ctx).user != "") {
        return true;
    }
    toSignIn($w, $ctx);
    return false;
}

# allowedTo answers 403 when the reader may not do `what` to a page (`save`,
# or `change`: move, delete, restore) and reports whether they may.
func allowedTo(w as Wiki, ctx as web.Context, what as string, name as string) as bool {
    def r as perm.Rules init store.rules($w.st);
    def why as string init ops.whyNotChange($r, actor($w, $ctx), $name);
    if ($what == "save") {
        $why = ops.whyNotSave($r, actor($w, $ctx), $name);
    }
    # Writing is saving or proposing: the edit form offers what is allowed.
    if ($what == "write") {
        $why = ops.whyNotSave($r, actor($w, $ctx), $name);
        if (perm.holds($r, actor($w, $ctx).groups, "propose", $name)) {
            $why = "";
        }
    }
    if ($why == "") {
        return true;
    }
    sendError($w, $ctx, 403, "Not allowed", $why);
    return false;
}

# refused answers a write `ops` refused for want of a permission, and reports
# whether it did.
func refused(w as Wiki, ctx as web.Context, e as Error) as bool {
    if ($e.kind != "forbidden") {
        return false;
    }
    sendError($w, $ctx, 403, "Not allowed", $e.message);
    return true;
}

# editForm answers `GET /edit/NAME`: the current text, or an empty one for a
# new page.
func editForm(w as Wiki, ctx as web.Context, name as string) as null {
    def e as view.Edit;
    $e.name = $name;
    $e.format = $w.defaultFormat;
    $e.creating = true;
    if (store.hasPage($w.st, $name)) {
        def p as store.Page init store.page($w.st, $name);
        $e.baseRev = $p.rev;
        if (not $p.deleted) {
            def r as store.Revision init store.revision($w.st, $name, $p.rev);
            $e.creating = false;
            $e.format = $r.format;
            $e.body = $r.body;
        }
    }
    ensureVisit($w, $ctx);
    store.editing($w.st, $name, who($w, $ctx).user, EDIT_SECONDS);
    sendEdit($w, $ctx, 200, $e);
}

# sendEdit answers with the edit form, saying who else has it open.
func sendEdit(w as Wiki, ctx as web.Context, status as int, e as view.Edit) as null {
    def out as view.Edit init $e;
    $out.editing = editingNotice($w, $ctx, $e.name);
    if ($out.action == "") {
        $out.buttons = editButtons($w, $ctx, $out);
    }
    sendPage($w, $ctx, $status, "edit", view.editData($w.site, $out));
}

# editButtons are the edit form's buttons for this reader: Save (or Save
# anyway) where they may save, Save draft and Ask for review where they may
# propose.
func editButtons(w as Wiki, ctx as web.Context, e as view.Edit) as list of view.Button {
    def me as ops.Who init actor($w, $ctx);
    def r as perm.Rules init store.rules($w.st);
    def out as list of view.Button;
    if (ops.whyNotSave($r, $me, $e.name) == "") {
        if ($e.saveAnyway) {
            $out[] = view.Button{value: "save-anyway", label: "Save anyway"};
        } else {
            $out[] = view.Button{value: "save", label: "Save"};
        }
    }
    if (perm.holds($r, $me.groups, "propose", $e.name)) {
        $out[] = view.Button{value: "draft", label: "Save draft"};
        $out[] = view.Button{value: "ask", label: "Ask for review"};
    }
    return $out;
}

# formStep answers the steps that save nothing, the same in the edit form and
# a proposal's: a format switch (the text converted, what is lost listed) and
# a preview. It reports whether it answered.
func formStep(
    w as Wiki,
    e as view.Edit,
    textFormat as string,
    action as string,
    answer as func(view.Edit) as null) as bool {
    def out as view.Edit init $e;
    if ($e.format != $textFormat) {
        def c as markup.Converted init markup.convert($textFormat, $e.format, $e.body);
        $out.body = $c.text;
        $out.losses = $c.losses;
        $out.notice = "The text is converted from " + $textFormat + " to " + $e.format +
            ". Nothing is saved yet.";
        $answer($out);
        return true;
    }
    if ($action == "preview") {
        $out.problems = markup.check($e.format, $e.body);
        $out.previewHtml = renderText($w, $e.format, $e.body, $e.name);
        $out.saveAnyway = len($out.problems) > 0;
        $answer($out);
        return true;
    }
    return false;
}

# posted reads the edit form.
func posted(ctx as web.Context, name as string) as view.Edit {
    def f as map of string to string init web.form($ctx);
    def get as func(string) as string init func(k as string) as string {
        if (maps.has($f, $k)) {
            return $f[$k];
        }
        return "";
    };
    def e as view.Edit;
    $e.name = $name;
    $e.body = strings.replace($get("body"), "\r\n", "\n");
    $e.format = $get("format");
    $e.comment = strings.trim($get("comment"));
    if (len($e.comment) > MAX_COMMENT) {
        $e.comment = $e.comment[..MAX_COMMENT];
    }
    def base as string init $get("base_rev");
    if (regex.matches('^[0-9]{1,10}$', $base)) {
        $e.baseRev = convert.toInt($base);
    } else {
        $e.baseRev = -1;
    }
    return $e;
}

# conflict answers a save on a stale base: nothing is saved; the editor's text
# stays in the form, now based on the current revision, with the current text
# beside it.
func conflict(w as Wiki, ctx as web.Context, e as view.Edit) as null {
    def p as store.Page init store.page($w.st, $e.name);
    def r as store.Revision init store.revision($w.st, $e.name, $p.rev);
    def out as view.Edit init $e;
    $out.baseRev = $p.rev;
    $out.creating = false;
    $out.current = $r.body;
    $out.currentRev = $p.rev;
    $out.currentAuthor = $r.author;
    $out.notice = $e.name + " was saved by " + $r.author + " (revision {$p.rev}) after you " +
        "started; nothing was saved. Compare the texts, then save yours again to replace it.";
    sendEdit($w, $ctx, 409, $out);
}

# saveEdit answers `POST /edit/NAME`: a format switch, a preview, or a save.
func saveEdit(w as Wiki, ctx as web.Context, name as string) as null {
    def e as view.Edit init posted($ctx, $name);
    def textFormat as string init web.formValue($ctx, "text_format");
    def action as string init web.formValue($ctx, "action");
    if (not markup.isFormat($e.format) or not markup.isFormat($textFormat) or $e.baseRev < 0) {
        sendError($w, $ctx, 400, "Bad form", "The edit form was not filled in by lore.");
        return;
    }
    def exists as bool init store.hasPage($w.st, $name);
    def p as store.Page;
    if ($exists) {
        $p = store.page($w.st, $name);
    }
    $e.creating = not $exists or $p.deleted;
    def answer as func(view.Edit) as null init func(out as view.Edit) as null {
        sendEdit($w, $ctx, 200, $out);
    };
    if (formStep($w, $e, $textFormat, $action, $answer)) {
        return;
    }
    if ($action == "draft" or $action == "ask") {
        startProposal($w, $ctx, $e, $action);
        return;
    }
    $e.problems = markup.check($e.format, $e.body);
    if ($exists and $e.baseRev != $p.rev) {
        conflict($w, $ctx, $e);
        return;
    }
    if (not $exists and $e.baseRev != 0) {
        sendError($w, $ctx, 400, "Bad form", "The edit form was not filled in by lore.");
        return;
    }
    if (strings.trim($e.body) == "") {
        $e.notice = "A page needs some text; nothing was saved.";
        sendEdit($w, $ctx, 200, $e);
        return;
    }
    if ($exists and not $p.deleted) {
        def cur as store.Revision init store.revision($w.st, $name, $p.rev);
        if ($cur.body == $e.body and $cur.format == $e.format) {
            $e.notice = "Nothing changed, so nothing was saved.";
            sendEdit($w, $ctx, 200, $e);
            return;
        }
    }
    if (len($e.problems) > 0 and $action != "save-anyway") {
        $e.saveAnyway = true;
        $e.notice = "Nothing is saved yet: fix the problems, or save anyway.";
        sendEdit($w, $ctx, 200, $e);
        return;
    }
    def saved as store.Saved;
    def me as string init who($w, $ctx).user;
    try {
        $saved = ops.save(
            $w.st,
            actor($w, $ctx),
            $name,
            $e.format,
            $e.body,
            $e.comment,
            $e.baseRev);
    } catch (err) {
        if (refused($w, $ctx, $err)) {
            return;
        }
        if ($err.kind != "conflict" or not store.hasPage($w.st, $name)) {
            throw $err;
        }
        conflict($w, $ctx, $e);
        return;
    }
    store.leftEditing($w.st, $name, $me);
    done($w, $ctx, "saved", $name, $saved);
}

# startProposal answers "Save draft" and "Ask for review" in the edit form:
# the user's proposal for the page, from the form's base revision.
func startProposal(w as Wiki, ctx as web.Context, e as view.Edit, action as string) as null {
    def me as ops.Who init actor($w, $ctx);
    def id as int;
    try {
        $id = ops.draft($w.st, $me, $e.name, $e.format, $e.body, $e.comment, $e.baseRev);
        if ($action == "ask") {
            ops.setReview($w.st, $me, $id, true);
        }
    } catch (err) {
        if (refused($w, $ctx, $err)) {
            return;
        }
        throw $err;
    }
    store.leftEditing($w.st, $e.name, $me.user);
    web.redirect($ctx, 303, view.proposalUrl($w.site, $id) + "?saved=" + $action);
}

# --- proposals ------------------------------------------------------------------

# proposalOr loads the proposal `:id` names, when the reader may see it; else
# answers 404 and returns one with id 0.
func proposalOr(w as Wiki, ctx as web.Context) as store.Proposal {
    def none as store.Proposal;
    def raw as string init web.param($ctx, "id");
    if (not regex.matches('^[1-9][0-9]{0,9}$', $raw)) {
        sendError($w, $ctx, 404, "No such proposal", "There is no proposal " + $raw + ".");
        return $none;
    }
    try {
        return ops.see($w.st, actor($w, $ctx), convert.toInt($raw));
    } catch (e) {
        if ($e.kind != "notfound") {
            throw $e;
        }
    }
    sendError($w, $ctx, 404, "No such proposal", "There is no proposal " + $raw + " for you.");
    return $none;
}

# savedNotice says what the last action on a proposal did.
func savedNotice(what as string) as string {
    match ($what) {
        when "draft" { return "Saved."; }
        when "ask" { return "Saved, and sent for review."; }
        when "withdraw" { return "Withdrawn from review: it is your draft again."; }
        when "rebase" { return "Saved, based on the current revision now."; }
        else { return ""; }
    }
}

# proposalForm answers with a proposal in the edit form: its buttons for this
# reader, and the current text beside it when the page changed since its base.
func proposalForm(
    w as Wiki,
    ctx as web.Context,
    status as int,
    p as store.Proposal,
    e as view.Edit) as null {
    def me as ops.Who init actor($w, $ctx);
    def r as perm.Rules init store.rules($w.st);
    def out as view.Edit init $e;
    $out.action = view.proposalUrl($w.site, $p.id);
    $out.baseRev = $p.baseRev;
    $out.creating = $p.baseRev == 0;
    if ($p.owner == $me.user) {
        $out.heading = "Your proposal for " + $p.page;
    } else {
        $out.heading = $p.page + ": a proposal by " + $p.owner;
    }
    if ($p.state == "review") {
        $out.heading = $out.heading + " (in review)";
    } else {
        $out.heading = $out.heading + " (draft)";
    }
    # The base is compared with the current revision, a deleting one too;
    # only a text is shown beside.
    def current as int init 0;
    def gone as bool init true;
    if (store.hasPage($w.st, $p.page)) {
        def page as store.Page init store.page($w.st, $p.page);
        $current = $page.rev;
        $gone = $page.deleted;
    }
    def stale as bool init $current != $p.baseRev;
    if ($stale and not $gone) {
        def cur as store.Revision init store.revision($w.st, $p.page, $current);
        $out.current = $cur.body;
        $out.currentRev = $current;
        $out.currentAuthor = $cur.author;
        def changed as string init "The page changed since this proposal: revision " +
            "{$p.baseRev} to " +
            "{$current}, by " + $cur.author + ". Compare the texts; Rebase takes the current " +
            "revision as the base and keeps your text.";
        if ($p.baseRev == 0) {
            $changed = "The page was created since this proposal (by " + $cur.author +
                "). Compare the texts; Rebase takes it as the base and keeps your text.";
        }
        if ($out.notice != "") {
            $out.notice = $out.notice + " " + $changed;
        } else {
            $out.notice = $changed;
        }
    }
    def buttons as list of view.Button;
    if (ops.mayEditProposal($r, $me, $p)) {
        def label as string init "Save draft";
        if ($p.owner != $me.user) {
            $label = "Save changes";
        }
        $buttons[] = view.Button{value: "draft", label: $label};
    }
    if ($p.owner == $me.user and $p.state == "draft") {
        $buttons[] = view.Button{value: "ask", label: "Ask for review"};
    }
    if ($p.owner == $me.user and $p.state == "review") {
        $buttons[] = view.Button{value: "withdraw", label: "Withdraw from review"};
    }
    if ($stale and ops.mayEditProposal($r, $me, $p)) {
        $buttons[] = view.Button{value: "rebase", label: "Rebase"};
    }
    if (ops.mayPublish($r, $me, $p)) {
        $buttons[] = view.Button{value: "publish", label: "Publish"};
    }
    if ($p.owner == $me.user or perm.holds($r, $me.groups, "admin", "")) {
        $buttons[] = view.Button{value: "discard", label: "Discard"};
    }
    $out.buttons = $buttons;
    ensureVisit($w, $ctx);
    sendEdit($w, $ctx, $status, $out);
}

# proposalEdit is a proposal as the form shows it.
func proposalEdit(p as store.Proposal) as view.Edit {
    def e as view.Edit;
    $e.name = $p.page;
    $e.format = $p.format;
    $e.body = $p.body;
    $e.comment = $p.comment;
    return $e;
}

func showProposal(w as Wiki, ctx as web.Context) as null {
    def p as store.Proposal init proposalOr($w, $ctx);
    if ($p.id == 0) {
        return;
    }
    def e as view.Edit init proposalEdit($p);
    $e.notice = savedNotice(web.query($ctx, "saved"));
    proposalForm($w, $ctx, 200, $p, $e);
}

# changeProposal answers `POST /proposals/ID`: a format switch or a preview,
# else the text saved and then the action: draft, ask, withdraw, rebase,
# publish, or discard (which saves nothing).
func changeProposal(w as Wiki, ctx as web.Context) as null {
    def p as store.Proposal init proposalOr($w, $ctx);
    if ($p.id == 0) {
        return;
    }
    def e as view.Edit init posted($ctx, $p.page);
    def textFormat as string init web.formValue($ctx, "text_format");
    def action as string init web.formValue($ctx, "action");
    if (not markup.isFormat($e.format) or not markup.isFormat($textFormat)) {
        sendError($w, $ctx, 400, "Bad form", "The form was not filled in by lore.");
        return;
    }
    def answer as func(view.Edit) as null init func(out as view.Edit) as null {
        proposalForm($w, $ctx, 200, $p, $out);
    };
    if (formStep($w, $e, $textFormat, $action, $answer)) {
        return;
    }
    def me as ops.Who init actor($w, $ctx);
    try {
        if ($action == "discard") {
            ops.discard($w.st, $me, $p.id);
            web.redirect($ctx, 303, view.pageUrl($w.site, $p.page));
            return;
        }
        ops.editProposal($w.st, $me, $p.id, $e.format, $e.body, $e.comment);
        match ($action) {
            when "ask" { ops.setReview($w.st, $me, $p.id, true); }
            when "withdraw" { ops.setReview($w.st, $me, $p.id, false); }
            when "rebase" { ops.rebase($w.st, $me, $p.id); }
            when "publish" {
                publishProposal($w, $ctx, $p.id, $e);
                return;
            }
            else { $action = "draft"; }
        }
    } catch (err) {
        if (refused($w, $ctx, $err)) {
            return;
        }
        throw $err;
    }
    web.redirect($ctx, 303, view.proposalUrl($w.site, $p.id) + "?saved=" + $action);
}

# publishProposal publishes a saved proposal; an outdated one is a conflict
# that shows both texts and keeps the proposal.
func publishProposal(w as Wiki, ctx as web.Context, id as int, e as view.Edit) as null {
    def saved as store.Saved;
    try {
        $saved = ops.publish($w.st, actor($w, $ctx), $id);
    } catch (err) {
        if ($err.kind != "conflict" and $err.kind != "value") {
            throw $err;
        }
        def out as view.Edit init $e;
        $out.notice = "Nothing was published: " + $err.message + ".";
        proposalForm($w, $ctx, 409, store.proposal($w.st, $id), $out);
        return;
    }
    done($w, $ctx, "published", $e.name, $saved);
}

# proposalsList answers `/proposals`: the reader's own, and those waiting for
# their review.
func proposalsList(w as Wiki, ctx as web.Context) as null {
    def me as ops.Who init actor($w, $ctx);
    def own as list of view.Item;
    for (def p in store.proposals($w.st, $me.user, "")) {
        def note as string init "draft";
        if ($p.state == "review") {
            $note = "in review";
        }
        if ($p.baseRev == 0) {
            $note = $note + ", a new page";
        } else {
            $note = $note + ", from revision {$p.baseRev}";
        }
        $own[] = view.Item{
            url: view.proposalUrl($w.site, $p.id),
            label: $p.page,
            note: $note,
            class: ""
        };
    }
    def waiting as list of view.Item;
    for (def p in ops.toReview($w.st, $me)) {
        $waiting[] = view.Item{
            url: view.proposalUrl($w.site, $p.id),
            label: $p.page,
            note: "by " + $p.owner + ", " + $p.updatedAt,
            class: ""
        };
    }
    sendPage($w, $ctx, 200, "proposals", view.proposalsData($w.site, $own, $waiting));
}

# proposalNotice tells the reader of a page about proposals for it: their own,
# or one waiting for their review. It returns the sentence and the link.
func proposalNotice(w as Wiki, ctx as web.Context, name as string) as list of string {
    def me as ops.Who init actor($w, $ctx);
    if ($me.user == "") {
        return ["", ""];
    }
    def mine as int init store.proposalOf($w.st, $name, $me.user);
    if ($mine != 0) {
        return ["You have a proposal for this page.", view.proposalUrl($w.site, $mine)];
    }
    def r as perm.Rules init store.rules($w.st);
    if (not perm.holds($r, $me.groups, "review", $name)) {
        return ["", ""];
    }
    for (def p in store.proposals($w.st, "", $name)) {
        return [
            "A proposal by " + $p.owner + " waits for review.",
            view.proposalUrl($w.site, $p.id)
        ];
    }
    return ["", ""];
}

# done waits for the cache task to see an edit, logs it and sends the editor
# to the page.
func done(
    w as Wiki,
    ctx as web.Context,
    what as string,
    name as string,
    saved as store.Saved) as null {
    if (not cache.seen($w.cache, $saved.changeId)) {
        log.warn($w.logger, "the cache task is behind", {"change": "{$saved.changeId}"});
    }
    log.info($w.logger, $what, {"page": $name, "rev": "{$saved.rev}"});
    web.redirect($ctx, 303, view.pageUrl($w.site, $name));
}

# formInt reads a form field holding a revision number, -1 when it holds none.
func formInt(ctx as web.Context, field as string) as int {
    def v as string init web.formValue($ctx, $field);
    if (not regex.matches('^[0-9]{1,10}$', $v)) {
        return -1;
    }
    return convert.toInt($v);
}

# commentOf reads the form's comment, trimmed and cut to MAX_COMMENT.
func commentOf(ctx as web.Context) as string {
    def c as string init strings.trim(web.formValue($ctx, "comment"));
    if (len($c) > MAX_COMMENT) {
        return $c[..MAX_COMMENT];
    }
    return $c;
}

# livePage answers for a page that is missing, deleted or a redirect, where
# moving or deleting makes no sense, and reports whether it is a live page.
func livePage(w as Wiki, ctx as web.Context, name as string) as bool {
    if (store.hasPage($w.st, $name)) {
        def p as store.Page init store.page($w.st, $name);
        if (not $p.deleted and $p.redirectTo == "") {
            return true;
        }
    }
    sendError($w, $ctx, 404, "No such page", "There is no page " + $name + " to move or delete.");
    return false;
}

# stale answers an edit made from a revision that is no longer the current one.
func stale(w as Wiki, ctx as web.Context, name as string) as null {
    sendError(
        $w,
        $ctx,
        409,
        "The page changed",
        $name + " was saved since you opened the form; nothing was done. Look at the page " +
            "again, then try once more.");
}

func moveForm(w as Wiki, ctx as web.Context, name as string) as null {
    if (livePage($w, $ctx, $name)) {
        ensureVisit($w, $ctx);
        def p as store.Page init store.page($w.st, $name);
        sendPage($w, $ctx, 200, "move", moveData($w, $name, $p.rev, $name, ""));
    }
}

# moveData is the move form's data, with how many subpages and linking pages
# it may take along.
func moveData(
    w as Wiki,
    name as string,
    base as int,
    target as string,
    message as string) as json.Value {
    def subs as int init 0;
    for (def p in store.pagesUnder($w.st, $name)) {
        if ($p != $name and cache.exists($w.cache, $p)) {
            $subs = $subs + 1;
        }
    }
    return view.moveData(
        $w.site,
        $name,
        $base,
        $target,
        $message,
        $subs,
        len(store.linkingTo($w.st, $name)));
}

func movePage(w as Wiki, ctx as web.Context, name as string) as null {
    if (not livePage($w, $ctx, $name)) {
        return;
    }
    def target as string init strings.trim(web.formValue($ctx, "to"));
    def base as int init formInt($ctx, "base_rev");
    def message as string init "";
    if (not names.isValid($target)) {
        $message = "\"" + $target + "\" cannot be a page name.";
    } elseif (names.normalize($target) == $name) {
        $message = "That is the page's name already.";
    }
    if ($message != "") {
        sendPage($w, $ctx, 200, "move", moveData($w, $name, $base, $target, $message));
        return;
    }
    def saved as store.Saved;
    try {
        $saved = ops.moveWith(
            $w.st,
            actor($w, $ctx),
            $name,
            $target,
            commentOf($ctx),
            $base,
            ops.MoveOptions{
                subpages: web.formValue($ctx, "subpages") == "1",
                rewriteLinks: web.formValue($ctx, "rewrite") == "1"
            }).saved;
    } catch (e) {
        if (refused($w, $ctx, $e)) {
            return;
        }
        if ($e.kind == "value") {
            sendPage($w, $ctx, 422, "move", moveData($w, $name, $base, $target, $e.message));
            return;
        }
        if ($e.kind != "conflict") {
            throw $e;
        }
        if (store.page($w.st, $name).rev != $base) {
            stale($w, $ctx, $name);
            return;
        }
        sendPage(
            $w,
            $ctx,
            409,
            "move",
            moveData(
                $w,
                $name,
                $base,
                $target,
                "There is a page called " + names.normalize($target) + " already."));
        return;
    }
    done($w, $ctx, "moved", names.normalize($target), $saved);
}

func deleteForm(w as Wiki, ctx as web.Context, name as string) as null {
    if (livePage($w, $ctx, $name)) {
        ensureVisit($w, $ctx);
        def p as store.Page init store.page($w.st, $name);
        sendPage(
            $w,
            $ctx,
            200,
            "delete",
            view.deleteData($w.site, $name, $p.rev, store.linkingTo($w.st, $name), ""));
    }
}

func deletePage(w as Wiki, ctx as web.Context, name as string) as null {
    if (not livePage($w, $ctx, $name)) {
        return;
    }
    def saved as store.Saved;
    try {
        $saved = ops.remove(
            $w.st,
            actor($w, $ctx),
            $name,
            commentOf($ctx),
            formInt($ctx, "base_rev"));
    } catch (e) {
        if (refused($w, $ctx, $e)) {
            return;
        }
        if ($e.kind != "conflict") {
            throw $e;
        }
        stale($w, $ctx, $name);
        return;
    }
    done($w, $ctx, "deleted", $name, $saved);
}

func restorePage(w as Wiki, ctx as web.Context, name as string) as null {
    def rev as int init formInt($ctx, "rev");
    def base as int init formInt($ctx, "base_rev");
    if (not store.hasPage($w.st, $name) or $rev < 1 or $base < 1) {
        sendError($w, $ctx, 400, "Bad form", "The restore form was not filled in by lore.");
        return;
    }
    def saved as store.Saved;
    try {
        $saved = ops.restore($w.st, actor($w, $ctx), $name, $rev, $base);
    } catch (e) {
        if (refused($w, $ctx, $e)) {
            return;
        }
        if ($e.kind == "conflict") {
            stale($w, $ctx, $name);
            return;
        }
        if ($e.kind == "value" or $e.kind == "notfound") {
            sendError($w, $ctx, 409, "Nothing to restore", $e.message + ".");
            return;
        }
        throw $e;
    }
    done($w, $ctx, "restored", $name, $saved);
}

# presence answers the edit form's heartbeat: `leave=1` ends the record, else
# it is renewed; the answer says who else is editing.
func presence(w as Wiki, ctx as web.Context, name as string) as null {
    def me as string init who($w, $ctx).user;
    if (web.formValue($ctx, "leave") == "1") {
        store.leftEditing($w.st, $name, $me);
    } else {
        store.editing($w.st, $name, $me, HEARTBEAT_SECONDS);
    }
    web.sendJson($ctx, 200, json.map({"editing": editingNotice($w, $ctx, $name)}));
}

# missingData is a missing page's data; for a name with an extension the
# page offers to upload the file it names.
func missingData(w as Wiki, ctx as web.Context, name as string) as json.Value {
    def d as json.Value init view.missingData($w.site, $name);
    if (files.looksLikeFile($name)) {
        $d = json.set($d, "/uploadUrl", json.scalar(view.actionUrl($w.site, "upload", $name)));
    }
    return $d;
}

# fileView is a file page's file as the page shows it.
func fileView(
    w as Wiki,
    ctx as web.Context,
    name as string,
    rev as int,
    current as bool) as view.FileView {
    def f as store.File init store.file($w.st, $name, $rev);
    def url as string init $w.site.root + "file/" + names.urlPath($name);
    if (not $current) {
        $url = $url + "?rev={$rev}";
    }
    def upload as string init "";
    if ($current and who($w, $ctx).user != "" and
        ops.whyNotSave(store.rules($w.st), actor($w, $ctx), $name) == "") {
        $upload = view.actionUrl($w.site, "upload", $name);
    }
    return view.FileView{
        url: $url,
        contentType: $f.contentType,
        size: $f.size,
        width: $f.width,
        height: $f.height,
        image: files.isImage($f.contentType),
        uploadUrl: $upload
    };
}

# serveFile is GET /file/NAME[?rev=N]: a file page's bytes, inline when a
# browser shows the type without running anything, else a download.
func serveFile(w as Wiki, ctx as web.Context, name as string) as null {
    def rev as int init 0;
    def asked as string init web.query($ctx, "rev");
    if (regex.matches('^[1-9][0-9]{0,9}$', $asked)) {
        $rev = convert.toInt($asked);
    }
    if (not cache.isFile($w.cache, $name)) {
        sendError($w, $ctx, 404, "No such file", "There is no file " + $name + ".");
        return;
    }
    def f as store.File init store.file($w.st, $name, $rev);
    if ($f.rev == 0) {
        sendError($w, $ctx, 404, "No such file", "That revision of " + $name + " has no file.");
        return;
    }
    def leaf as string init regex.replace('[^A-Za-z0-9._-]', path.base(names.slug($name)), "_");
    web.setHeader($ctx, "Content-Type", $f.contentType);
    web.setHeader($ctx, "X-Content-Type-Options", "nosniff");
    if (files.inline($f.contentType)) {
        web.setHeader($ctx, "Content-Disposition", "inline; filename=\"" + $leaf + "\"");
    } else {
        # A type that could run (HTML, SVG, a script) is never shown here.
        web.setHeader($ctx, "Content-Disposition", "attachment; filename=\"" + $leaf + "\"");
        web.setHeader($ctx, "Content-Security-Policy", "sandbox; default-src 'none'");
    }
    web.setHeader($ctx, "Cache-Control", "private, no-cache");
    if (web.etag($ctx, $f.sha256)) {
        return;
    }
    httpd.respond($ctx.req, 200, $f.data);
}

# uploadForm is GET /upload[/NAME].
func uploadForm(
    w as Wiki,
    ctx as web.Context,
    name as string,
    status as int,
    message as string) as null {
    def base as int init 0;
    if ($name != "" and store.hasPage($w.st, $name)) {
        $base = store.page($w.st, $name).rev;
    }
    ensureVisit($w, $ctx);
    sendPage(
        $w,
        $ctx,
        $status,
        "upload",
        view.uploadData($w.site, $name, $base, $w.maxFileBytes // 1048576, $message));
}

# uploadFile is POST /upload[/NAME]: a multipart form with `file`, `comment`,
# `base_rev` (and `name` when the address names none).
func uploadFile(w as Wiki, ctx as web.Context, named as string) as null {
    def fields as map of string to string;
    def data as bytes;
    def sent as bool;
    def parts as list of formdata.Part;
    try {
        $parts = web.multipartForm($ctx);
    } catch (e) {
        if ($e.kind == "limit") {
            uploadForm($w, $ctx, $named, 413, "The file is larger than the wiki takes.");
            return;
        }
        throw $e;
    }
    for (def part in $parts) {
        if (formdata.isFile($part)) {
            if ($part.name == "file") {
                $data = $part.data;
                $sent = true;
            }
        } else {
            $fields[$part.name] = formdata.text($part);
        }
    }
    def name as string init $named;
    if ($name == "") {
        def raw as string init "";
        if (maps.has($fields, "name")) {
            $raw = strings.trim($fields["name"]);
        }
        if (not names.isValid($raw)) {
            uploadForm($w, $ctx, "", 422, "\"" + $raw + "\" cannot be a file's name.");
            return;
        }
        $name = names.normalize($raw);
    }
    if (not $sent) {
        uploadForm($w, $ctx, $named, 422, "Choose a file to upload.");
        return;
    }
    def base as int init 0;
    if (maps.has($fields, "base_rev") and regex.matches('^[0-9]{1,10}$', $fields["base_rev"])) {
        $base = convert.toInt($fields["base_rev"]);
    }
    def comment as string init "";
    if (maps.has($fields, "comment")) {
        $comment = strings.trim($fields["comment"]);
    }
    if ($base == 0 and store.hasPage($w.st, $name) and not store.page($w.st, $name).deleted) {
        uploadForm($w, $ctx, $named, 409, "There is a page called " + $name + " already.");
        return;
    }
    def saved as store.Saved;
    try {
        $saved = ops.upload(
            $w.st,
            actor($w, $ctx),
            $name,
            $data,
            $comment,
            $base,
            $w.maxFileBytes,
            $w.stripMetadata);
    } catch (e) {
        if (refused($w, $ctx, $e)) {
            return;
        }
        if ($e.kind == "value" or $e.kind == "conflict") {
            uploadForm($w, $ctx, $named, 422, $e.message);
            return;
        }
        throw $e;
    }
    done($w, $ctx, "uploaded", $name, $saved);
}

# livePreview is POST /preview/NAME from the edit form while its text is
# typed: the text rendered in its own format, and the reader's diagnostics.
func livePreview(w as Wiki, ctx as web.Context) as null {
    def me as Who init who($w, $ctx);
    if ($me.user == "") {
        web.sendJson($ctx, 401, json.map({"error": "sign in first"}));
        return;
    }
    def raw as string init web.param($ctx, "name");
    if (not names.isValid($raw)) {
        web.sendJson($ctx, 400, json.map({"error": "no page name"}));
        return;
    }
    def wait as int init auth.previewWait($w.auth, "user:" + $me.user);
    if ($wait > 0) {
        web.setHeader($ctx, "Retry-After", "{$wait}");
        web.sendJson($ctx, 429, json.map({"error": "too many previews"}));
        return;
    }
    def format as string init web.formValue($ctx, "format");
    if (not markup.isFormat($format)) {
        web.sendJson($ctx, 400, json.map({"error": "no format"}));
        return;
    }
    def text as string init web.formValue($ctx, "body");
    def out as json.Value init json.map({
        "html": renderText($w, $format, $text, names.normalize($raw))
    });
    $out = json.set($out, "/problems", json.list(view.scalars(markup.check($format, $text))));
    web.sendJson($ctx, 200, $out);
}

# sizeDelta is a change's size against the revision before, signed; `""` when
# there is none.
func sizeDelta(w as Wiki, r as store.Recent) as string {
    if ($r.rev < 2) {
        return "";
    }
    def before as int;
    try {
        $before = len(encoding.encode("utf-8", store.revision($w.st, $r.page, $r.rev - 1).body));
    } catch (e) {
        if ($e.kind != "notfound") {
            throw $e;
        }
        return "";
    }
    def d as int init $r.size - $before;
    if ($d > 0) {
        return "+{$d}";
    }
    return "{$d}";
}

# recentRows are the latest changes as the recent changes page shows them.
func recentRows(w as Wiki, authors as bool) as list of view.RecentRow {
    def out as list of view.RecentRow;
    for (def r in store.recent($w.st, RECENT)) {
        def delta as string init sizeDelta($w, $r);
        def row as view.RecentRow init view.RecentRow{
            page: $r.page,
            rev: $r.rev,
            when: $r.createdAt,
                 author: "",
                 comment: $r.comment,
                 delta: $delta
        };
        if ($authors) {
            $row.author = $r.author;
        }
        $out[] = $row;
    }
    return $out;
}

func recentPage(w as Wiki, ctx as web.Context) as null {
    def authors as bool init who($w, $ctx).user != "";
    sendPage(
        $w,
        $ctx,
        200,
        "recent",
        view.recentData($w.site, recentRows($w, $authors), $authors, $w.baseUrl != ""));
}

# recentFeed answers `/recent.xml`: the recent changes as an Atom feed, with
# no names (a feed is public; its author is the wiki's host), for a wiki whose
# `base_url` is set.
func recentFeed(w as Wiki, ctx as web.Context) as null {
    if ($w.baseUrl == "") {
        sendError($w, $ctx, 404, "No feed", "The feed needs base_url in lore.toml.");
        return;
    }
    def base as string init strings.trimRightSet($w.baseUrl, "/");
    def f as feed.Feed init feed.feed(
        "Recent changes",
        $base + view.pageUrl($w.site, $w.site.frontPage));
    # Atom wants an author; the feed names no editor, so the wiki is it.
    $f = feed.feedAuthor($f, regex.replace('^[a-z]+://', $base, ""));
    def entries as list of feed.Entry;
    def newest as string init "";
    for (def r in recentRows($w, false)) {
        if ($newest == "") {
            $newest = $r.when;
        }
        def link as string init $base + view.pageUrl($w.site, $r.page) + "?rev={$r.rev}";
        def e as feed.Entry init feed.entry($r.page + ", revision {$r.rev}", $link);
        $e = feed.entryId($e, $link);
        $e = feed.entryUpdated($e, time.fromIso($r.when));
        if ($r.comment != "") {
            $e = feed.entrySummary($e, $r.comment);
        }
        $entries[] = $e;
    }
    if ($newest != "") {
        $f = feed.feedUpdated($f, time.fromIso($newest));
    }
    $f = feed.addAll($f, $entries);
    web.setHeader($ctx, "Content-Type", "application/atom+xml; charset=utf-8");
    web.respond($ctx, 200, feed.build("atom", $f));
}

# keptText answers a POST whose session ended (or whose form is stale) when it
# carried a page's text: the text comes back in a fresh form instead of being
# lost.
func keptText(w as Wiki, ctx as web.Context) as null {
    def raw as string init strings.trimPrefix(web.path($ctx), $w.site.root + "edit/");
    def name as string init $w.site.frontPage;
    if (names.isValid(uri.decode($raw))) {
        $name = names.normalize(uri.decode($raw));
    }
    def e as view.Edit init posted($ctx, $name);
    if (not markup.isFormat($e.format)) {
        $e.format = $w.defaultFormat;
    }
    if ($e.baseRev < 0) {
        $e.baseRev = 0;
    }
    $e.notice = "Your sign-in ended before the save, so nothing was saved. Your text is " +
        "below: sign in (in another tab, to keep this one), then save again.";
    ensureVisit($w, $ctx);
    sendEdit($w, $ctx, 403, $e);
}

# --- signing in -----------------------------------------------------------------

func loginForm(w as Wiki, ctx as web.Context) as null {
    def next as string init localTarget($w, web.query($ctx, "next"));
    if (who($w, $ctx).user != "") {
        web.redirect($ctx, 303, $next);
        return;
    }
    if ($w.oidc.on) {
        oidcBegin($w, $ctx, $next);
        return;
    }
    if ($w.sso.on) {
        # The proxy asks for sign-in on /login; a request that reaches lore
        # without a user came through a proxy that does not.
        sendError(
            $w,
            $ctx,
            403,
            "Sign in through the portal",
            "This wiki's sign-in portal did not name you. The proxy in front of lore must " +
                "ask for sign-in on /login.");
        return;
    }
    ensureVisit($w, $ctx);
    sendPage($w, $ctx, 200, "login", view.loginData($w.site, $next, "", ""));
}

/** How long a sign-in at the provider may take, in seconds. */
export def const OIDC_PENDING_SECONDS as int init 600;

# oidcBegin sends the reader to the provider, keeping what the callback
# checks under the request's state.
func oidcBegin(w as Wiki, ctx as web.Context, next as string) as null {
    def nonce as string init auth.newToken();
    def p as oidc.Pending init oidc.begin($w.oidcProvider, $w.oidc, $nonce);
    def kept as json.Value init json.map({
        "verifier": $p.verifier,
        "nonce": $p.nonce,
        "next": $next
    });
    kv.set($w.oidcPending, "state:" + $p.state, json.encode($kept), OIDC_PENDING_SECONDS);
    web.redirect($ctx, 303, $p.url);
}

# oidcCallback is GET /oidc/callback: the provider's answer, the reader
# signed in when the ID token checks.
func oidcCallback(w as Wiki, ctx as web.Context) as null {
    if (not $w.oidc.on) {
        sendError($w, $ctx, 404, "Not found", "This wiki signs in without OpenID Connect.");
        return;
    }
    if (web.query($ctx, "error") != "") {
        sendError(
            $w,
            $ctx,
            403,
            "Not signed in",
            "The sign-in provider answered: " + web.query($ctx, "error") + ".");
        return;
    }
    def state as string init web.query($ctx, "state");
    def key as string init "state:" + $state;
    if ($state == "" or not kv.has($w.oidcPending, $key)) {
        sendError($w, $ctx, 403, "The sign-in has expired", "Sign in again.");
        return;
    }
    def kept as json.Value init json.decode(kv.get($w.oidcPending, $key));
    # One answer per sign-in.
    kv.delete($w.oidcPending, $key);
    def pending as oidc.Pending init oidc.Pending{
        url: "",
        state: $state,
        verifier: json.asString($kept, "/verifier"),
        nonce: json.asString($kept, "/nonce")
    };
    def id as oidc.Identity init oidc.finish(
        $w.oidcProvider,
        $w.oidc,
        $pending,
        web.query($ctx, "code"));
    if ($id.refused != "") {
        metrics.count($w.stats, "lore_sign_ins_total", {"result": "failed"});
        log.warn($w.logger, "oidc sign-in refused", {"why": $id.refused});
        sendError(
            $w,
            $ctx,
            403,
            "Not signed in",
            "The sign-in could not be checked: " + $id.refused + ".");
        return;
    }
    store.ssoSeen($w.st, $id.user, $id.email, $id.groups);
    metrics.count($w.stats, "lore_sign_ins_total", {"result": "ok"});
    def v as auth.Visit init auth.signIn($w.auth, who($w, $ctx).visit, $id.user);
    setSession($ctx, $v);
    web.redirect($ctx, 303, localTarget($w, json.asString($kept, "/next")));
}

func login(w as Wiki, ctx as web.Context) as null {
    def name as string init strings.lower(strings.trim(web.formValue($ctx, "name")));
    def pw as string init web.formValue($ctx, "password");
    def next as string init localTarget($w, web.formValue($ctx, "next"));
    def address as string init web.remoteHost($ctx);
    def wait as int init auth.lockedFor($w.auth, $name, $address);
    if ($wait > 0) {
        metrics.count($w.stats, "lore_sign_ins_total", {"result": "locked"});
        def minutes as int init math.ceil($wait / 60);
        web.setHeader($ctx, "Retry-After", "{$wait}");
        sendPage(
            $w,
            $ctx,
            429,
            "login",
            view.loginData(
                $w.site,
                $next,
                $name,
                "Too many failed sign-ins; try again in {$minutes} minutes."));
        log.warn($w.logger, "sign-in locked", {"user": $name, "address": $address});
        return;
    }
    def u as store.User;
    def known as bool init $name != "" and store.hasUser($w.st, $name);
    if ($known) {
        $u = store.user($w.st, $name);
    }
    def ok as bool;
    if ($known and $u.passwordHash != "") {
        $ok = auth.verify($pw, $u.passwordHash);
    } else {
        # The same work for a name that does not exist as for a wrong password.
        auth.verify($pw, $w.auth.dummyHash);
    }
    if (not $ok) {
        metrics.count($w.stats, "lore_sign_ins_total", {"result": "failed"});
        auth.failed($w.auth, $name, $address);
        log.info($w.logger, "sign-in failed", {"user": $name, "address": $address});
        sendPage(
            $w,
            $ctx,
            200,
            "login",
            view.loginData($w.site, $next, $name, "The name or the password is wrong."));
        return;
    }
    if (auth.needsRehash($u.passwordHash)) {
        store.setPassword($w.st, $name, auth.hash($pw), $u.mustChange);
    }
    store.signedIn($w.st, $name);
    metrics.count($w.stats, "lore_sign_ins_total", {"result": "ok"});
    def v as auth.Visit init auth.signIn($w.auth, who($w, $ctx).visit, $name);
    setSession($ctx, $v);
    log.info($w.logger, "signed in", {"user": $name});
    if ($u.mustChange) {
        $next = $w.site.root + "password";
    }
    web.redirect($ctx, 303, $next);
}

func logout(w as Wiki, ctx as web.Context) as null {
    def me as Who init who($w, $ctx);
    auth.signOut($w.auth, $me.visit);
    if ($w.oidc.on and $w.oidcProvider.endSession != "") {
        web.redirect(
            $ctx,
            303,
            $w.oidcProvider.endSession + "?client_id=" + uri.encode($w.oidc.clientId) +
                "&post_logout_redirect_uri=" + uri.encode($w.baseUrl));
        return;
    }
    if ($w.sso.on) {
        def target as string init $w.sso.logoutUrl;
        if ($target == "") {
            $target = $w.site.root;
        }
        web.redirect($ctx, 303, $target);
        return;
    }
    web.setCookie(
        $ctx,
        cookieName(),
        "",
        web.CookieOptions{
            path: "/",
            domain: "",
            maxAgeSec: -1,
            httpOnly: true,
            secure: cookieName() != "lore",
            sameSite: "Lax"
        });
    web.redirect($ctx, 303, $w.site.root);
}

# noPasswords answers 404 for the password routes in sso mode, where lore keeps
# no passwords, and reports whether it did.
func noPasswords(w as Wiki, ctx as web.Context) as bool {
    if (not external($w)) {
        return false;
    }
    sendError($w, $ctx, 404, "Not found", "Passwords are the sign-in portal's.");
    return true;
}

func passwordForm(w as Wiki, ctx as web.Context) as null {
    def me as Who init who($w, $ctx);
    if ($me.user == "") {
        toSignIn($w, $ctx);
        return;
    }
    sendPage(
        $w,
        $ctx,
        200,
        "password",
        view.passwordData($w.site, $me.mustChange, $w.rulesText, [], ""));
}

func changePassword(w as Wiki, ctx as web.Context) as null {
    def me as Who init who($w, $ctx);
    if ($me.user == "") {
        toSignIn($w, $ctx);
        return;
    }
    def current as string init web.formValue($ctx, "current");
    def fresh as string init web.formValue($ctx, "new");
    def problems as list of string;
    def u as store.User init store.user($w.st, $me.user);
    if (not auth.verify($current, $u.passwordHash)) {
        auth.failed($w.auth, $me.user, web.remoteHost($ctx));
        $problems[] = "the current password is wrong";
    } elseif ($fresh != web.formValue($ctx, "repeat")) {
        $problems[] = "the two new passwords differ";
    } elseif ($fresh == $current) {
        $problems[] = "is the current one";
    } else {
        $problems = auth.problems($w.rules, $fresh);
    }
    if (len($problems) > 0) {
        sendPage(
            $w,
            $ctx,
            200,
            "password",
            view.passwordData($w.site, $me.mustChange, $w.rulesText, $problems, ""));
        return;
    }
    store.setPassword($w.st, $me.user, auth.hash($fresh), false);
    def v as auth.Visit init auth.signIn($w.auth, $me.visit, $me.user);
    setSession($ctx, $v);
    $me.visit = $v;
    $me.mustChange = false;
    remember($ctx, $me);
    log.info($w.logger, "password changed", {"user": $me.user});
    sendPage(
        $w,
        $ctx,
        200,
        "password",
        view.passwordData($w.site, false, $w.rulesText, [], "Your password is changed."));
}

# strength answers `POST /password/strength` with an estimate for the
# change-password form; the password is never logged.
func strength(w as Wiki, ctx as web.Context) as null {
    if (not auth.strengthAllowed($w.auth, web.remoteHost($ctx))) {
        web.sendJson($ctx, 429, json.map({"error": "too many requests"}));
        return;
    }
    def s as password.Strength init password.complexity(web.formValue($ctx, "password"));
    def out as json.Value init json.map({"label": $s.label});
    web.sendJson($ctx, 200, json.set($out, "/bits", json.scalar(math.round($s.entropy))));
}

# --- search and backlinks -------------------------------------------------------

/** The longest search query read, in characters. */
export def const MAX_QUERY as int init 200;

# searchPage answers `/search?q=`: the form, and the results of the index the
# cache task keeps. Searches are counted per reader.
func searchPage(w as Wiki, ctx as web.Context) as null {
    def q as string init strings.trim(web.query($ctx, "q"));
    if (len($q) > MAX_QUERY) {
        $q = $q[..MAX_QUERY];
    }
    if ($q == "") {
        sendPage($w, $ctx, 200, "search", view.searchData($w.site, "", [], ""));
        return;
    }
    metrics.count($w.stats, "lore_searches_total", {"via": "web"});
    def reader as string init "addr:" + web.remoteHost($ctx);
    if (who($w, $ctx).user != "") {
        $reader = "user:" + who($w, $ctx).user;
    }
    def wait as int init auth.searchWait($w.auth, $reader);
    if ($wait > 0) {
        web.setHeader($ctx, "Retry-After", "{$wait}");
        sendPage(
            $w,
            $ctx,
            429,
            "search",
            view.searchData($w.site, $q, [], "Too many searches; try again in {$wait} seconds."));
        return;
    }
    # `prefix`: only the pages in one folder.
    def within as string init "";
    if (names.isValid(strings.trimRightSet(web.query($ctx, "prefix"), "/"))) {
        $within = perm.prefix(web.query($ctx, "prefix"));
    }
    def results as list of view.Result;
    for (def h in cache.find($w.cache, $q)) {
        if (perm.covers($within, $h.name)) {
            $results[] = view.Result{name: $h.name, title: $h.title, snippet: $h.snippet};
        }
    }
    def message as string init "";
    if (len($results) == 0) {
        $message = "No page holds every one of these words.";
        if ($within != "") {
            $message = "No page in " + $within + " holds every one of these words.";
        }
    }
    def data as json.Value init view.searchData($w.site, $q, $results, $message);
    $data = json.set($data, "/within", json.scalar($within));
    sendPage($w, $ctx, 200, "search", json.set($data, "/query", json.scalar($q)));
}

/** Each document format's media type. */
export def const MEDIA_TYPES as map of string to string init {
    "pdf": "application/pdf",
    "docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
    "odt": "application/vnd.oasis.opendocument.text"
};

# readerKey counts a reader: by user when signed in, else by address.
func readerKey(w as Wiki, ctx as web.Context) as string {
    def me as string init who($w, $ctx).user;
    if ($me != "") {
        return "user:" + $me;
    }
    return "addr:" + web.remoteHost($ctx);
}

# document answers `/pdf/NAME`, `/docx/NAME`, `/odt/NAME`: the page's current
# text as a document, to download.
func document(w as Wiki, ctx as web.Context, format as string, name as string) as null {
    if (not store.hasPage($w.st, $name) or store.page($w.st, $name).deleted or
        store.page($w.st, $name).redirectTo != "") {
        sendError($w, $ctx, 404, "No such page", "There is no page " + $name + ".");
        return;
    }
    def wait as int init auth.documentWait($w.auth, readerKey($w, $ctx));
    if ($wait > 0) {
        web.setHeader($ctx, "Retry-After", "{$wait}");
        sendError($w, $ctx, 429, "Too many documents", "Try again in {$wait} seconds.");
        return;
    }
    def p as store.Page init store.page($w.st, $name);
    def r as store.Revision init store.revision($w.st, $name, $p.rev);
    def page as ex.Page init ex.Page{
        name: $name,
        title: $p.title,
        rev: $p.rev,
        format: $r.format,
        body: $r.body,
        savedAt: $r.createdAt,
        editor: $r.author,
        authors: [],
        file: store.file($w.st, $name, $p.rev)
    };
    def look as books.Look init $w.look;
    $look.title = $p.title;
    $look.date = $r.createdAt;
    def tree as doctree.Node init books.pageTree($page, $w.baseUrl);
    $look.images = books.fileImages($w.st, $tree);
    def file as bytes init books.render($tree, $look, $format);
    def leaf as list of string init strings.split(names.slug($name), "/");
    web.setHeader($ctx, "Content-Type", MEDIA_TYPES[$format]);
    web.setHeader(
        $ctx,
        "Content-Disposition",
        "attachment; filename=\"" + regex.replace('[^A-Za-z0-9._-]', $leaf[len($leaf) - 1], "_") +
            "." + $format + "\"");
    httpd.respond($ctx.req, 200, $file);
}

# backlinksPage answers `/backlinks/NAME`: the pages that link to it.
func backlinksPage(w as Wiki, ctx as web.Context, name as string) as null {
    def items as list of view.Item;
    for (def n in cache.backlinks($w.cache, $name)) {
        $items[] = view.Item{url: view.pageUrl($w.site, $n), label: $n, note: "", class: ""};
    }
    sendPage(
        $w,
        $ctx,
        200,
        "list",
        view.listData(
            $w.site,
            "Pages that link to " + $name,
            "",
            $items,
            "No page links to " + $name + "."));
}

# --- groups and permissions -------------------------------------------------------

func groupsPage(w as Wiki, ctx as web.Context, status as int, message as string) as null {
    def me as Who init who($w, $ctx);
    def r as perm.Rules init store.rules($w.st);
    def rows as list of view.GroupRow;
    for (def g in store.groups($w.st)) {
        def row as view.GroupRow init view.GroupRow{
            name: $g.name,
            description: $g.description,
            members: $g.members,
            grants: []
        };
        for (def gr in $r.grants) {
            if ($gr.group == $g.name) {
                $row.grants[] = strings.join($gr.perms, ", ") + " on " + shownPrefix($gr.prefix);
            }
        }
        $rows[] = $row;
    }
    def policies as list of string;
    for (def p in store.policies($w.st)) {
        $policies[] = $p.review + " on " + shownPrefix($p.prefix);
    }
    sendPage(
        $w,
        $ctx,
        $status,
        "groups",
        view.groupsData(
            $w.site,
            $rows,
            $policies,
            perm.holds($r, $me.groups, "admin", ""),
            not external($w),
            $message));
}

# shownPrefix names a prefix for people: the whole wiki for `""`.
func shownPrefix(p as string) as string {
    if ($p == "") {
        return "the whole wiki";
    }
    return $p;
}

# groupsChange answers `POST /groups`: one change to groups, members, grants
# or policies, through `ops`, which checks who may make it.
func groupsChange(w as Wiki, ctx as web.Context) as null {
    def f as map of string to string init web.form($ctx);
    def get as func(string) as string init func(k as string) as string {
        if (maps.has($f, $k)) {
            return strings.trim($f[$k]);
        }
        return "";
    };
    def me as ops.Who init actor($w, $ctx);
    def group as string init strings.lower($get("group"));
    def outcome as string;
    try {
        match ($get("action")) {
            when "add-group" {
                ops.addGroup($w.st, $me, $group, $get("description"));
                $outcome = "Added the group " + $group + ".";
            }
            when "remove-group" {
                ops.removeGroup($w.st, $me, $group);
                $outcome = "Removed the group " + $group + ".";
            }
            when "add-member", "remove-member" {
                if (external($w)) {
                    throw Error{kind: "value", message: "the sign-in portal keeps the members"};
                }
                def user as string init strings.lower($get("user"));
                ops.setMember($w.st, $me, $group, $user, $get("action") == "add-member");
                $outcome = "Changed the members of " + $group + ".";
            }
            when "grant" {
                ops.grant($w.st, $me, $group, $get("prefix"), permList($get("perms")));
                $outcome = "Granted " + $group + " " + $get("perms") + ".";
            }
            when "revoke" {
                ops.revoke($w.st, $me, $group, $get("prefix"));
                $outcome = "Took back the grant of " + $group + ".";
            }
            when "policy" {
                ops.setPolicy($w.st, $me, $get("prefix"), $get("review"));
                $outcome = "Set the review policy.";
            }
            else {
                sendError($w, $ctx, 400, "Bad form", "The form was not filled in by lore.");
                return;
            }
        }
    } catch (e) {
        if (not lists.contains(["forbidden", "value", "notfound", "conflict", "name"], $e.kind)) {
            throw $e;
        }
        def status as int init 400;
        if ($e.kind == "forbidden") {
            $status = 403;
        }
        groupsPage($w, $ctx, $status, $e.message);
        return;
    }
    log.info($w.logger, "permissions changed", {"by": $me.user, "change": $outcome});
    groupsPage($w, $ctx, 200, $outcome);
}

# permList reads `edit, review` as a list.
func permList(text as string) as list of string {
    def out as list of string;
    for (def p in regex.split('[ ,]+', $text)) {
        if ($p != "") {
            $out[] = strings.lower($p);
        }
    }
    return $out;
}

# mayManage answers for a reader who may not see the groups page.
# isAdmin reports whether the reader holds admin (wiki-wide).
func isAdmin(w as Wiki, me as Who) as bool {
    return $me.user != "" and perm.holds(store.rules($w.st), $me.groups, "admin", "");
}

# mustAdmin answers a reader who is no admin, and reports whether they are.
func mustAdmin(w as Wiki, ctx as web.Context) as bool {
    if (not signedIn($w, $ctx)) {
        return false;
    }
    if (isAdmin($w, who($w, $ctx))) {
        return true;
    }
    sendError($w, $ctx, 403, "Not allowed", "Only admins purge revisions and anonymize users.");
    return false;
}

# purgeForm is GET /purge/NAME?rev=N: the form that asks why.
func purgeForm(w as Wiki, ctx as web.Context, name as string) as null {
    def rev as int init 0;
    def raw as string init web.query($ctx, "rev");
    if (regex.matches('^[1-9][0-9]{0,9}$', $raw)) {
        $rev = convert.toInt($raw);
    }
    if ($rev == 0 or not store.hasPage($w.st, $name) or $rev > store.page($w.st, $name).rev) {
        sendError(
            $w,
            $ctx,
            404,
            "No such revision",
            "There is no such revision of " + $name + " to purge.");
        return;
    }
    ensureVisit($w, $ctx);
    sendPage($w, $ctx, 200, "purge", view.purgeData($w.site, $name, $rev, ""));
}

# purgeRevision is POST /purge/NAME: rev and reason.
func purgeRevision(w as Wiki, ctx as web.Context, name as string) as null {
    def rev as int init formInt($ctx, "rev");
    try {
        store.purge($w.st, $name, $rev, who($w, $ctx).user, web.formValue($ctx, "reason"));
    } catch (e) {
        if ($e.kind != "value" and $e.kind != "notfound") {
            throw $e;
        }
        sendPage($w, $ctx, 422, "purge", view.purgeData($w.site, $name, $rev, $e.message));
        return;
    }
    web.redirect($ctx, 303, view.historyUrl($w.site, $name) + "?purged={$rev}");
}

# auditPage is GET /audit, and what POST /audit (an anonymization) answers.
func auditPage(w as Wiki, ctx as web.Context, status as int, message as string) as null {
    def rows as list of view.AuditRow;
    def lines as list of store.Audit init store.audit($w.st);
    for (def i in 0..len($lines)) {
        def a as store.Audit init $lines[len($lines) - 1 - $i];
        def what as string init $a.action;
        if ($a.action == "purge") {
            $what = "purge " + $a.page + " revision {$a.rev}";
        }
        $rows[] = view.AuditRow{
            when: $a.createdAt, what: $what, user: $a.user, by: $a.by, reason: $a.reason
        };
    }
    ensureVisit($w, $ctx);
    sendPage($w, $ctx, $status, "audit", view.auditData($w.site, $rows, $message));
}

func anonymizeUser(w as Wiki, ctx as web.Context) as null {
    def name as string init strings.lower(strings.trim(web.formValue($ctx, "user")));
    def placeholder as string init "";
    try {
        $placeholder = store.anonymize(
            $w.st,
            $name,
            who($w, $ctx).user,
            web.formValue($ctx, "reason"));
    } catch (e) {
        if ($e.kind != "value" and $e.kind != "notfound") {
            throw $e;
        }
        auditPage($w, $ctx, 422, $e.message + ".");
        return;
    }
    auditPage($w, $ctx, 200, $name + " is removed; their revisions now name " + $placeholder + ".");
}

func mayManage(w as Wiki, ctx as web.Context) as bool {
    if (not signedIn($w, $ctx)) {
        return false;
    }
    if (manages($w, who($w, $ctx))) {
        return true;
    }
    sendError($w, $ctx, 403, "Not allowed", "Only admins and managers change permissions.");
    return false;
}

# --- the gate ---------------------------------------------------------------------

# open reports whether a path is served to everyone, whatever `read` says.
func open(w as Wiki, p as string) as bool {
    def r as string init $w.site.root;
    # /metrics is open when it is on, as /healthz: counts, no names.
    return $p == $r + "login" or $p == $r + "logout" or $p == $r + "healthz" or
        $p == $r + "oidc/callback" or
        strings.startsWith($p, $r + "static/") or ($w.stats.on and $p == $r + "metrics");
}

# gate is the middleware after the headers: CSRF on every POST, the sign-in
# form for a private wiki, the password form for a generated password.
func gate(w as Wiki, ctx as web.Context) as bool {
    def p as string init web.path($ctx);
    # The API answers for itself: tokens, not sessions or forms.
    if (strings.startsWith($p, api.BASE + "/")) {
        return true;
    }
    def me as Who init who($w, $ctx);
    metrics.seen($w.stats, $me.user);
    if ($me.refused != "") {
        log.warn($w.logger, "sso request refused", {"why": $me.refused, "path": $p});
        sendError(
            $w,
            $ctx,
            403,
            "Refused",
            "This request did not come through the wiki's sign-in proxy.");
        return false;
    }
    if (web.method($ctx) == "POST") {
        if ($me.visit.id == "" or not web.csrfCheck($ctx, $me.visit.csrf)) {
            if (strings.startsWith($p, $w.site.root + "edit/") and
                maps.has(web.form($ctx), "body")) {
                keptText($w, $ctx);
                return false;
            }
            sendError(
                $w,
                $ctx,
                403,
                "The form has expired",
                "Go back, reload the page and try again.");
            return false;
        }
    }
    if (open($w, $p)) {
        return true;
    }
    if (not $w.publicRead and $me.user == "") {
        if (web.method($ctx) == "GET") {
            toSignIn($w, $ctx);
        } else {
            sendError($w, $ctx, 403, "Not signed in", "Sign in to use this wiki.");
        }
        return false;
    }
    if ($me.mustChange and not strings.startsWith($p, $w.site.root + "password")) {
        if (web.method($ctx) == "GET") {
            web.redirect($ctx, 303, $w.site.root + "password");
        } else {
            sendError($w, $ctx, 403, "Change your password", "Change your password first.");
        }
        return false;
    }
    return true;
}

func staticFile(w as Wiki, ctx as web.Context) as null {
    def file as string init web.param($ctx, "file");
    match ($file) {
        when "theme.css" {
            web.setHeader($ctx, "Content-Type", "text/css; charset=utf-8");
            web.respond($ctx, 200, $w.themeCss);
        }
        when "lore.css", "lore.js" { web.serveFile($ctx, path.join($w.staticDir, $file)); }
        else {
            def rel as string init strings.trimPrefix($file, "theme/");
            if ($rel != $file and lists.contains($w.themeFiles, $rel)) {
                web.serveFile($ctx, path.join($w.themeDir, $rel));
                return;
            }
            sendError($w, $ctx, 404, "Not found", "There is nothing here.");
        }
    }
}

/**
 * The health of the process, the database and the schema, for `lore health`
 * and container probes: no names, no content.
 * @param w {Wiki} the wiki
 * @return {json.Value} `{"status": "ok" | "error", "database": ..., "schema": ...}`
 */
export func health(w as Wiki) as json.Value {
    def db as string init "ok";
    def schema as string init "current";
    try {
        def s as store.Status init store.status($w.st);
        if (len($s.pending) > 0 or len($s.unknown) > 0) {
            $schema = "outdated";
        }
    } catch (e) {
        $db = "unreachable";
        $schema = "unknown";
    }
    def status as string init "ok";
    if ($db != "ok" or $schema != "current") {
        $status = "error";
    }
    return json.map({"status": $status, "database": $db, "schema": $schema});
}

/**
 * The browser routes.
 * @param w {Wiki} the wiki
 * @return {web.App} the app, ready for `web.run`
 */
export func app(w as Wiki) as web.App {
    def a as web.App init web.new();
    $a = web.before($a, func(ctx as web.Context) as bool {
        def hs as map of string to string init headers($w.externalImages);
        for (def h in $hs) {
            web.setHeader($ctx, $h, $hs[$h]);
        }
        return true;
    });
    $a = web.before($a, func(ctx as web.Context) as bool {
        metrics.count(
            $w.stats,
            "lore_http_requests_total",
            {"route": metrics.route(web.path($ctx))});
        return gate($w, $ctx);
    });
    if ($w.stats.on) {
        $a = web.get($a, "/metrics", func(ctx as web.Context) as null {
            web.setHeader($ctx, "Content-Type", "text/plain; version=0.0.4; charset=utf-8");
            web.respond(
                $ctx,
                200,
                metrics.render($w.st, $w.stats, $w.api.targets, $w.site.version));
        });
    }
    $a = web.get($a, "/", func(ctx as web.Context) as null {
        showPage($w, $ctx, $w.site.frontPage);
    });
    $a = web.get($a, "/wiki/*name", func(ctx as web.Context) as null {
        def name as string init pageName($w, $ctx, "wiki");
        if ($name != "") {
            showPage($w, $ctx, $name);
        }
    });
    $a = web.get($a, "/history/*name", func(ctx as web.Context) as null {
        def name as string init pageName($w, $ctx, "history");
        if ($name != "") {
            history($w, $ctx, $name);
        }
    });
    $a = web.get($a, "/edit/*name", func(ctx as web.Context) as null {
        def name as string init formName($w, $ctx, "edit", "write");
        if ($name == "") {
            return;
        }
        def mine as int init store.proposalOf($w.st, $name, who($w, $ctx).user);
        if ($mine != 0) {
            web.redirect($ctx, 303, view.proposalUrl($w.site, $mine));
            return;
        }
        editForm($w, $ctx, $name);
    });
    $a = web.post($a, "/edit/*name", func(ctx as web.Context) as null {
        if (who($w, $ctx).user == "") {
            keptText($w, $ctx);
            return;
        }
        def name as string init postedName($w, $ctx, "write");
        if ($name != "") {
            saveEdit($w, $ctx, $name);
        }
    });
    $a = pageRoutes($a, $w);
    $a = accountRoutes($a, $w);
    $a = web.get($a, "/static/*file", func(ctx as web.Context) as null {
        staticFile($w, $ctx);
    });
    $a = web.get($a, "/healthz", func(ctx as web.Context) as null {
        def h as json.Value init health($w);
        def status as int init 200;
        if (json.asString($h, "/status") != "ok") {
            $status = 503;
        }
        web.sendJson($ctx, $status, $h);
    });
    if ($w.hasApi) {
        $a = api.attach($a, $w.api);
    }
    $a = web.notFound($a, func(ctx as web.Context) as null {
        sendError($w, $ctx, 404, "Not found", "There is nothing here.");
    });
    $a = web.onServerError($a, func(e as Error) as null {
        log.error($w.logger, "request failed", {"kind": $e.kind, "error": $e.message});
    });
    return $a;
}

# postedName is the page a POST to an edit route names, written the canonical
# way, after checking the reader may do `what` to it (`save` or `change`);
# `""` when it has answered.
func postedName(w as Wiki, ctx as web.Context, what as string) as string {
    if (not signedIn($w, $ctx)) {
        return "";
    }
    def raw as string init web.param($ctx, "name");
    if (not names.isValid($raw) or names.slug(names.normalize($raw)) != $raw) {
        sendError($w, $ctx, 400, "Not a page name", "\"" + $raw + "\" is not a page's name.");
        return "";
    }
    def name as string init names.normalize($raw);
    if (not allowedTo($w, $ctx, $what, $name)) {
        return "";
    }
    return $name;
}

# formName is the page a GET of an edit form names, after checking the reader
# may do `what` to it; `""` when it has answered.
func formName(w as Wiki, ctx as web.Context, route as string, what as string) as string {
    if (not signedIn($w, $ctx)) {
        return "";
    }
    def name as string init pageName($w, $ctx, $route);
    if ($name == "" or not allowedTo($w, $ctx, $what, $name)) {
        return "";
    }
    return $name;
}

# pageRoutes adds moving, deleting, restoring and the edit form's heartbeat.
func pageRoutes(app as web.App, w as Wiki) as web.App {
    def a as web.App init $app;
    $a = web.get($a, "/move/*name", func(ctx as web.Context) as null {
        def name as string init formName($w, $ctx, "move", "change");
        if ($name != "") {
            moveForm($w, $ctx, $name);
        }
    });
    $a = web.post($a, "/move/*name", func(ctx as web.Context) as null {
        def name as string init postedName($w, $ctx, "change");
        if ($name != "") {
            movePage($w, $ctx, $name);
        }
    });
    $a = web.get($a, "/delete/*name", func(ctx as web.Context) as null {
        def name as string init formName($w, $ctx, "delete", "change");
        if ($name != "") {
            deleteForm($w, $ctx, $name);
        }
    });
    $a = web.post($a, "/delete/*name", func(ctx as web.Context) as null {
        def name as string init postedName($w, $ctx, "change");
        if ($name != "") {
            deletePage($w, $ctx, $name);
        }
    });
    $a = web.post($a, "/restore/*name", func(ctx as web.Context) as null {
        def name as string init postedName($w, $ctx, "change");
        if ($name != "") {
            restorePage($w, $ctx, $name);
        }
    });
    $a = web.get($a, "/file/*name", func(ctx as web.Context) as null {
        def name as string init pageName($w, $ctx, "file");
        if ($name != "") {
            serveFile($w, $ctx, $name);
        }
    });
    $a = web.get($a, "/upload", func(ctx as web.Context) as null {
        if (signedIn($w, $ctx)) {
            uploadForm($w, $ctx, "", 200, "");
        }
    });
    $a = web.post($a, "/upload", func(ctx as web.Context) as null {
        if (signedIn($w, $ctx)) {
            uploadFile($w, $ctx, "");
        }
    });
    $a = web.get($a, "/upload/*name", func(ctx as web.Context) as null {
        def name as string init formName($w, $ctx, "upload", "save");
        if ($name != "") {
            uploadForm($w, $ctx, $name, 200, "");
        }
    });
    $a = web.post($a, "/upload/*name", func(ctx as web.Context) as null {
        def name as string init pageName($w, $ctx, "upload");
        if ($name != "" and signedIn($w, $ctx)) {
            uploadFile($w, $ctx, $name);
        }
    });
    $a = web.post($a, "/preview/*name", func(ctx as web.Context) as null {
        livePreview($w, $ctx);
    });
    $a = web.post($a, "/presence/*name", func(ctx as web.Context) as null {
        def name as string init postedName($w, $ctx, "save");
        if ($name != "") {
            presence($w, $ctx, $name);
        }
    });
    return $a;
}

# accountRoutes adds the lists, signing in and out, and the password.
func accountRoutes(app as web.App, w as Wiki) as web.App {
    def a as web.App init $app;
    $a = web.get($a, "/all", func(ctx as web.Context) as null {
        allPages($w, $ctx);
    });
    $a = web.get($a, "/missing", func(ctx as web.Context) as null {
        missingPages($w, $ctx);
    });
    $a = web.get($a, "/search", func(ctx as web.Context) as null {
        searchPage($w, $ctx);
    });
    for (def format in books.FORMATS) {
        $a = web.get($a, "/" + $format + "/*name", func(ctx as web.Context) as null {
            def name as string init pageName($w, $ctx, $format);
            if ($name != "") {
                document($w, $ctx, $format, $name);
            }
        });
    }
    $a = web.get($a, "/backlinks/*name", func(ctx as web.Context) as null {
        def name as string init pageName($w, $ctx, "backlinks");
        if ($name != "") {
            backlinksPage($w, $ctx, $name);
        }
    });
    $a = web.get($a, "/proposals", func(ctx as web.Context) as null {
        if (signedIn($w, $ctx)) {
            proposalsList($w, $ctx);
        }
    });
    $a = web.get($a, "/proposals/:id", func(ctx as web.Context) as null {
        if (signedIn($w, $ctx)) {
            showProposal($w, $ctx);
        }
    });
    $a = web.post($a, "/proposals/:id", func(ctx as web.Context) as null {
        if (signedIn($w, $ctx)) {
            changeProposal($w, $ctx);
        }
    });
    $a = web.get($a, "/audit", func(ctx as web.Context) as null {
        if (mustAdmin($w, $ctx)) {
            auditPage($w, $ctx, 200, "");
        }
    });
    $a = web.post($a, "/audit", func(ctx as web.Context) as null {
        if (mustAdmin($w, $ctx)) {
            anonymizeUser($w, $ctx);
        }
    });
    $a = web.get($a, "/purge/*name", func(ctx as web.Context) as null {
        def name as string init pageName($w, $ctx, "purge");
        if ($name != "" and mustAdmin($w, $ctx)) {
            purgeForm($w, $ctx, $name);
        }
    });
    $a = web.post($a, "/purge/*name", func(ctx as web.Context) as null {
        def name as string init pageName($w, $ctx, "purge");
        if ($name != "" and mustAdmin($w, $ctx)) {
            purgeRevision($w, $ctx, $name);
        }
    });
    $a = web.get($a, "/groups", func(ctx as web.Context) as null {
        if (mayManage($w, $ctx)) {
            groupsPage($w, $ctx, 200, "");
        }
    });
    $a = web.post($a, "/groups", func(ctx as web.Context) as null {
        if (mayManage($w, $ctx)) {
            groupsChange($w, $ctx);
        }
    });
    $a = web.get($a, "/recent", func(ctx as web.Context) as null {
        recentPage($w, $ctx);
    });
    $a = web.get($a, "/recent.xml", func(ctx as web.Context) as null {
        recentFeed($w, $ctx);
    });
    $a = web.get($a, "/login", func(ctx as web.Context) as null {
        loginForm($w, $ctx);
    });
    $a = web.get($a, "/oidc/callback", func(ctx as web.Context) as null {
        oidcCallback($w, $ctx);
    });
    $a = web.post($a, "/login", func(ctx as web.Context) as null {
        if (external($w)) {
            sendError($w, $ctx, 404, "Not found", "Sign in through the portal.");
            return;
        }
        login($w, $ctx);
    });
    $a = web.post($a, "/logout", func(ctx as web.Context) as null {
        logout($w, $ctx);
    });
    $a = web.get($a, "/password", func(ctx as web.Context) as null {
        if (noPasswords($w, $ctx)) {
            return;
        }
        passwordForm($w, $ctx);
    });
    $a = web.post($a, "/password", func(ctx as web.Context) as null {
        if (noPasswords($w, $ctx)) {
            return;
        }
        changePassword($w, $ctx);
    });
    $a = web.post($a, "/password/strength", func(ctx as web.Context) as null {
        if (noPasswords($w, $ctx)) {
            return;
        }
        strength($w, $ctx);
    });
    return $a;
}

/**
 * Serve the app on `addr` until the process ends.
 * @param a {web.App} the app
 * @param addr {string} e.g. `:8080`
 * @param maxFileBytes {int} the largest upload: the request body may be that
 *     and the form around it
 */
export func serve(a as web.App, addr as string, maxFileBytes as int) as null {
    # The largest upload, and room for the form around it.
    def limit as int init 10485760;
    if ($maxFileBytes > 0) {
        $limit = $maxFileBytes + 1048576;
    }
    web.serveOn($a, httpd.listen($addr, httpd.Options{maxBodyBytes: $limit}));
}
