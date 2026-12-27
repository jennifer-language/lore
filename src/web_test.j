# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1

/**
 * End-to-end tests for `web.j`: the app on a loopback port, driven with the
 * `http` client, against the database `LORE_TEST_DATABASE` names (emptied
 * first). Without it only the pure parts run. `web` cannot take a request in
 * memory yet (M33.4), hence the port.
 * @module web_test
 */
use testing;
use crypto;
use time;
use images;
use os;
use task;
use httpd;
use kv;
use fs;
import "http.j" as http;
import "jwt.j" as jwt;
import "oauth.j" as oauth;
import "./perm.j" as perm;
import "./sso.j" as sso;
import "./books.j" as books;
import "./api.j" as api;
import "./publish.j" as publish;
import "./htmlsite.j" as htmlsite;
import "kvstore.j" as kvstore;
import "feed.j" as feed;
import "html.j" as html;
import "./theme.j" as theme;
import "@jennifer/themes/themefile.j" as themefile;

def struct Running {
    srv as httpd.Server,
    base as string,
    w as Wiki,
    poller as task of null
};

func haveDb() as bool {
    return os.getEnv("LORE_TEST_DATABASE") != "";
}

func put(st as store.Store, name as string, format as string, body as string, base as int) as null {
    def tree as doctree.Node init markup.parse($format, $body);
    store.save(
        $st,
        store.Save{
            name: $name,
            format: $format,
            body: $body,
            title: markup.title($tree, $name),
            links: links.targets($tree),
            author: "alice",
            via: "test",
            comment: "",
            baseRev: $base
        });
}

# start empties the database, writes three pages and serves a public wiki.
func start() as Running {
    return startWith(true);
}

# The users startWith adds: name -> role; `newbie` must change a generated
# password.
def const PASSWORD as string init "a good long password";

# startWith empties the database, writes three pages, adds users and serves the
# wiki, public or not.
func startWith(publicRead as bool) as Running {
    def off as sso.Settings;
    return startWiki($publicRead, $off);
}

# startSso serves the wiki in sso mode, the proxy at `proxies`.
func startSso(proxies as list of string) as Running {
    return startWiki(
        true,
        sso.settings(
            $proxies,
            ["Remote-User", "Remote-Groups", "Remote-Email", "Remote-Name"],
            "https://auth.example/logout"));
}

func startWiki(publicRead as bool, ssoSettings as sso.Settings) as Running {
    def none as oidc.Settings;
    def nobody as oidc.Provider;
    return startFull($publicRead, $ssoSettings, false, false, $none, $nobody);
}

# startArchived serves a public, archived wiki.
func startArchived() as Running {
    def off as sso.Settings;
    def none as oidc.Settings;
    def nobody as oidc.Provider;
    return startFull(true, $off, true, false, $none, $nobody);
}

# startMetrics serves a private wiki with /metrics on.
func startMetrics() as Running {
    def off as sso.Settings;
    def none as oidc.Settings;
    def nobody as oidc.Provider;
    return startFull(false, $off, false, true, $none, $nobody);
}

# startOidc serves a public wiki in oidc mode, with this provider.
func startOidc(s as oidc.Settings, p as oidc.Provider) as Running {
    def off as sso.Settings;
    return startFull(true, $off, false, false, $s, $p);
}

func startFull(
    publicRead as bool,
    ssoSettings as sso.Settings,
    archived as bool,
    withMetrics as bool,
    oidcSettings as oidc.Settings,
    provider as oidc.Provider) as Running {
    os.setEnv("JENNIFER_WEB_INSECURE_COOKIES", "1");
    def st as store.Store init store.open(os.getEnv("LORE_TEST_DATABASE"));
    store.dropAll($st);
    store.migrate($st);
    put($st, "Home", "markdown", "# Home\n\nSee [[Deck guide]] and [[Nowhere]].\n", 0);
    put($st, "Home", "markdown", "# Home\n\nSee [[Deck guide]], [[Nowhere]] and [[Later]].\n", 1);
    put($st, "Deck guide", "rst", "Deck guide\n==========\n\nBack `home <Home>`__.\n", 0);
    $st.archived = $archived;
    def l as themefile.Loaded init theme.resolve("nordic");
    def w as Wiki;
    $w.st = $st;
    $w.cache = cache.open();
    cache.fill($w.cache, $st);
    $w.view = view.load("templates", "");
    $w.site = view.Site{root: "/", mode: "", frontPage: "Home", version: "test"};
    if ($archived) {
        $w.site.archived = ops.ARCHIVED;
    }
    $w.staticDir = "static";
    $w.themeCss = theme.stylesheet($l);
    $w.themeDir = $l.dir;
    $w.themeFiles = $l.files;
    $w.logger = log.toStderr("text", "error");
    $w.auth = auth.open("");
    $w.publicRead = $publicRead;
    $w.rules = auth.rules(12, []);
    $w.rulesText = "At least 12 characters.";
    $w.defaultFormat = "markdown";
    $w.baseUrl = "https://wiki.example/";
    $w.sso = $ssoSettings;
    if ($withMetrics) {
        $w.stats = metrics.open();
    }
    $w.oidc = $oidcSettings;
    $w.oidcProvider = $provider;
    $w.oidcPending = kv.open();
    $w.look = books.Look{
        paper: theme.paper($l),
        fontFile: "",
        title: "Test wiki",
        date: "",
        lang: "en",
        authors: [],
        creator: "lore test",
        pdfa: false
    };
    $w.api = api.Ctx{
        st: $st,
        cache: $w.cache,
        auth: $w.auth,
        limits: kvstore.inProcessStore(),
        sso: $ssoSettings,
        ssoMaxAge: 86400,
        publicRead: $publicRead,
        defaultFormat: "markdown",
        frontPage: "Home",
        baseUrl: $w.baseUrl,
        look: $w.look,
        publisher: publish.Publisher{
            st: $st,
            parts: htmlsite.Parts{
                view: $w.view,
                site: $w.site,
                staticDir: "static",
                themeCss: $w.themeCss,
                themeDir: $w.themeDir,
                themeFiles: $w.themeFiles,
                baseUrl: "",
                authors: false,
                strict: false
            },
            front: "Home",
            dir: os.tempDir()
        },
        targets: [],
        logger: $w.logger,
        cookie: cookieName(),
        mode: "static",
        openapi: fs.readString("static/openapi.json"),
        stats: $w.stats
    };
    $w.hasApi = true;
    def h as string init auth.hash(PASSWORD);
    for (def u in [["ann", "edit"], ["rob", "read"], ["newbie", "edit"], ["boss", "admin"]]) {
        store.addUser(
            $st,
            store.User{
                name: $u[0],
                passwordHash: $h,
                mustChange: $u[0] == "newbie",
                email: "",
                lastSeenAt: ""
            });
        for (def g in perm.roleGroups($u[1])) {
            store.addMember($st, $g, $u[0]);
        }
    }
    def srv as httpd.Server init httpd.listen("127.0.0.1:0");
    def a as web.App init app($w);
    def t as task of null init spawn {
        web.serveOn($a, $srv);
    };
    task.discard($t);
    def poller as task of null init spawn {
        cache.run($w.cache, $st, $w.logger);
    };
    return Running{srv: $srv, base: "http://" + httpd.address($srv), w: $w, poller: $poller};
}

func stop(r as Running) as null {
    httpd.shutdown($r.srv);
    task.cancel($r.poller);
    try {
        task.wait($r.poller);
    } catch (e) {
        testing.assertEqual($e.kind, "cancelled");
    }
    store.close($r.w.st);
}

func fetch(r as Running, target as string) as http.Response {
    return http.get($r.base + $target, {});
}

# --- a browser: cookies kept in a jar ---------------------------------------------

def struct Browser {
    r as Running,
    jar as kv.Store
};

func browser(r as Running) as Browser {
    return Browser{r: $r, jar: kv.open()};
}

func keep(b as Browser, resp as http.Response) as null {
    def set as string init http.header($resp, "set-cookie");
    for (def m in regex.findAll('(?:^|, ?)(lore|csrf)=([^;,]*)', $set)) {
        kv.set($b.jar, $m.groups[0], $m.groups[1], 0);
    }
}

func cookieHeader(b as Browser) as map of string to string {
    def parts as list of string;
    for (def k in kv.keys($b.jar, "")) {
        if (kv.get($b.jar, $k) != "") {
            $parts[] = $k + "=" + kv.get($b.jar, $k);
        }
    }
    return {"Cookie": strings.join($parts, "; ")};
}

func visitPage(b as Browser, target as string) as http.Response {
    def resp as http.Response init http.get($b.r.base + $target, cookieHeader($b));
    keep($b, $resp);
    return $resp;
}

func submit(b as Browser, target as string, form as map of string to string) as http.Response {
    def parts as list of string;
    for (def k in $form) {
        $parts[] = uri.encode($k) + "=" + uri.encode($form[$k]);
    }
    def resp as http.Response init http.post(
        $b.r.base + $target,
        "application/x-www-form-urlencoded",
        strings.join($parts, "&"),
        cookieHeader($b));
    keep($b, $resp);
    return $resp;
}

# token is the CSRF token a page's forms carry.
func token(body as string) as string {
    def m as list of regex.Match init regex.findAll('name="csrf" value="([^"]+)"', $body);
    if (len($m) == 0) {
        return "";
    }
    return $m[0].groups[0];
}

func signIn(b as Browser, user as string, next as string) as http.Response {
    def form as http.Response init visitPage($b, "/login?next=" + uri.encode($next));
    return submit(
        $b,
        "/login",
        {"csrf": token($form.body), "name": $user, "password": PASSWORD, "next": $next});
}

# editForm opens a page's edit form and returns its fields as the form sends
# them.
func openEditor(b as Browser, name as string) as map of string to string {
    def body as string init visitPage($b, "/edit/" + $name).body;
    def base as list of regex.Match init regex.findAll('name="base_rev" value="([0-9]+)"', $body);
    def fmt as list of regex.Match init regex.findAll('name="text_format" value="([a-z]+)"', $body);
    return {
        "csrf": token($body),
        "base_rev": $base[0].groups[0],
        "text_format": $fmt[0].groups[0],
        "format": $fmt[0].groups[0],
        "comment": "",
        "action": "save"
    };
}

func testSecurityHeaders() {
    def h as map of string to string init headers(false);
    testing.assertContains($h["Content-Security-Policy"], "default-src 'self'");
    testing.assertFalse(strings.contains($h["Content-Security-Policy"], "https:"));
    testing.assertContains(
        headers(true)["Content-Security-Policy"],
        "default-src 'self'; img-src 'self' https:; object-src 'none'");
    testing.assertContains($h["Content-Security-Policy"], "frame-ancestors 'none'");
    testing.assertEqual($h["X-Content-Type-Options"], "nosniff");
}

func testTheFrontPage() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def resp as http.Response init fetch($r, "/");
    testing.assertEqual($resp.status, 200);
    testing.assertEqual(http.header($resp, "x-content-type-options"), "nosniff");
    testing.assertContains(http.header($resp, "content-security-policy"), "object-src 'none'");
    testing.assertContains($resp.body, "<title>Home</title>");
    testing.assertContains($resp.body, '<a href="/wiki/Deck_guide">Deck guide</a>');
    testing.assertContains(
        $resp.body,
        '<a href="/wiki/Nowhere" class="' + links.MISSING_CLASS + '">Nowhere</a>');
    # The page's own heading is the only one.
    testing.assertEqual(strings.count($resp.body, "<h1"), 1);
    stop($r);
}

func testAReStructuredTextPage() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def resp as http.Response init fetch($r, "/wiki/Deck_guide");
    testing.assertEqual($resp.status, 200);
    testing.assertContains($resp.body, '<a href="/wiki/Home">home</a>');
    stop($r);
}

func testAMissingPageIs404() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def resp as http.Response init fetch($r, "/wiki/Nowhere");
    testing.assertEqual($resp.status, 404);
    testing.assertContains($resp.body, "There is no page called Nowhere yet.");
    stop($r);
}

func testANameIsRedirectedToItsCanonicalForm() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def resp as http.Response init fetch($r, "/wiki/deck%20guide?rev=1");
    testing.assertEqual($resp.status, 301);
    testing.assertEqual(http.header($resp, "location"), "/wiki/Deck_guide?rev=1");
    stop($r);
}

func testABadNameIsRefusedAndEscaped() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def resp as http.Response init fetch($r, "/wiki/%3Cscript%3Ex%7C");
    testing.assertEqual($resp.status, 400);
    testing.assertFalse(strings.contains($resp.body, "<script>x"));
    stop($r);
}

func testAnOldRevision() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def resp as http.Response init fetch($r, "/wiki/Home?rev=1");
    testing.assertEqual($resp.status, 200);
    testing.assertContains($resp.body, "This is revision 1, of ");
    testing.assertContains($resp.body, "; the current one is 2.");
    # A reader who is not signed in is not told who saved it.
    testing.assertFalse(strings.contains($resp.body, "alice"));
    testing.assertFalse(strings.contains($resp.body, "Later"));
    testing.assertEqual(fetch($r, "/wiki/Home?rev=3").status, 404);
    testing.assertEqual(fetch($r, "/wiki/Home?rev=x").status, 404);
    stop($r);
}

func testListsOfPages() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def all as string init fetch($r, "/all").body;
    testing.assertContains($all, ">Deck guide</a>");
    testing.assertContains($all, ">Home</a>");
    def missing as string init fetch($r, "/missing").body;
    testing.assertContains(
        $missing,
        ">Later</a> <span class=\"lore-meta\">linked from Home</span>");
    testing.assertContains($missing, ">Nowhere</a>");
    testing.assertFalse(strings.contains($missing, ">Deck guide</a>"));
    stop($r);
}

# A page created elsewhere turns its "missing" links into links once the cache
# task has seen the change.
func testTheCacheFollowsChanges() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    testing.assertContains(fetch($r, "/").body, 'class="lore-missing">Later</a>');
    put($r.w.st, "Later", "markdown", "Written later.\n", 0);
    testing.assertEqual(cache.poll($r.w.cache, $r.w.st), 1);
    testing.assertContains(fetch($r, "/").body, '<a href="/wiki/Later">Later</a>');
    testing.assertEqual(fetch($r, "/wiki/Later").status, 200);
    stop($r);
}

func testStaticFiles() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def css as http.Response init fetch($r, "/static/theme.css");
    testing.assertEqual($css.status, 200);
    testing.assertContains(http.header($css, "content-type"), "text/css");
    testing.assertContains($css.body, "--lore-bg:");
    testing.assertEqual(fetch($r, "/static/lore.js").status, 200);
    testing.assertEqual(fetch($r, "/static/nope.css").status, 404);
    # httpd refuses a path with `..` before lore sees it.
    testing.assertEqual(fetch($r, "/static/theme/../../deck.toml").status, 400);
    stop($r);
}

func testHealth() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def resp as http.Response init fetch($r, "/healthz");
    testing.assertEqual($resp.status, 200);
    testing.assertContains($resp.body, '"status":"ok"');
    stop($r);
}

func testSignInAndEdit() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def b as Browser init browser($r);
    testing.assertContains(visitPage($b, "/").body, 'href="/login">Sign in</a>');
    def form as http.Response init visitPage($b, "/login");
    def wrong as http.Response init submit(
        $b,
        "/login",
        {"csrf": token($form.body), "name": "ann", "password": "not it", "next": "/"});
    testing.assertEqual($wrong.status, 200);
    testing.assertContains($wrong.body, "The name or the password is wrong.");
    def ok as http.Response init signIn($b, "ann", "/wiki/Deck_guide");
    testing.assertEqual($ok.status, 303);
    testing.assertEqual(http.header($ok, "location"), "/wiki/Deck_guide");
    testing.assertContains(visitPage($b, "/").body, '<a href="/edit/Home">Edit</a>');
    def f as map of string to string init openEditor($b, "Home");
    testing.assertEqual($f["base_rev"], "2");
    $f["body"] = "# Home\n\nNow with [[Later]] and [[Deck guide]].\n";
    $f["comment"] = "a better front page";
    def saved as http.Response init submit($b, "/edit/Home", $f);
    testing.assertEqual($saved.status, 303);
    testing.assertEqual(http.header($saved, "location"), "/wiki/Home");
    testing.assertContains(visitPage($b, "/").body, "Now with");
    def h as string init visitPage($b, "/history/Home").body;
    testing.assertContains($h, '<a href="/wiki/Home?rev=3">3</a>');
    testing.assertContains($h, "a better front page");
    testing.assertContains($h, "<td>ann</td>");
    # Who saved is not shown to a reader who is not signed in.
    testing.assertFalse(strings.contains(fetch($r, "/history/Home").body, "ann"));
    def out as http.Response init submit($b, "/logout", {"csrf": token(visitPage($b, "/").body)});
    testing.assertEqual($out.status, 303);
    testing.assertContains(visitPage($b, "/").body, 'href="/login">Sign in</a>');
    stop($r);
}

func testANewPage() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def b as Browser init browser($r);
    signIn($b, "ann", "/");
    testing.assertContains(
        visitPage($b, "/wiki/Brand_new").body,
        '<a href="/edit/Brand_new">Create it</a>');
    def f as map of string to string init openEditor($b, "Brand_new");
    testing.assertEqual($f["base_rev"], "0");
    $f["body"] = "Fresh.\n";
    testing.assertEqual(submit($b, "/edit/Brand_new", $f).status, 303);
    testing.assertEqual(fetch($r, "/wiki/Brand_new").status, 200);
    testing.assertContains(fetch($r, "/all").body, ">Brand new</a>");
    stop($r);
}

func testAConflictKeepsBothTexts() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def b as Browser init browser($r);
    signIn($b, "ann", "/");
    def first as map of string to string init openEditor($b, "Home");
    def second as map of string to string init openEditor($b, "Home");
    $first["body"] = "First text.\n";
    $second["body"] = "Second text.\n";
    testing.assertEqual(submit($b, "/edit/Home", $first).status, 303);
    def c as http.Response init submit($b, "/edit/Home", $second);
    testing.assertEqual($c.status, 409);
    testing.assertContains($c.body, "Home was saved by ann (revision 3)");
    testing.assertContains($c.body, "First text.");
    testing.assertContains($c.body, "Second text.");
    testing.assertContains($c.body, 'name="base_rev" value="3"');
    testing.assertContains(fetch($r, "/").body, "First text.");
    stop($r);
}

func testNothingChangedIsNotSaved() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def b as Browser init browser($r);
    signIn($b, "ann", "/");
    def f as map of string to string init openEditor($b, "Home");
    $f["body"] = store.revision($r.w.st, "Home", 2).body;
    def resp as http.Response init submit($b, "/edit/Home", $f);
    testing.assertEqual($resp.status, 200);
    testing.assertContains($resp.body, "Nothing changed, so nothing was saved.");
    testing.assertEqual(store.page($r.w.st, "Home").rev, 2);
    stop($r);
}

func testPreviewAndAFormatSwitch() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def b as Browser init browser($r);
    signIn($b, "ann", "/");
    def f as map of string to string init openEditor($b, "Home");
    $f["body"] = "Some *text* and [[Deck guide]].\n\n| a | b |\n|:--|--:|\n| 1 | 2 |\n";
    $f["action"] = "preview";
    def p as http.Response init submit($b, "/edit/Home", $f);
    testing.assertContains($p.body, '<section class="lore-preview"');
    testing.assertContains($p.body, "<em>text</em>");
    testing.assertEqual(store.page($r.w.st, "Home").rev, 2);
    $f["format"] = "rst";
    $f["action"] = "save";
    def sw as http.Response init submit($b, "/edit/Home", $f);
    testing.assertEqual($sw.status, 200);
    testing.assertContains($sw.body, "The text is converted from markdown to rst.");
    testing.assertContains($sw.body, "a cell&#39;s align (left out), 4 times");
    testing.assertContains($sw.body, 'name="text_format" value="rst"');
    testing.assertContains($sw.body, "`Deck guide &lt;Deck_guide&gt;`__");
    testing.assertEqual(store.page($r.w.st, "Home").rev, 2);
    stop($r);
}

func testDiagnosticsNeedSaveAnyway() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def b as Browser init browser($r);
    signIn($b, "ann", "/");
    def f as map of string to string init openEditor($b, "Deck_guide");
    $f["body"] = "Deck guide\n==========\n\n.. nosuchdirective::\n";
    def warned as http.Response init submit($b, "/edit/Deck_guide", $f);
    testing.assertEqual($warned.status, 200);
    testing.assertContains($warned.body, "Save anyway");
    testing.assertEqual(store.page($r.w.st, "Deck guide").rev, 1);
    $f["action"] = "save-anyway";
    testing.assertEqual(submit($b, "/edit/Deck_guide", $f).status, 303);
    testing.assertEqual(store.page($r.w.st, "Deck guide").rev, 2);
    stop($r);
}

func testWhoMayEdit() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def anon as http.Response init fetch($r, "/edit/Home");
    testing.assertEqual($anon.status, 303);
    testing.assertEqual(http.header($anon, "location"), "/login?next=%2Fedit%2FHome");
    def b as Browser init browser($r);
    signIn($b, "rob", "/");
    testing.assertEqual(visitPage($b, "/edit/Home").status, 403);
    testing.assertFalse(strings.contains(visitPage($b, "/").body, ">Edit</a>"));
    stop($r);
}

func testEveryPostNeedsItsToken() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def b as Browser init browser($r);
    visitPage($b, "/login");
    def resp as http.Response init submit(
        $b,
        "/login",
        {"name": "ann", "password": PASSWORD, "next": "/"});
    testing.assertEqual($resp.status, 403);
    testing.assertEqual(
        submit($b, "/login", {"csrf": "x.y", "name": "ann", "password": PASSWORD}).status,
        403);
    stop($r);
}

# A save after the session ended keeps the text instead of losing it.
func testAnEndedSessionKeepsTheText() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def b as Browser init browser($r);
    signIn($b, "ann", "/");
    def f as map of string to string init openEditor($b, "Home");
    $f["body"] = "Words I wrote <b>carefully</b>.\n";
    auth.signOut($r.w.auth, auth.visit($r.w.auth, kv.get($b.jar, "lore")));
    def resp as http.Response init submit($b, "/edit/Home", $f);
    testing.assertEqual($resp.status, 403);
    testing.assertContains($resp.body, "Your sign-in ended before the save");
    testing.assertContains($resp.body, "Words I wrote &lt;b&gt;carefully&lt;/b&gt;.");
    testing.assertEqual(store.page($r.w.st, "Home").rev, 2);
    stop($r);
}

func testAPrivateWiki() {
    if (not haveDb()) {
        return;
    }
    def r as Running init startWith(false);
    def resp as http.Response init fetch($r, "/wiki/Home");
    testing.assertEqual($resp.status, 303);
    testing.assertEqual(http.header($resp, "location"), "/login?next=%2Fwiki%2FHome");
    testing.assertEqual(fetch($r, "/healthz").status, 200);
    testing.assertEqual(fetch($r, "/static/lore.css").status, 200);
    testing.assertEqual(fetch($r, "/login").status, 200);
    # Every way to read, signed out: the sign-in form, never the content.
    for (def target in [
        "/",
        "/wiki/Home?rev=1",
        "/wiki/Nowhere",
        "/edit/Home",
        "/history/Home",
        "/backlinks/Deck_guide",
        "/search?q=home",
        "/recent",
        "/recent.xml",
        "/all",
        "/missing",
        "/pdf/Home",
        "/docx/Home",
        "/odt/Home",
        "/proposals",
        "/groups"
    ]) {
        def got as http.Response init fetch($r, $target);
        testing.assertEqual("{$target} {$got.status}", "{$target} 303");
        testing.assertFalse(strings.contains($got.body, "Deck guide"));
    }
    # The API wants a token for every read.
    for (def target in [
        "/pages",
        "/pages/Home",
        "/pages/Home?format=html",
        "/history/Home",
        "/backlinks/Deck_guide",
        "/search?q=home",
        "/changes?since=0",
        "/export?format=pdf"
    ]) {
        def got as http.Response init apiGet($r, $target, {});
        testing.assertEqual("{$target} {$got.status}", "{$target} 401");
    }
    testing.assertEqual(
        apiPost($r, "/render", '{"body": "x", "format": "markdown"}', {}).status,
        401);
    def reader as string init apiToken($r, "rob-read", "rob", "read", "");
    testing.assertEqual(apiGet($r, "/pages/Home", bearer($reader)).status, 200);
    def b as Browser init browser($r);
    testing.assertEqual(http.header(signIn($b, "rob", "/wiki/Home"), "location"), "/wiki/Home");
    testing.assertEqual(visitPage($b, "/wiki/Home").status, 200);
    testing.assertEqual(visitPage($b, "/recent.xml").status, 200);
    stop($r);
}

# An archived wiki is read, by anyone in a public one, and changed by nobody:
# no buttons, no forms, every write refused, the admin's too.
func testAnArchivedWiki() {
    if (not haveDb()) {
        return;
    }
    def r as Running init startArchived();
    def page as http.Response init fetch($r, "/wiki/Home");
    testing.assertEqual($page.status, 200);
    testing.assertContains($page.body, "The wiki is archived");
    def b as Browser init browser($r);
    signIn($b, "boss", "/");
    def home as string init visitPage($b, "/wiki/Home").body;
    testing.assertFalse(strings.contains($home, 'href="/edit/Home"'));
    testing.assertEqual(visitPage($b, "/edit/Home").status, 403);
    testing.assertContains(visitPage($b, "/edit/Home").body, "The wiki is archived");
    testing.assertEqual(visitPage($b, "/move/Home").status, 403);
    testing.assertFalse(strings.contains(
        visitPage($b, "/wiki/Nowhere").body,
        'href="/edit/Nowhere"'));
    def boss as map of string to string init bearer(apiToken($r, "boss-x", "boss", "admin", ""));
    def put as http.Response init apiPut(
        $r,
        "/pages/Home",
        '{"body": "changed"}',
        withHeaders($boss, {"If-Match": "\"2\""}));
    testing.assertEqual($put.status, 403);
    testing.assertContains($put.body, "archived");
    testing.assertEqual(
        apiPost(
            $r,
            "/proposals",
            '{"page": "Home", "format": "markdown", "body": "x", "base": 2}',
            $boss).status,
        403);
    # What is not about pages still works: here, a token.
    testing.assertEqual(apiGet($r, "/tokens", $boss).status, 200);
    testing.assertEqual(store.page($r.w.st, "Home").rev, 2);
    stop($r);
}

# /metrics: off by default; on, open to anyone even in a private wiki, the
# wiki's counts and this process's usage, no page or user names.
func testMetrics() {
    if (not haveDb()) {
        return;
    }
    def off as Running init start();
    testing.assertEqual(fetch($off, "/metrics").status, 404);
    stop($off);
    def r as Running init startMetrics();
    def b as Browser init browser($r);
    signIn($b, "rob", "/wiki/Home");
    visitPage($b, "/wiki/Home");
    visitPage($b, "/search?q=home");
    submit($b, "/login", {"csrf": "x", "name": "rob", "password": "wrong"});
    def m as http.Response init fetch($r, "/metrics");
    testing.assertEqual($m.status, 200);
    testing.assertContains(http.header($m, "content-type"), "text/plain");
    def text as string init $m.body;
    testing.assertContains($text, 'lore_pages{state="live"} 2.0');
    testing.assertContains($text, "lore_revisions 3.0");
    testing.assertContains($text, "lore_changes_total 3.0");
    testing.assertContains($text, "lore_page_views_total 1.0");
    testing.assertContains($text, 'lore_searches_total{via="web"} 1');
    testing.assertContains($text, 'lore_sign_ins_total{result="ok"} 1');
    testing.assertContains($text, 'lore_http_requests_total{route="page"}');
    testing.assertContains($text, "lore_active_users 1.0");
    testing.assertContains($text, "# TYPE lore_changes_total counter");
    for (def name in ["rob", "Home", "Deck guide"]) {
        testing.assertFalse(strings.contains($text, $name));
    }
    stop($r);
}

# write saves a page the way the browser does and waits for the cache.
func write(r as Running, name as string, body as string) as null {
    def a as store.Act init store.Act{author: "alice", via: "test", comment: "", baseRev: 0};
    if (store.hasPage($r.w.st, $name)) {
        $a.baseRev = store.page($r.w.st, $name).rev;
    }
    def s as store.Saved init ops.saveText($r.w.st, $name, "markdown", $body, $a);
    cache.seen($r.w.cache, $s.changeId);
}

# Folders: relative links, breadcrumbs, subpages, a folder's list and search,
# a personal space, and a move with the subpages.
func testFolders() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    write($r, "Project1", "# Project one\n\nSee [[./Project1/Schema]].\n");
    write($r, "Project1/Schema", "# Schema\n\nThe [[./Db/Index]] and [[../Home]]; zebra.\n");
    write($r, "Project1/Db/Index", "# Index\n\nBack to [[../Schema]].\n");
    def schema as string init fetch($r, "/wiki/Project1/Schema").body;
    testing.assertContains($schema, '<a href="/wiki/Project1/Db/Index">Db/Index</a>');
    testing.assertContains($schema, '<a href="/wiki/Home">Home</a>');
    testing.assertContains(
        $schema,
        '<nav class="lore-crumbs" aria-label="Folders"><a href="/wiki/Project1">Project1</a> / ');
    testing.assertContains($schema, 'name="prefix" value="Project1/"');
    testing.assertContains(fetch($r, "/backlinks/Project1/Db/Index").body, "Project1/Schema");
    def top as string init fetch($r, "/wiki/Project1").body;
    testing.assertContains($top, "<h2>Subpages</h2>");
    testing.assertContains(
        $top,
        '<a href="/all?prefix=Project1%2FDb%2F">Db</a> <span class="lore-meta">1 page below</span>');
    testing.assertContains($top, '<a href="/wiki/Project1/Schema">Schema</a>');
    def listed as string init fetch($r, "/all?prefix=Project1/").body;
    testing.assertContains($listed, "Pages in Project1/");
    testing.assertContains($listed, "Db/Index");
    testing.assertFalse(strings.contains($listed, '<li><a href="/wiki/Home"'));
    testing.assertContains(fetch($r, "/search?q=zebra&prefix=Project1/").body, "Project1/Schema");
    testing.assertContains(fetch($r, "/search?q=zebra&prefix=Other/").body, "No page in Other/");
    # A personal space: rob may only read, but User/rob is his.
    def b as Browser init browser($r);
    signIn($b, "rob", "/");
    testing.assertEqual(visitPage($b, "/edit/User/rob/Notes").status, 200);
    testing.assertEqual(visitPage($b, "/edit/User/ann/Notes").status, 403);
    testing.assertEqual(visitPage($b, "/edit/Home").status, 403);
    # The folder moves; the links inside it still work.
    def ann as Browser init browser($r);
    signIn($ann, "ann", "/");
    def form as string init visitPage($ann, "/move/Project1").body;
    testing.assertContains($form, "Move its 2 subpages with it");
    def moved as http.Response init submitForm(
        $ann,
        "/move/Project1",
        "/move/Project1",
        {"to": "Archive/Project1", "subpages": "1"});
    testing.assertEqual($moved.status, 303);
    def after as string init fetch($r, "/wiki/Archive/Project1/Schema").body;
    testing.assertContains($after, '<a href="/wiki/Archive/Project1/Db/Index">Db/Index</a>');
    testing.assertEqual(fetch($r, "/wiki/Project1/Db/Index").status, 301);
    stop($r);
}

func testApiFolders() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    write($r, "Team", "top\n");
    write($r, "Team/Plan", "[[./Notes]] quokka\n");
    write($r, "Team/Notes", "notes\n");
    write($r, "Elsewhere", "see [[Team/Plan]]\n");
    def ann as map of string to string init bearer(apiToken($r, "ann-mv", "ann", "edit", ""));
    testing.assertContains(
        apiGet($r, "/search?q=quokka&prefix=Team/", {}).body,
        '"name":"Team/Plan"');
    testing.assertEqual(apiGet($r, "/search?q=quokka&prefix=Other/", {}).body, '{"items":[]}');
    def moved as http.Response init apiPost(
        $r,
        "/move/Team",
        '{"to": "Old/Team", "subpages": true, "rewriteLinks": true}',
        withHeaders($ann, {"If-Match": "\"1\""}));
    testing.assertEqual($moved.status, 200);
    testing.assertContains($moved.body, '"moved":["Team","Team/Notes","Team/Plan"]');
    testing.assertContains($moved.body, '"rewritten":["Elsewhere"]');
    def e as store.Page init store.page($r.w.st, "Elsewhere");
    testing.assertEqual(
        store.revision($r.w.st, "Elsewhere", $e.rev).body,
        "see [[Old/Team/Plan]]\n");
    stop($r);
}

# Purge and anonymize in the browser, for admins only.
func testPurgeAndAnonymizeInTheBrowser() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def ann as Browser init browser($r);
    signIn($ann, "ann", "/");
    testing.assertFalse(strings.contains(visitPage($ann, "/history/Home").body, "/purge/Home"));
    testing.assertEqual(visitPage($ann, "/purge/Home?rev=1").status, 403);
    testing.assertEqual(visitPage($ann, "/audit").status, 403);
    def boss as Browser init browser($r);
    signIn($boss, "boss", "/");
    def hist as string init visitPage($boss, "/history/Home").body;
    testing.assertContains($hist, 'href="/purge/Home?rev=1">Purge</a>');
    testing.assertFalse(strings.contains($hist, "/purge/Home?rev=2"));
    testing.assertContains(visitPage($boss, "/purge/Home?rev=1").body, "Purge revision 1 of Home");
    testing.assertEqual(visitPage($boss, "/purge/Home?rev=9").status, 404);
    def done as http.Response init submitForm(
        $boss,
        "/purge/Home?rev=1",
        "/purge/Home",
        {"rev": "1", "reason": "a pasted secret"});
    testing.assertEqual($done.status, 303);
    testing.assertTrue(store.revision($r.w.st, "Home", 1).purged);
    def again as http.Response init submitForm(
        $boss,
        "/purge/Home?rev=1",
        "/purge/Home",
        {"rev": "2", "reason": "x"});
    testing.assertEqual($again.status, 422);
    testing.assertContains($again.body, "current text");
    def audit as string init visitPage($boss, "/audit").body;
    testing.assertContains($audit, "purge Home revision 1");
    testing.assertContains($audit, "a pasted secret");
    testing.assertContains(visitPage($boss, "/groups").body, 'href="/audit"');
    def gone as http.Response init submitForm(
        $boss,
        "/audit",
        "/audit",
        {"user": "Rob", "reason": "asked"});
    testing.assertEqual($gone.status, 200);
    testing.assertContains($gone.body, "rob is removed; their revisions now name former user 1.");
    testing.assertFalse(store.hasUser($r.w.st, "rob"));
    testing.assertEqual(
        submitForm($boss, "/audit", "/audit", {"user": "nobody", "reason": "x"}).status,
        422);
    stop($r);
}

func testLivePreview() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    testing.assertEqual(
        http.post(
            $r.base + "/preview/Home",
            "application/x-www-form-urlencoded",
            "format=markdown&body=x",
            {}).status,
        403);
    def b as Browser init browser($r);
    signIn($b, "ann", "/");
    def form as string init visitPage($b, "/edit/Home").body;
    testing.assertContains($form, 'data-preview="/preview/Home"');
    testing.assertContains($form, 'id="lore-live"');
    def p as http.Response init submit(
        $b,
        "/preview/Home",
        {"csrf": token($form), "format": "markdown", "body": "*hi* [[./Sub]] [[Deck guide]]"});
    testing.assertEqual($p.status, 200);
    def d as json.Value init json.decode($p.body);
    testing.assertContains(json.asString($d, "/html"), "<em>hi</em>");
    testing.assertContains(json.asString($d, "/html"), 'href="/wiki/Sub"');
    testing.assertContains(json.asString($d, "/html"), 'href="/wiki/Deck_guide"');
    def bad as http.Response init submit(
        $b,
        "/preview/Home",
        {"csrf": token($form), "format": "myst", "body": ':::{nosuch}' + "\nx\n:::\n"});
    testing.assertTrue(json.length(json.decode($bad.body), "/problems") > 0);
    stop($r);
}

# upload posts a file as the browser's upload form does (multipart).
func upload(
    b as Browser,
    target as string,
    fields as map of string to string,
    filename as string,
    data as bytes) as http.BytesResponse {
    def parts as list of formdata.Part;
    for (def k in $fields) {
        $parts[] = formdata.field($k, $fields[$k]);
    }
    $parts[] = formdata.file("file", $filename, "application/octet-stream", $data);
    def built as formdata.Built init formdata.build($parts);
    def h as map of string to string init cookieHeader($b);
    $h["Content-Type"] = $built.contentType;
    def o as http.Options;
    return http.sendBytes("POST", $b.r.base + $target, $h, $built.body, $o);
}

func testFiles() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def rob as Browser init browser($r);
    signIn($rob, "rob", "/");
    def png as bytes init images.encode("png", images.create(3, 2));
    def form as string init visitPage($rob, "/wiki/Home").body;
    testing.assertEqual(
        upload($rob, "/upload/Project1/dot.png", {"csrf": token($form)}, "dot.png", $png).status,
        403);
    def ann as Browser init browser($r);
    signIn($ann, "ann", "/");
    testing.assertContains(
        visitPage($ann, "/wiki/Project1/dot.png").body,
        'href="/upload/Project1/dot.png"');
    def up as string init visitPage($ann, "/upload/Project1/dot.png").body;
    testing.assertContains($up, 'enctype="multipart/form-data"');
    # Without the form's token the upload is refused.
    testing.assertEqual(upload($ann, "/upload/Project1/dot.png", {}, "dot.png", $png).status, 403);
    def sent as http.BytesResponse init upload(
        $ann,
        "/upload/Project1/dot.png",
        {"csrf": token($up), "base_rev": "0"},
        "dot.png",
        $png);
    testing.assertEqual($sent.status, 303);
    def raw as http.BytesResponse init http.getBytes($r.base + "/file/Project1/dot.png", {});
    testing.assertEqual($raw.status, 200);
    testing.assertEqual($raw.headers["content-type"], "image/png");
    testing.assertContains($raw.headers["content-disposition"], "inline");
    testing.assertEqual(images.info($raw.body).width, 3);
    def page as string init fetch($r, "/wiki/Project1/dot.png").body;
    testing.assertContains($page, '<img src="/file/Project1/dot.png" alt="Project1/dot.png">');
    testing.assertContains($page, "image/png, {len($raw.body)} bytes, 3 x 2");
    write($r, "Project1", "See ![a dot](./Project1/dot.png) and [it](./Project1/dot.png).\n");
    def uses as string init fetch($r, "/wiki/Project1").body;
    testing.assertContains($uses, '<img src="/file/Project1/dot.png" alt="a dot">');
    testing.assertContains($uses, 'href="/wiki/Project1/dot.png"');
    testing.assertContains(fetch($r, "/backlinks/Project1/dot.png").body, "Project1");
    # A file that could run is a sandboxed download.
    def html as string init visitPage($ann, "/upload").body;
    def h as http.BytesResponse init upload(
        $ann,
        "/upload",
        {"csrf": token($html), "name": "Evil.html"},
        "evil.html",
        encoding.encode("utf-8", "<script>alert(1)</script>"));
    testing.assertEqual($h.status, 303);
    def evil as http.BytesResponse init http.getBytes($r.base + "/file/Evil.html", {});
    testing.assertContains($evil.headers["content-disposition"], "attachment");
    testing.assertContains($evil.headers["content-security-policy"], "sandbox");
    # A "png" that is not one is refused.
    def bad as http.BytesResponse init upload(
        $ann,
        "/upload",
        {"csrf": token($html), "name": "Fake.png"},
        "fake.png",
        encoding.encode("utf-8", "not an image"));
    testing.assertEqual($bad.status, 422);
    testing.assertEqual(fetch($r, "/file/Nothing.png").status, 404);
    stop($r);
}

# A provider made up for the test: a token endpoint on loopback that signs
# an ID token for alice with the nonce the test hands it.
func fakeProvider(nonces as kv.Store) as list of string {
    def kp as crypto.Keypair init crypto.keypair("p256");
    def pem as bytes init $kp.private;
    def jwk as json.Value init json.decode(crypto.jwkPublic($pem));
    $jwk = json.set($jwk, "/kid", json.scalar("k1"));
    $jwk = json.set($jwk, "/alg", json.scalar("ES256"));
    def jwks as string init json.encode(json.set(json.map(), "/keys", json.list([$jwk])));
    def app as web.App init web.new();
    $app = web.post($app, "/token", func(ctx as web.Context) as null {
        def now as int init time.unix(time.utc());
        def c as json.Value init json.map({
            "iss": "https://id.example",
            "aud": "lore",
            "nonce": kv.get($nonces, "nonce"),
            "preferred_username": "Alice",
            "email": "alice@example.org"
        });
        $c = json.set($c, "/exp", json.scalar($now + 300));
        $c = json.set($c, "/groups", json.list([json.scalar("editors")]));
        def t as json.Value init json.map({
            "access_token": "at",
            "token_type": "Bearer",
            "id_token": jwt.signWithKid("ES256", $c, $pem, "k1")
        });
        web.sendJson($ctx, 200, $t);
    });
    def srv as httpd.Server init httpd.listen("127.0.0.1:0");
    def t as task of null init spawn {
        web.serveOn($app, $srv);
    };
    task.discard($t);
    return ["http://" + httpd.address($srv), $jwks];
}

func testOidcSignIn() {
    if (not haveDb()) {
        return;
    }
    def nonces as kv.Store init kv.open();
    def idp as list of string init fakeProvider($nonces);
    def c as oauth.Config;
    $c.tokenUrl = $idp[0] + "/token";
    $c.authorizeUrl = "https://id.example/authorize";
    $c.clientId = "lore";
    $c.clientSecret = "secret";
    $c.scope = "openid profile email groups";
    def s as oidc.Settings init oidc.Settings{
        on: true,
        issuer: "https://id.example",
        clientId: "lore",
        clientSecret: "secret",
        scope: "openid profile email groups",
        userClaim: "preferred_username",
        groupsClaim: "groups",
        emailClaim: "email",
        redirectUrl: "http://127.0.0.1/oidc/callback"
    };
    def r as Running init startOidc(
        $s,
        oidc.Provider{config: $c, issuer: "https://id.example", jwks: $idp[1], endSession: ""});
    def b as Browser init browser($r);
    def go as http.Response init visitPage($b, "/login?next=%2Fwiki%2FHome");
    testing.assertEqual($go.status, 303);
    def at as string init http.header($go, "location");
    testing.assertTrue(strings.startsWith($at, "https://id.example/authorize?"));
    def q as map of string to string init uri.parseQuery($at[strings.indexOf($at, "?") + 1..]);
    testing.assertEqual($q["code_challenge_method"], "S256");
    # The provider signs for that nonce; lore checks it.
    kv.set($nonces, "nonce", $q["nonce"], 0);
    def back as http.Response init visitPage(
        $b,
        "/oidc/callback?code=c1&state=" + uri.encode($q["state"]));
    testing.assertEqual($back.status, 303);
    testing.assertEqual(http.header($back, "location"), "/wiki/Home");
    testing.assertContains(visitPage($b, "/wiki/Home").body, ">alice<");
    testing.assertEqual(visitPage($b, "/edit/Home").status, 200);
    testing.assertEqual(store.ssoGroups($r.w.st, "alice")[0], "editors");
    # The same answer twice: the second is refused.
    testing.assertEqual(
        visitPage($b, "/oidc/callback?code=c1&state=" + uri.encode($q["state"])).status,
        403);
    # Another sign-in whose ID token carries a wrong nonce.
    def b2 as Browser init browser($r);
    def go2 as string init http.header(visitPage($b2, "/login"), "location");
    def q2 as map of string to string init uri.parseQuery($go2[strings.indexOf($go2, "?") + 1..]);
    kv.set($nonces, "nonce", "not-it", 0);
    def refused as http.Response init visitPage(
        $b2,
        "/oidc/callback?code=c2&state=" + uri.encode($q2["state"]));
    testing.assertEqual($refused.status, 403);
    testing.assertContains($refused.body, "nonce");
    # No passwords in oidc mode.
    testing.assertEqual(visitPage($b, "/password").status, 404);
    stop($r);
}

func testAGeneratedPasswordMustBeChanged() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def b as Browser init browser($r);
    def in1 as http.Response init signIn($b, "newbie", "/");
    testing.assertEqual(http.header($in1, "location"), "/password");
    def home as http.Response init visitPage($b, "/");
    testing.assertEqual($home.status, 303);
    testing.assertEqual(http.header($home, "location"), "/password");
    def form as string init visitPage($b, "/password").body;
    testing.assertContains($form, "Your password was made for you");
    def short as http.Response init submit(
        $b,
        "/password",
        {"csrf": token($form), "current": PASSWORD, "new": "short", "repeat": "short"});
    testing.assertContains($short.body, "too short (minimum 12)");
    def done as http.Response init submit(
        $b,
        "/password",
        {
            "csrf": token($form),
            "current": PASSWORD,
            "new": "my very own password",
            "repeat": "my very own password"
        });
    testing.assertContains($done.body, "Your password is changed.");
    testing.assertEqual(visitPage($b, "/").status, 200);
    testing.assertFalse(store.user($r.w.st, "newbie").mustChange);
    stop($r);
}

func testTheLockOutAnswers429() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def b as Browser init browser($r);
    def t as string init token(visitPage($b, "/login").body);
    for (def i in 0..auth.LOCK_PER_USER) {
        submit($b, "/login", {"csrf": $t, "name": "ann", "password": "wrong", "next": "/"});
    }
    def locked as http.Response init submit(
        $b,
        "/login",
        {"csrf": $t, "name": "ann", "password": PASSWORD, "next": "/"});
    testing.assertEqual($locked.status, 429);
    testing.assertNotEqual(http.header($locked, "retry-after"), "");
    stop($r);
}

func testANextOutsideTheSiteIsIgnored() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def b as Browser init browser($r);
    testing.assertEqual(http.header(signIn($b, "ann", "//evil.example/"), "location"), "/");
    stop($r);
}

func testPasswordStrength() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def b as Browser init browser($r);
    signIn($b, "ann", "/");
    def t as string init token(visitPage($b, "/password").body);
    def h as map of string to string init cookieHeader($b);
    $h["X-CSRF-Token"] = $t;
    def resp as http.Response init http.post(
        $r.base + "/password/strength",
        "application/x-www-form-urlencoded",
        "password=correct%20horse%20battery%20staple",
        $h);
    testing.assertEqual($resp.status, 200);
    testing.assertContains($resp.body, '"label":"very strong"');
    testing.assertContains($resp.body, '"bits":');
    $h["X-CSRF-Token"] = "";
    testing.assertEqual(
        http.post($r.base + "/password/strength", "text/plain", "x", $h).status,
        403);
    stop($r);
}

# submitForm posts a page's first form (after `opening` it) with `fields`
# added to its hidden ones.
func submitForm(
    b as Browser,
    opening as string,
    target as string,
    fields as map of string to string) as http.Response {
    def body as string init visitPage($b, $opening).body;
    def form as map of string to string init {"csrf": token($body)};
    for (def m in regex.findAll('name="base_rev" value="([0-9]+)"', $body)) {
        $form["base_rev"] = $m.groups[0];
    }
    for (def k in $fields) {
        $form[$k] = $fields[$k];
    }
    return submit($b, $target, $form);
}

func testMoveAndTheRedirect() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def b as Browser init browser($r);
    signIn($b, "ann", "/");
    testing.assertContains(
        visitPage($b, "/wiki/Deck_guide").body,
        '<a href="/move/Deck_guide">Move</a>');
    def moved as http.Response init submitForm(
        $b,
        "/move/Deck_guide",
        "/move/Deck_guide",
        {"to": "deck handbook", "comment": "a better name"});
    testing.assertEqual($moved.status, 303);
    testing.assertEqual(http.header($moved, "location"), "/wiki/Deck_handbook");
    def old as http.Response init fetch($r, "/wiki/Deck_guide");
    testing.assertEqual($old.status, 301);
    testing.assertEqual(http.header($old, "location"), "/wiki/Deck_handbook?from=Deck_guide");
    def landed as string init fetch($r, "/wiki/Deck_handbook?from=Deck_guide").body;
    testing.assertContains($landed, "Redirected from Deck guide.");
    # The notice never repeats a page that is no redirect to here.
    testing.assertFalse(strings.contains(
        fetch($r, "/wiki/Deck_handbook?from=Home").body,
        "Redirected"));
    testing.assertContains(
        fetch($r, "/wiki/Deck_guide?redirect=no").body,
        "sends readers on to Deck handbook");
    # Home's link to the old name is not missing: the redirect exists.
    testing.assertContains(fetch($r, "/").body, '<a href="/wiki/Deck_guide">Deck guide</a>');
    testing.assertContains(
        fetch($r, "/history/Deck_handbook").body,
        "moved from Deck guide: a better name");
    testing.assertContains(fetch($r, "/all").body, "moved to Deck handbook");
    # A name taken by a page is refused.
    def taken as http.Response init submitForm(
        $b,
        "/move/Deck_handbook",
        "/move/Deck_handbook",
        {"to": "home"});
    testing.assertEqual($taken.status, 409);
    testing.assertContains($taken.body, "There is a page called Home already.");
    stop($r);
}

func testANameInAnotherCaseFindsItsPage() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def resp as http.Response init fetch($r, "/wiki/HOME?rev=1");
    testing.assertEqual($resp.status, 301);
    testing.assertEqual(http.header($resp, "location"), "/wiki/Home?rev=1");
    stop($r);
}

func testDeleteAndRestore() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def b as Browser init browser($r);
    signIn($b, "ann", "/");
    def confirm as string init visitPage($b, "/delete/Deck_guide").body;
    testing.assertContains($confirm, "<li>Home</li>");
    def gone as http.Response init submitForm(
        $b,
        "/delete/Deck_guide",
        "/delete/Deck_guide",
        {"comment": "obsolete"});
    testing.assertEqual($gone.status, 303);
    testing.assertEqual(fetch($r, "/wiki/Deck_guide").status, 404);
    testing.assertContains(fetch($r, "/").body, 'class="lore-missing">Deck guide</a>');
    def h as string init visitPage($b, "/history/Deck_guide").body;
    testing.assertContains($h, "deleted: obsolete");
    testing.assertContains($h, 'name="rev" value="1"');
    def back as http.Response init submit(
        $b,
        "/restore/Deck_guide",
        {"csrf": token($h), "rev": "1", "base_rev": "2"});
    testing.assertEqual($back.status, 303);
    testing.assertEqual(fetch($r, "/wiki/Deck_guide").status, 200);
    testing.assertContains(fetch($r, "/history/Deck_guide").body, "restored revision 1");
    # A form from before the restore is stale.
    def again as http.Response init submit(
        $b,
        "/restore/Deck_guide",
        {"csrf": token($h), "rev": "1", "base_rev": "2"});
    testing.assertEqual($again.status, 409);
    stop($r);
}

func testRecentChangesAndTheFeed() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def page as string init fetch($r, "/recent").body;
    testing.assertContains($page, '<a href="/wiki/Deck_guide">Deck guide</a>');
    testing.assertContains($page, '<a href="/wiki/Home?rev=2">2</a>');
    testing.assertContains($page, 'href="/recent.xml"');
    # Not signed in: no names.
    testing.assertFalse(strings.contains($page, "alice"));
    def b as Browser init browser($r);
    signIn($b, "ann", "/");
    testing.assertContains(visitPage($b, "/recent").body, "<td>alice</td>");
    def xml as http.Response init fetch($r, "/recent.xml");
    testing.assertEqual($xml.status, 200);
    testing.assertContains(http.header($xml, "content-type"), "application/atom+xml");
    def f as feed.Feed init feed.parse($xml.body);
    testing.assertEqual(len($f.entries), 3);
    testing.assertEqual($f.entries[0].link, "https://wiki.example/wiki/Deck_guide?rev=1");
    testing.assertFalse(strings.contains($xml.body, "alice"));
    stop($r);
}

func testPresence() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def ann as Browser init browser($r);
    signIn($ann, "ann", "/");
    visitPage($ann, "/edit/Home");
    def bob as Browser init browser($r);
    signIn($bob, "newbie", "/");
    # Anyone not signed in hears only that someone is editing.
    testing.assertContains(fetch($r, "/").body, "This page is being edited.");
    def editor as Browser init browser($r);
    signIn($editor, "rob", "/");
    def seen as string init visitPage($editor, "/").body;
    testing.assertContains($seen, "ann (since ");
    testing.assertContains($seen, " UTC) is editing this page.");
    # The heartbeat answers who else is editing; leaving ends it.
    def t as string init token(visitPage($ann, "/edit/Home").body);
    def h as map of string to string init cookieHeader($ann);
    $h["X-CSRF-Token"] = $t;
    def beat as http.Response init http.post(
        $r.base + "/presence/Home",
        "application/x-www-form-urlencoded",
        "",
        $h);
    testing.assertEqual($beat.status, 200);
    testing.assertContains($beat.body, '"editing":""');
    http.post($r.base + "/presence/Home", "application/x-www-form-urlencoded", "leave=1", $h);
    testing.assertFalse(strings.contains(fetch($r, "/").body, "being edited"));
    stop($r);
}

func testGrantsDecideTheButtonsAndTheRoutes() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def ann as Browser init browser($r);
    signIn($ann, "ann", "/");
    testing.assertContains(visitPage($ann, "/wiki/Deck_guide").body, ">Move</a>");
    # Review required on the guide: the editor may neither save nor move it.
    store.setPolicy($r.w.st, "Deck guide", "required");
    def page as string init visitPage($ann, "/wiki/Deck_guide").body;
    testing.assertContains($page, ">Edit</a>");
    testing.assertFalse(strings.contains($page, ">Move</a>"));
    # The edit form offers a draft, not a save.
    def form as http.Response init visitPage($ann, "/edit/Deck_guide");
    testing.assertEqual($form.status, 200);
    testing.assertContains($form.body, 'value="draft">Save draft</button>');
    testing.assertFalse(strings.contains($form.body, 'value="save">'));
    testing.assertEqual(visitPage($ann, "/move/Deck_guide").status, 403);
    # Home is not under the policy.
    testing.assertEqual(visitPage($ann, "/edit/Home").status, 200);
    # A reader with no group edits nothing.
    def rob as Browser init browser($r);
    signIn($rob, "rob", "/");
    def denied as http.Response init visitPage($rob, "/edit/Home");
    testing.assertEqual($denied.status, 403);
    testing.assertContains($denied.body, "You may not edit Home.");
    stop($r);
}

func testTheGroupsPage() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def ann as Browser init browser($r);
    signIn($ann, "ann", "/");
    testing.assertFalse(strings.contains(visitPage($ann, "/").body, ">Groups</a>"));
    testing.assertEqual(visitPage($ann, "/groups").status, 403);
    def boss as Browser init browser($r);
    signIn($boss, "boss", "/");
    def page as string init visitPage($boss, "/groups").body;
    testing.assertContains($page, "<strong>editors</strong>");
    testing.assertContains($page, "edit on the whole wiki");
    def t as string init token($page);
    testing.assertContains(
        submit(
            $boss,
            "/groups",
            {"csrf": $t, "action": "add-group", "group": "team", "description": "x"}).body,
        "Added the group team.");
    submit($boss, "/groups", {"csrf": $t, "action": "add-member", "group": "team", "user": "rob"});
    def granted as http.Response init submit(
        $boss,
        "/groups",
        {"csrf": $t, "action": "grant", "group": "team", "prefix": "deck_guide", "perms": "edit"});
    testing.assertContains($granted.body, "edit on Deck guide");
    # rob, in the team now, edits the guide and nothing else.
    def rob as Browser init browser($r);
    signIn($rob, "rob", "/");
    testing.assertEqual(visitPage($rob, "/edit/Deck_guide").status, 200);
    testing.assertEqual(visitPage($rob, "/edit/Home").status, 403);
    def bad as http.Response init submit(
        $boss,
        "/groups",
        {"csrf": $t, "action": "grant", "group": "team", "prefix": "", "perms": "write"});
    testing.assertEqual($bad.status, 400);
    testing.assertContains($bad.body, "is no permission");
    def last as http.Response init submit(
        $boss,
        "/groups",
        {"csrf": $t, "action": "remove-member", "group": "admins", "user": "boss"});
    testing.assertContains($last.body, "no admin left");
    stop($r);
}

# proposalFields opens a proposal's form and returns its fields as a browser
# sends them.
func proposalFields(b as Browser, url as string) as map of string to string {
    def body as string init visitPage($b, $url).body;
    def fmt as list of regex.Match init regex.findAll('name="text_format" value="([a-z]+)"', $body);
    def text as list of regex.Match init regex.findAll(
        '(?s)name="body" rows="24">(.*?)</textarea>',
        $body);
    def comment as list of regex.Match init regex.findAll(
        'name="comment" maxlength="300" value="([^"]*)"',
        $body);
    return {
        "csrf": token($body),
        "text_format": $fmt[0].groups[0],
        "format": $fmt[0].groups[0],
        "body": html.unescape($text[0].groups[0]),
        "comment": html.unescape($comment[0].groups[0])
    };
}

func testADraftReviewedAndPublished() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    store.setPolicy($r.w.st, "Deck guide", "required");
    def ann as Browser init browser($r);
    signIn($ann, "ann", "/");
    def f as map of string to string init openEditor($ann, "Deck_guide");
    $f["body"] = "Deck guide\n==========\n\nA draft.\n";
    $f["comment"] = "a first draft";
    $f["action"] = "draft";
    def saved as http.Response init submit($ann, "/edit/Deck_guide", $f);
    testing.assertEqual($saved.status, 303);
    def url as string init regex.replace('\?.*$', http.header($saved, "location"), "");
    testing.assertTrue(regex.matches('^/proposals/[0-9]+$', $url));
    def mine as string init visitPage($ann, $url + "?saved=draft").body;
    testing.assertContains($mine, "Your proposal for Deck guide (draft)");
    testing.assertContains($mine, "Saved.");
    testing.assertContains($mine, 'value="ask">Ask for review</button>');
    testing.assertFalse(strings.contains($mine, 'value="publish"'));
    # The edit form of the page opens the proposal.
    testing.assertEqual(http.header(visitPage($ann, "/edit/Deck_guide"), "location"), $url);
    # Readers see the published page only; a draft is hidden from others.
    testing.assertFalse(strings.contains(fetch($r, "/wiki/Deck_guide").body, "A draft."));
    def boss as Browser init browser($r);
    signIn($boss, "boss", "/");
    testing.assertEqual(visitPage($boss, $url).status, 404);
    # Asked for review, it waits for the reviewer, who proofreads and publishes.
    def g as map of string to string init proposalFields($ann, $url);
    $g["action"] = "ask";
    testing.assertEqual(submit($ann, $url, $g).status, 303);
    testing.assertContains(
        visitPage($boss, "/wiki/Deck_guide").body,
        "A proposal by ann waits for review.");
    testing.assertContains(
        visitPage($boss, "/proposals").body,
        ">Deck guide</a> <span class=\"lore-meta\">by ann");
    def h as map of string to string init proposalFields($boss, $url);
    testing.assertEqual($h["body"], "Deck guide\n==========\n\nA draft.\n");
    $h["body"] = "Deck guide\n==========\n\nA draft, proofread.\n";
    $h["action"] = "publish";
    def published as http.Response init submit($boss, $url, $h);
    testing.assertEqual($published.status, 303);
    testing.assertEqual(http.header($published, "location"), "/wiki/Deck_guide");
    testing.assertContains(fetch($r, "/wiki/Deck_guide").body, "A draft, proofread.");
    def history as string init visitPage($boss, "/history/Deck_guide").body;
    testing.assertContains($history, "<td>ann</td>");
    testing.assertContains($history, "a first draft; reviewed by boss");
    testing.assertEqual(visitPage($ann, $url).status, 404);
    stop($r);
}

func testAnOutdatedProposalIsAConflict() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def ann as Browser init browser($r);
    signIn($ann, "ann", "/");
    def f as map of string to string init openEditor($ann, "Home");
    $f["body"] = "# Home\n\nMy version.\n";
    $f["action"] = "draft";
    def url as string init regex.replace(
        '\?.*$',
        http.header(submit($ann, "/edit/Home", $f), "location"),
        "");
    # Someone publishes first.
    store.save(
        $r.w.st,
        store.Save{
            name: "Home",
            format: "markdown",
            body: "# Home\n\nTheirs.\n",
            title: "Home",
            links: [],
            author: "dave",
            via: "test",
            comment: "",
            baseRev: 2
        });
    def form as string init visitPage($ann, $url).body;
    testing.assertContains(
        $form,
        "The page changed since this proposal: revision 2 to 3, by dave.");
    testing.assertContains($form, 'value="rebase">Rebase</button>');
    def g as map of string to string init proposalFields($ann, $url);
    $g["action"] = "publish";
    def refused as http.Response init submit($ann, $url, $g);
    testing.assertEqual($refused.status, 409);
    testing.assertContains($refused.body, "Nothing was published");
    testing.assertContains($refused.body, "Theirs.");
    testing.assertContains(fetch($r, "/").body, "Theirs.");
    $g["action"] = "rebase";
    submit($ann, $url, $g);
    $g = proposalFields($ann, $url);
    $g["action"] = "publish";
    testing.assertEqual(submit($ann, $url, $g).status, 303);
    testing.assertContains(fetch($r, "/").body, "My version.");
    stop($r);
}

func testDiscardingADraft() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def ann as Browser init browser($r);
    signIn($ann, "ann", "/");
    def f as map of string to string init openEditor($ann, "Brand_new");
    $f["body"] = "Not yet.\n";
    $f["action"] = "draft";
    def url as string init regex.replace(
        '\?.*$',
        http.header(submit($ann, "/edit/Brand_new", $f), "location"),
        "");
    testing.assertEqual(fetch($r, "/wiki/Brand_new").status, 404);
    testing.assertContains(
        visitPage($ann, "/proposals").body,
        ">Brand new</a> <span class=\"lore-meta\">draft, a new page");
    def g as map of string to string init proposalFields($ann, $url);
    $g["action"] = "discard";
    testing.assertEqual(submit($ann, $url, $g).status, 303);
    testing.assertEqual(visitPage($ann, $url).status, 404);
    stop($r);
}

func testSearch() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    testing.assertContains(fetch($r, "/").body, 'role="search" method="get" action="/search"');
    def found as string init fetch($r, "/search?q=back+home").body;
    testing.assertContains($found, '<a href="/wiki/Deck_guide">Deck guide</a>');
    testing.assertContains($found, 'value="back home"');
    testing.assertContains(
        fetch($r, "/search?q=nowhere+zzz").body,
        "No page holds every one of these words.");
    testing.assertEqual(fetch($r, "/search").status, 200);
    # A hostile query comes back escaped.
    testing.assertFalse(strings.contains(fetch($r, "/search?q=%3Cscript%3Ex").body, "<script>x"));
    stop($r);
}

func testBacklinks() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    testing.assertContains(
        fetch($r, "/wiki/Deck_guide").body,
        '<a href="/backlinks/Deck_guide">What links here</a>');
    def back as string init fetch($r, "/backlinks/Deck_guide").body;
    testing.assertContains($back, "Pages that link to Deck guide");
    testing.assertContains($back, '<a href="/wiki/Home">Home</a>');
    testing.assertContains(fetch($r, "/backlinks/Unlinked").body, "No page links to Unlinked.");
    testing.assertContains(fetch($r, "/backlinks/Nowhere").body, '<a href="/wiki/Home">Home</a>');
    testing.assertEqual(fetch($r, "/backlinks/deck%20guide").status, 301);
    stop($r);
}

# asUser fetches a page as the proxy would forward it for `user`.
func asUser(r as Running, target as string, user as string, groups as string) as http.Response {
    return http.get($r.base + $target, {"Remote-User": $user, "Remote-Groups": $groups});
}

func testSsoTheProxyNamesTheUser() {
    if (not haveDb()) {
        return;
    }
    def r as Running init startSso(["127.0.0.1"]);
    def page as string init asUser($r, "/", "carol", "editors").body;
    testing.assertContains($page, "<span>carol</span>");
    testing.assertContains($page, '<a href="/edit/Home">Edit</a>');
    # lore records the user, and the groups for their tokens.
    testing.assertTrue(store.hasUser($r.w.st, "carol"));
    testing.assertEqual(store.ssoGroups($r.w.st, "carol")[0], "editors");
    # Without the editors group, no Edit; the groups count on every request.
    def reader as string init asUser($r, "/", "carol", "staff").body;
    testing.assertFalse(strings.contains($reader, ">Edit</a>"));
    testing.assertEqual(asUser($r, "/edit/Home", "carol", "staff").status, 403);
    # From the proxy without a user: anonymous.
    testing.assertContains(fetch($r, "/").body, 'href="/login">Sign in</a>');
    # No passwords in sso mode; /login answers 403 to a request without a user.
    testing.assertEqual(asUser($r, "/password", "carol", "").status, 404);
    testing.assertEqual(fetch($r, "/login").status, 403);
    testing.assertEqual(
        http.header(asUser($r, "/login?next=%2Fall", "carol", ""), "location"),
        "/all");
    stop($r);
}

func testSsoAnEditThroughTheProxy() {
    if (not haveDb()) {
        return;
    }
    def r as Running init startSso(["127.0.0.1"]);
    def h as map of string to string init {"Remote-User": "carol", "Remote-Groups": "editors"};
    def form as http.Response init http.get($r.base + "/edit/Home", $h);
    def jar as string init "";
    for (def m in regex.findAll(
        '(?:^|, ?)(lore|csrf)=([^;,]*)',
        http.header($form, "set-cookie"))) {
        $jar = $jar + $m.groups[0] + "=" + $m.groups[1] + "; ";
    }
    $h["Cookie"] = $jar;
    def found as list of regex.Match init regex.findAll(
        'name="base_rev" value="([0-9]+)"',
        $form.body);
    def base as string init $found[0].groups[0];
    def body as string init "csrf=" + uri.encode(token($form.body)) + "&base_rev=" + $base +
        "&text_format=markdown&format=markdown&action=save&comment=&body=" +
        uri.encode("Edited by carol.\n");
    def saved as http.Response init http.post(
        $r.base + "/edit/Home",
        "application/x-www-form-urlencoded",
        $body,
        $h);
    testing.assertEqual($saved.status, 303);
    testing.assertEqual(store.revision($r.w.st, "Home", 3).author, "carol");
    def out as http.Response init http.post(
        $r.base + "/logout",
        "application/x-www-form-urlencoded",
        "csrf=" + uri.encode(token($form.body)),
        $h);
    testing.assertEqual(http.header($out, "location"), "https://auth.example/logout");
    stop($r);
}

# The headers from anywhere but the proxy are refused, not ignored.
func testSsoHeadersAroundTheProxyAreRefused() {
    if (not haveDb()) {
        return;
    }
    def r as Running init startSso(["10.0.0.0/8"]);
    def spoofed as http.Response init asUser($r, "/", "admin", "admins");
    testing.assertEqual($spoofed.status, 403);
    testing.assertContains($spoofed.body, "did not come through the wiki");
    testing.assertEqual(fetch($r, "/").status, 200);
    testing.assertFalse(store.hasUser($r.w.st, "admin"));
    stop($r);
}

func testDocumentsOfAPage() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    for (def f in ["pdf", "docx", "odt"]) {
        def resp as http.BytesResponse init http.getBytes($r.base + "/" + $f + "/Deck_guide", {});
        testing.assertEqual($resp.status, 200);
        testing.assertEqual($resp.headers["content-type"], MEDIA_TYPES[$f]);
        testing.assertContains($resp.headers["content-disposition"], "Deck_guide." + $f);
    }
    testing.assertEqual(fetch($r, "/pdf/Nowhere").status, 404);
    testing.assertContains(fetch($r, "/wiki/Home").body, '<a href="/pdf/Home">PDF</a>');
    stop($r);
}

# --- the API -------------------------------------------------------------------------

func apiToken(
    r as Running,
    name as string,
    user as string,
    scope as string,
    prefix as string) as string {
    return api.makeToken(
        $r.w.st,
        store.Token{
            name: $name,
            user: $user,
            scope: $scope,
            prefix: $prefix,
            createdAt: "",
            expiresAt: "",
            lastUsedAt: ""
        });
}

func bearer(t as string) as map of string to string {
    return {"Authorization": "Bearer " + $t};
}

func withHeaders(
    a as map of string to string,
    b as map of string to string) as map of string to string {
    def out as map of string to string init $a;
    for (def k in $b) {
        $out[$k] = $b[$k];
    }
    return $out;
}

func apiPut(
    r as Running,
    target as string,
    body as string,
    h as map of string to string) as http.Response {
    return http.put($r.base + "/api/v1" + $target, "application/json", $body, $h);
}

func apiPost(
    r as Running,
    target as string,
    body as string,
    h as map of string to string) as http.Response {
    return http.post($r.base + "/api/v1" + $target, "application/json", $body, $h);
}

func apiGet(r as Running, target as string, h as map of string to string) as http.Response {
    return http.get($r.base + "/api/v1" + $target, $h);
}

func testApiReads() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def listing as json.Value init json.decode(apiGet($r, "/pages", {}).body);
    testing.assertEqual(json.asInt($listing, "/total"), 2);
    def page as http.Response init apiGet($r, "/pages/Deck_guide/Setup", {});
    testing.assertEqual($page.status, 404);
    def home as http.Response init apiGet($r, "/pages/home", {});
    testing.assertEqual($home.status, 200);
    testing.assertEqual(http.header($home, "etag"), "\"2\"");
    def d as json.Value init json.decode($home.body);
    testing.assertEqual(json.asString($d, "/name"), "Home");
    testing.assertEqual(json.asStrings($d, "/links"), ["Deck guide", "Nowhere", "Later"]);
    # Names only to token holders.
    testing.assertFalse(json.has($d, "/author"));
    def t as string init apiToken($r, "reader", "rob", "read", "");
    testing.assertEqual(
        json.asString(json.decode(apiGet($r, "/pages/Home", bearer($t)).body), "/author"),
        "alice");
    testing.assertContains(
        json.asString(json.decode(apiGet($r, "/pages/Home?format=html", {}).body), "/html"),
        '<a href="/wiki/Deck_guide">');
    testing.assertEqual(json.asInt(json.decode(apiGet($r, "/history/Home", {}).body), "/total"), 2);
    testing.assertContains(apiGet($r, "/backlinks/Deck_guide", {}).body, '"linkedFrom":["Home"]');
    testing.assertContains(apiGet($r, "/search?q=home", {}).body, '"name":"Deck guide"');
    testing.assertContains(apiGet($r, "/changes?since=1", {}).body, '"page":"Home"');
    def rendered as http.Response init apiPost(
        $r,
        "/render",
        '{"body": "*hi*", "format": "markdown"}',
        {});
    testing.assertContains(json.asString(json.decode($rendered.body), "/html"), "<em>hi</em>");
    testing.assertContains(
        apiPost($r, "/convert", '{"body": "*hi*", "from": "markdown", "to": "rst"}', {}).body,
        '"body":"*hi*\n"');
    # A browser's session cookie without a token is refused.
    testing.assertEqual(apiGet($r, "/pages", {"Cookie": cookieName() + "=x"}).status, 401);
    # The API's description is public, signed in or not.
    testing.assertEqual(
        apiGet($r, "/openapi.json", {"Cookie": cookieName() + "=x"}).body,
        fs.readString("static/openapi.json"));
    stop($r);
}

func testApiWritesNeedTheRevision() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def ann as map of string to string init bearer(apiToken($r, "ann-edit", "ann", "edit", ""));
    def text as string init '{"body": "# Home\n\nFrom the API.\n", "comment": "by api"}';
    testing.assertEqual(apiPut($r, "/pages/Home", $text, {}).status, 401);
    testing.assertEqual(apiPut($r, "/pages/Home", $text, $ann).status, 428);
    def stale as http.Response init apiPut(
        $r,
        "/pages/Home",
        $text,
        withHeaders($ann, {"If-Match": "\"1\""}));
    testing.assertEqual($stale.status, 412);
    testing.assertContains($stale.body, '"currentRev":2');
    def ok as http.Response init apiPut(
        $r,
        "/pages/Home",
        $text,
        withHeaders($ann, {"If-Match": "\"2\""}));
    testing.assertEqual($ok.status, 200);
    testing.assertEqual(http.header($ok, "etag"), "\"3\"");
    def r3 as store.Revision init store.revision($r.w.st, "Home", 3);
    testing.assertEqual($r3.author, "ann");
    testing.assertEqual($r3.via, "token ann-edit");
    testing.assertEqual(fetch($r, "/").status, 200);
    testing.assertContains(fetch($r, "/").body, "From the API.");
    # Create: If-None-Match: *, once.
    def create as map of string to string init withHeaders($ann, {"If-None-Match": "*"});
    testing.assertEqual(apiPut($r, "/pages/Api_page", '{"body": "New."}', $create).status, 201);
    testing.assertEqual(apiPut($r, "/pages/Api_page", '{"body": "Again."}', $create).status, 412);
    # Move, restore, delete take If-Match too.
    def moved as http.Response init apiPost(
        $r,
        "/move/Api_page",
        '{"to": "Api page moved"}',
        withHeaders($ann, {"If-Match": "\"1\""}));
    testing.assertEqual($moved.status, 200);
    testing.assertContains($moved.body, '"name":"Api page moved"');
    def restored as http.Response init apiPost(
        $r,
        "/restore/Home",
        '{"rev": 1}',
        withHeaders($ann, {"If-Match": "\"3\""}));
    testing.assertEqual($restored.status, 200);
    def gone as http.Response init http.delete(
        $r.base + "/api/v1/pages/Api_page_moved",
        withHeaders($ann, {"If-Match": "\"2\""}));
    testing.assertEqual($gone.status, 200);
    testing.assertEqual(apiGet($r, "/pages/Api_page_moved", {}).status, 404);
    stop($r);
}

# A token is its user narrowed: by its scope and its prefix.
func testApiTokensNarrow() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def text as string init '{"body": "Changed."}';
    def readOnly as map of string to string init withHeaders(
        bearer(apiToken($r, "ann-read", "ann", "read", "")),
        {"If-Match": "\"1\""});
    testing.assertEqual(apiPut($r, "/pages/Deck_guide", $text, $readOnly).status, 403);
    def rob as map of string to string init withHeaders(
        bearer(apiToken($r, "rob-edit", "rob", "edit", "")),
        {"If-Match": "\"1\""});
    testing.assertEqual(apiPut($r, "/pages/Deck_guide", $text, $rob).status, 403);
    def guideOnly as string init apiToken($r, "ann-guide", "ann", "edit", "Deck guide");
    testing.assertEqual(
        apiPut(
            $r,
            "/pages/Home",
            $text,
            withHeaders(bearer($guideOnly), {"If-Match": "\"2\""})).status,
        403);
    testing.assertEqual(
        apiPut(
            $r,
            "/pages/Deck_guide",
            '{"body": "Deck guide\n==========\n\nChanged.\n"}',
            withHeaders(bearer($guideOnly), {"If-Match": "\"1\""})).status,
        200);
    testing.assertEqual(apiGet($r, "/users", bearer($guideOnly)).status, 403);
    stop($r);
}

func testApiAdministration() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def boss as map of string to string init bearer(apiToken(
        $r,
        "boss-admin",
        "boss",
        "admin",
        ""));
    def added as http.Response init apiPost(
        $r,
        "/users",
        '{"name": "dora", "role": "edit"}',
        $boss);
    testing.assertEqual($added.status, 201);
    testing.assertTrue(strings.contains($added.body, '"password":'));
    testing.assertEqual(store.userGroups($r.w.st, "dora"), ["editors"]);
    def made as http.Response init apiPost(
        $r,
        "/tokens",
        '{"name": "dora-bot", "user": "dora", "scope": "edit"}',
        $boss);
    testing.assertEqual($made.status, 201);
    def dora as string init json.asString(json.decode($made.body), "/token");
    testing.assertTrue(strings.startsWith($dora, "lore_"));
    testing.assertContains(apiGet($r, "/tokens", $boss).body, '"name":"dora-bot"');
    testing.assertFalse(strings.contains(apiGet($r, "/tokens", $boss).body, $dora));
    testing.assertEqual(apiGet($r, "/tokens", bearer($dora)).status, 403);
    testing.assertEqual(apiPost($r, "/groups", '{"name": "team"}', $boss).status, 201);
    testing.assertEqual(
        apiPut(
            $r,
            "/grants",
            '{"group": "team", "prefix": "Deck guide", "perms": ["edit"]}',
            $boss).status,
        200);
    testing.assertEqual(
        apiPut($r, "/policies", '{"prefix": "Deck guide", "review": "required"}', $boss).status,
        200);
    testing.assertContains(apiGet($r, "/policies", $boss).body, '"review":"required"');
    testing.assertEqual(http.delete($r.base + "/api/v1/tokens/dora-bot", $boss).status, 204);
    testing.assertEqual(apiGet($r, "/pages/Home", bearer($dora)).status, 200);
    testing.assertFalse(strings.contains(apiGet($r, "/pages/Home", bearer($dora)).body, "author"));
    stop($r);
}

func testApiPurgeAuditAndAnonymize() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def boss as map of string to string init bearer(apiToken($r, "boss-all", "boss", "admin", ""));
    def ann as map of string to string init bearer(apiToken($r, "ann-all", "ann", "edit", ""));
    # Seen once, so a rendering of revision 1 is in the cache.
    testing.assertEqual(fetch($r, "/wiki/Home?rev=1").status, 200);
    def why as string init '{"rev": 1, "reason": "a pasted secret"}';
    testing.assertEqual(apiPost($r, "/purge/Home", $why, $ann).status, 403);
    testing.assertEqual(apiPost($r, "/purge/Home", '{"rev": 2, "reason": "x"}', $boss).status, 422);
    testing.assertEqual(apiPost($r, "/purge/Home", '{"rev": 1}', $boss).status, 422);
    testing.assertEqual(apiPost($r, "/purge/Home", $why, $boss).status, 200);
    testing.assertEqual(apiPost($r, "/purge/Home", $why, $boss).status, 422);
    def old as http.Response init fetch($r, "/wiki/Home?rev=1");
    testing.assertContains($old.body, "Its text was purged.");
    testing.assertContains(fetch($r, "/history/Home").body, "purged");
    testing.assertContains(apiGet($r, "/pages/Home?rev=1", {}).body, '"purged":true');
    testing.assertContains(apiGet($r, "/history/Home", {}).body, '"purged":true');
    testing.assertEqual(apiGet($r, "/audit", $ann).status, 403);
    testing.assertContains(apiGet($r, "/audit", $boss).body, '"reason":"a pasted secret"');
    # Anonymizing works in either mode; it needs a reason.
    def target as string init $r.base + "/api/v1/users/alice?anonymize=true";
    testing.assertEqual(http.delete($target, $boss).status, 422);
    def gone as http.Response init http.delete($target + "&reason=asked", $boss);
    testing.assertEqual($gone.status, 200);
    testing.assertContains($gone.body, '"replacedBy":"former user 1"');
    testing.assertEqual(store.revision($r.w.st, "Home", 2).author, "former user 1");
    testing.assertContains(apiGet($r, "/audit", $boss).body, '"action":"anonymize"');
    stop($r);
}

func testApiProposals() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    store.setPolicy($r.w.st, "Deck guide", "required");
    def ann as map of string to string init bearer(apiToken($r, "ann-p", "ann", "edit", ""));
    def refused as http.Response init apiPut(
        $r,
        "/pages/Deck_guide",
        '{"body": "x"}',
        withHeaders($ann, {"If-Match": "\"1\""}));
    testing.assertEqual($refused.status, 403);
    testing.assertContains($refused.body, "need a review");
    def p as http.Response init apiPost(
        $r,
        "/proposals",
        '{"page": "Deck guide", "format": "rst", "base": 1, "comment": "please", ' +
            '"body": "Deck guide\n==========\n\nProposed.\n"}',
        $ann);
    testing.assertEqual($p.status, 201);
    def id as int init json.asInt(json.decode($p.body), "/id");
    testing.assertEqual(apiPost($r, "/proposals/{$id}/review", "", $ann).status, 200);
    def boss as map of string to string init bearer(apiToken($r, "boss-p", "boss", "admin", ""));
    testing.assertContains(apiGet($r, "/proposals", $boss).body, '"toReview":[{');
    def pub as http.Response init apiPost($r, "/proposals/{$id}/publish", "", $boss);
    testing.assertEqual($pub.status, 200);
    testing.assertEqual(store.revision($r.w.st, "Deck guide", 2).author, "ann");
    testing.assertEqual(apiGet($r, "/proposals/{$id}", $ann).status, 404);
    stop($r);
}

# openapi.json describes every route the API registers, and nothing else.
func testOpenapiDescribesEveryRoute() {
    if (not haveDb()) {
        return;
    }
    def r as Running init start();
    def doc as json.Value init json.decode(fs.readString("static/openapi.json"));
    def described as list of string;
    for (def p in json.keys($doc, "/paths")) {
        for (def m in json.keys(
            $doc,
            "/paths/" + strings.replace(strings.replace($p, "~", "~0"), "/", "~1"))) {
            $described[] = strings.upper($m) + " " + $p;
        }
    }
    def registered as list of string;
    for (def rt in api.build($r.w.api).routes) {
        def pattern as string init regex.replace(
            '\*([a-z]+)',
            regex.replace(':([a-z]+)', $rt.pattern, '{$1}'),
            '{$1}');
        $registered[] = $rt.method + " " + $pattern;
    }
    testing.assertEqual(lists.sort($described), lists.sort($registered));
    testing.assertEqual(
        json.asString(json.decode(apiGet($r, "/openapi.json", {}).body), "/openapi"),
        "3.1.0");
    stop($r);
}
