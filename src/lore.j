# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1
# pragma-jennifer-capability: net
# pragma-jennifer-capability: sql

/**
 * The `lore` command: argument parsing and the subcommands. `bin/lore` hands
 * it the install directory and the command line.
 * @module lore
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use io;
use path;
use strings;
use lists;
use maps;
use task;
use time;
use regex;
use fs;
use kv;
use convert;
import "args.j" as args;
import "log.j" as log;
import "doctree.j" as doctree;
import "http.j" as http;
import "@jennifer/themes/themefile.j" as themefile;
import "./version.j" as version;
import "./config.j" as config;
import "./names.j" as names;
import "./markup.j" as markup;
import "./links.j" as links;
import "./store.j" as store;
import "./cache.j" as cache;
import "./theme.j" as theme;
import "./view.j" as view;
import "./web.j" as site;
import "./importer.j" as importer;
import "./auth.j" as auth;
import "./perm.j" as perm;
import "./ops.j" as ops;
import "./check.j" as check;
import "./sso.j" as sso;
import "./oidc.j" as oidc;
import "./export.j" as ex;
import "./htmlsite.j" as htmlsite;
import "./books.j" as books;
import "./publish.j" as publish;
import "./api.j" as api;
import "./dump.j" as dump;
import "./metrics.j" as metrics;
import "kvstore.j" as kvstore;

/** The front page `lore init` writes. */
export def const WELCOME as string init "# Welcome\n\n" +
    "This is the front page of a new lore wiki. Pages are written in Markdown,\n" +
    "MyST or reStructuredText, and link to each other: [[Another page]] is a\n" +
    "page that does not exist yet, which the [missing pages](/missing) list.\n";

# The kinds of error that are the user's to fix: printed as one line, exit 1.
def const USER_ERRORS as list of string init [
    "config",
    "toml",
    "dotenv",
    "publish",
    "dump",
    "git",
    "docs",
    "doctree",
    "theme",
    "name",
    "store",
    "sql",
    "net",
    "fs",
    "conflict",
    "notfound",
    "value",
    "tengine",
    "args",
    "timeout",
    "oidc",
    "oauth"
];

func parser() as args.Parser {
    def p as args.Parser init args.parser("lore", "A small wiki in an SQL database.");
    $p = args.version($p, version.line());
    $p = args.flag(
        $p,
        "config",
        "c",
        "",
        "lore.toml to read (default: ./lore.toml, or LORE_CONFIG)");
    $p = args.command(
        $p,
        "init",
        "create the schema, a Home page and an admin user",
        args.parser(
            "lore init",
            "Create the schema, a Home page and an admin user (LORE_INIT_ADMIN, else admin)."));
    def serve as args.Parser init args.parser("lore serve", "Serve the wiki.");
    $serve = args.boolFlag($serve, "migrate", "", "apply pending schema migrations first");
    $serve = args.boolFlag($serve, "publish", "", "publish every [[publish]] target after changes");
    $p = args.command($p, "serve", "serve the wiki", $serve);
    $p = args.command(
        $p,
        "health",
        "ask a running server whether it is healthy",
        args.parser("lore health", "Ask a running server's /healthz."));
    def imp as args.Parser init args.parser(
        "lore import",
        "Import pages: source DIR (a source export), docx|odt FILE, dokuwiki DIR.");
    $imp = args.positional($imp, "kind", "source, docx, odt or dokuwiki");
    $imp = args.choices($imp, ["source", "docx", "odt", "dokuwiki"]);
    $imp = args.positional($imp, "path", "the folder (source, dokuwiki) or the file (docx, odt)");
    $imp = args.flag($imp, "name", "n", "", "docx, odt: the page (default: the file's name)");
    $imp = args.flag($imp, "prefix", "p", "", "dokuwiki: the folder the pages go under");
    $p = args.command($p, "import", "import pages", $imp);
    def conv as args.Parser init args.parser(
        "lore convert",
        "Save a page as a new revision in another format, as the editor's switch does.");
    $conv = args.positional($conv, "page", "the page");
    $conv = args.positional($conv, "format", "markdown, myst or rst");
    $conv = args.choices($conv, ["markdown", "myst", "rst"]);
    $conv = args.boolFlag($conv, "lossy", "", "convert even when the new format drops something");
    $conv = args.flag($conv, "comment", "m", "", "the revision's comment");
    $p = args.command($p, "convert", "save a page in another format", $conv);
    def exp as args.Parser init args.parser(
        "lore export",
        "Export the wiki: source OUT, html OUT, or pdf|docx|odt FILE (a book).");
    $exp = args.positional($exp, "kind", "source, html, pdf, docx or odt");
    $exp = args.choices($exp, ["source", "html", "pdf", "docx", "odt"]);
    $exp = args.positional($exp, "out", "the folder (source, html) or the file (a book)");
    $exp = args.flag($exp, "to", "", "", "source: markdown writes every page as CommonMark");
    $exp = args.boolFlag(
        $exp,
        "lossy",
        "",
        "source --to markdown: drop what CommonMark cannot hold");
    $exp = args.boolFlag($exp, "with-authors", "", "name who edited");
    $exp = args.boolFlag($exp, "bare", "", "source: no front matter");
    $exp = args.boolFlag($exp, "strict", "", "fail on a missing page (html) or a loss (pdf)");
    $exp = args.flag($exp, "prefix", "", "", "a book of the pages under this prefix only");
    $exp = args.boolFlag($exp, "pdfa", "", "pdf: PDF/A-2b (needs pdf_font)");
    $p = args.command($p, "export", "export the wiki", $exp);
    def pub as args.Parser init args.parser(
        "lore publish",
        "Publish one [[publish]] target, or every one.");
    $pub = args.positionalOpt($pub, "name", "", "the target");
    $p = args.command($p, "publish", "publish to the [[publish]] targets", $pub);
    def tok as args.Parser init args.parser(
        "lore token",
        "API tokens: add NAME --user U --scope S [--prefix P] [--expires 90d], list, remove NAME.");
    $tok = args.positional($tok, "action", "add, list or remove");
    $tok = args.choices($tok, ["add", "list", "remove"]);
    $tok = args.positionalOpt($tok, "name", "", "the token's name");
    $tok = args.flag($tok, "user", "u", "", "add: the user it acts as");
    $tok = args.flag($tok, "scope", "s", "read", "add: read, propose, edit, review or admin");
    $tok = args.flag($tok, "prefix", "p", "", "add: the only pages it may write (Deck guide/)");
    $tok = args.flag(
        $tok,
        "expires",
        "e",
        "",
        "add: how long it works, such as 90d (default: until removed)");
    $p = args.command($p, "token", "manage API tokens", $tok);
    def chk as args.Parser init args.parser(
        "lore check",
        "Check the schema, the revisions, the pages and their links, and templates_dir.");
    $chk = args.boolFlag(
        $chk,
        "settings",
        "",
        "print the merged configuration and where each value came from instead");
    $p = args.command($p, "check", "check the wiki for damage and broken links", $chk);
    def user as args.Parser init args.parser(
        "lore user",
        "Manage the users of a static wiki: add, passwd, remove, list.");
    $user = args.positional($user, "action", "add, passwd, remove or list");
    $user = args.choices($user, ["add", "passwd", "remove", "list"]);
    $user = args.positionalOpt($user, "name", "", "the user");
    $user = args.flag($user, "role", "r", "edit", "add: read, edit or admin");
    $user = args.choices($user, auth.ROLES);
    $user = args.boolFlag(
        $user,
        "password-stdin",
        "",
        "add, passwd: read the password from stdin instead of making one");
    $user = args.boolFlag(
        $user,
        "anonymize",
        "",
        "remove: replace the name on every revision with a placeholder");
    $user = args.flag($user, "reason", "", "", "remove --anonymize: why, for the audit");
    $p = args.command($p, "user", "manage users (static mode)", $user);
    def group as args.Parser init args.parser(
        "lore group",
        "Groups and their grants: add, remove, list, members, grant, revoke.");
    $group = args.positional($group, "action", "add, remove, list, members, grant or revoke");
    $group = args.choices($group, ["add", "remove", "list", "members", "grant", "revoke"]);
    $group = args.positionalOpt($group, "name", "", "the group");
    $group = args.positionalOpt($group, "prefix", "", "grant, revoke: the prefix (\"\" for all)");
    $group = args.positionalOpt($group, "perms", "", "grant: e.g. edit,review");
    $group = args.flag($group, "description", "d", "", "add: what the group is for");
    $group = args.listFlag($group, "add", "a", "members: users to add");
    $group = args.listFlag($group, "remove", "x", "members: users to take out");
    $p = args.command($p, "group", "manage groups and grants", $group);
    def policy as args.Parser init args.parser(
        "lore policy",
        "Review policies: set PREFIX optional|required|inherit, list.");
    $policy = args.positional($policy, "action", "set or list");
    $policy = args.choices($policy, ["set", "list"]);
    $policy = args.positionalOpt($policy, "prefix", "", "the prefix (\"\" for all)");
    $policy = args.positionalOpt($policy, "review", "", "optional, required or inherit");
    $p = args.command($p, "policy", "set where review is required", $policy);
    def purge as args.Parser init args.parser(
        "lore purge",
        "Blank one old revision's text (a pasted secret, spam), recorded in the audit.");
    $purge = args.positional($purge, "page", "the page");
    $purge = args.positional($purge, "rev", "the revision");
    $purge = args.flag($purge, "reason", "", "", "why, for the audit (required)");
    $p = args.command($p, "purge", "blank one revision's text", $purge);
    $p = args.command(
        $p,
        "audit",
        "list the purges and anonymizations",
        args.parser("lore audit", "List every purge and anonymization: when, what, who, why."));
    def dumpCmd as args.Parser init args.parser(
        "lore dump",
        "Write the whole wiki, users and hashes included, as JSON lines into a new 0600 file.");
    $dumpCmd = args.flag($dumpCmd, "out", "o", "", "the file to create (required)");
    $p = args.command($p, "dump", "back up the wiki into one file", $dumpCmd);
    def loadCmd as args.Parser init args.parser(
        "lore load",
        "Load a lore dump into an empty database (migrated first).");
    $loadCmd = args.positional($loadCmd, "file", "the dump");
    $p = args.command($p, "load", "fill an empty database from a dump", $loadCmd);
    return $p;
}

/**
 * Run a command line.
 * @param appDir {string} where lore is installed: `src/`, `templates/` and
 *     `static/` are below it
 * @param argv {list of string} the command line, the program first
 * @return {int} the exit status
 */
export func run(appDir as string, argv as list of string) as int {
    def r as args.Result;
    try {
        $r = args.parse(parser(), $argv);
    } catch (e) {
        io.eprintf("lore: %s\n", $e.message);
        return 2;
    }
    if ($r.done) {
        io.printf("%s", $r.helpText);
        if (not strings.endsWith($r.helpText, "\n")) {
            io.printf("\n");
        }
        return 0;
    }
    try {
        return dispatch($appDir, $r);
    } catch (e) {
        if (lists.contains(USER_ERRORS, $e.kind)) {
            io.eprintf("lore: %s\n", $e.message);
            return 1;
        }
        throw $e;
    }
}

func dispatch(appDir as string, r as args.Result) as int {
    match ($r.command) {
        when "init" { return cmdInit(config.load(args.asString($r, "config"))); }
        when "serve" { return cmdServe($appDir, $r); }
        when "health" { return cmdHealth(config.load(args.asString($r, "config"))); }
        when "check" { return cmdCheck($appDir, config.load(args.asString($r, "config")), $r); }
        when "import" { return cmdImport(config.load(args.asString($r, "config")), $r); }
        when "export" { return cmdExport($appDir, config.load(args.asString($r, "config")), $r); }
        when "token" { return cmdToken(config.load(args.asString($r, "config")), $r); }
        when "publish" { return cmdPublish($appDir, config.load(args.asString($r, "config")), $r); }
        when "user" { return cmdUser(config.load(args.asString($r, "config")), $r); }
        when "group" { return cmdGroup(config.load(args.asString($r, "config")), $r); }
        when "policy" { return cmdPolicy(config.load(args.asString($r, "config")), $r); }
        when "purge" { return cmdPurge(config.load(args.asString($r, "config")), $r); }
        when "convert" { return cmdConvert(config.load(args.asString($r, "config")), $r); }
        when "audit" { return cmdAudit(config.load(args.asString($r, "config"))); }
        when "dump" { return cmdDump(config.load(args.asString($r, "config")), $r); }
        when "load" { return cmdLoad(config.load(args.asString($r, "config")), $r); }
        else {
            io.printf("%s", args.usage(parser()));
            return 2;
        }
    }
}

# openStore opens the database and checks the schema: a newer lore's
# migrations stop it; pending ones are applied when `migrate`, else stop it.
func openStore(cfg as config.Config, migrate as bool, logger as log.Logger) as store.Store {
    def st as store.Store init store.open(config.str($cfg, "LORE_DATABASE"));
    $st.archived = config.flag($cfg, "archived");
    def s as store.Status init store.status($st);
    if (len($s.unknown) > 0) {
        throw Error{
            kind: "store",
            message: "the database was migrated by a newer lore (" +
                strings.join($s.unknown, ", ") + "); upgrade lore"
        };
    }
    if (len($s.pending) > 0) {
        if (not $migrate) {
            throw Error{
                kind: "store",
                message: "the database schema is not current (" +
                    strings.join($s.pending, ", ") + " pending); run lore serve --migrate"
            };
        }
        def n as int init store.migrate($st);
        log.info($logger, "migrated", {"applied": "{$n}"});
    }
    return $st;
}

/**
 * Write the front page, unless the wiki has pages.
 * @param st {store.Store} a migrated store
 * @param frontPage {string} the front page's name
 * @return {bool} true when it wrote it
 */
export func initPages(st as store.Store, frontPage as string) as bool {
    if (len(store.pages($st)) > 0) {
        return false;
    }
    def name as string init names.normalize($frontPage);
    def tree as doctree.Node init markup.parse("markdown", WELCOME);
    store.save(
        $st,
        store.Save{
            name: $name,
            format: "markdown",
            body: WELCOME,
            title: markup.title($tree, $name),
            links: links.targets($tree),
            author: "lore",
            via: "init",
            comment: "lore init",
            baseRev: 0
        });
    return true;
}

/** The admin `lore init` makes when `LORE_INIT_ADMIN` names none. */
export def const DEFAULT_ADMIN as string init "admin";

/**
 * Add the first user, an admin with a generated password to be changed at
 * the first sign-in, unless the wiki has users.
 * @param st {store.Store} a migrated store
 * @param name {string} the admin's name
 * @return {string} the generated password, `""` when the wiki had users
 * @throws {Error} kind "value" for a name that is no user name
 */
export func initAdmin(st as store.Store, name as string) as string {
    auth.checkName($name);
    if (len(store.users($st)) > 0) {
        return "";
    }
    def pw as string init auth.generate();
    store.addUser(
        $st,
        store.User{
            name: $name,
            passwordHash: auth.hash($pw),
            mustChange: true,
            email: "",
            lastSeenAt: ""
        });
    store.addMember($st, perm.ADMINS, $name);
    return $pw;
}

# adminName is the first admin's name: LORE_INIT_ADMIN, else DEFAULT_ADMIN.
func adminName(cfg as config.Config) as string {
    def name as string init config.str($cfg, "LORE_INIT_ADMIN");
    if ($name == "") {
        return DEFAULT_ADMIN;
    }
    return $name;
}

func cmdInit(cfg as config.Config) as int {
    def logger as log.Logger init log.toStderr("text", "info");
    def st as store.Store init openStore($cfg, true, $logger);
    if (initPages($st, config.str($cfg, "front_page"))) {
        io.printf("lore: created %s\n", config.str($cfg, "front_page"));
    } else {
        io.printf("lore: the wiki has pages already\n");
    }
    if (config.str($cfg, "mode") == "static") {
        def name as string init adminName($cfg);
        def pw as string init initAdmin($st, $name);
        if ($pw != "") {
            io.printf(
                "lore: created the admin %s with the password %s\n" +
                    "      (shown only now; it must be changed at the first sign-in)\n",
                $name,
                $pw);
        } else {
            io.printf("lore: the wiki has users already\n");
        }
    }
    store.close($st);
    return 0;
}

/**
 * The rate limits of a configuration, `[limits]`: each at least 1.
 * @param cfg {config.Config} the configuration
 * @return {auth.Limits} the limits
 * @throws {Error} kind "config" for a limit below 1
 */
export func limitsOf(cfg as config.Config) as auth.Limits {
    def l as auth.Limits init auth.Limits{
        signInsPerUser: config.integer($cfg, "limits.sign_in_failures_per_user"),
        signInsPerAddress: config.integer($cfg, "limits.sign_in_failures_per_address"),
        signInWindow: config.seconds($cfg, "limits.sign_in_window"),
        searchesPerMinute: config.integer($cfg, "limits.searches_per_minute"),
        documentsPerMinute: config.integer($cfg, "limits.documents_per_minute"),
        apiReads: config.integer($cfg, "limits.api_reads_per_minute"),
        apiWrites: config.integer($cfg, "limits.api_writes_per_minute"),
        apiHeavy: config.integer($cfg, "limits.api_heavy_per_minute")
    };
    for (def k in [
        "limits.sign_in_failures_per_user",
        "limits.sign_in_failures_per_address",
        "limits.searches_per_minute",
        "limits.documents_per_minute",
        "limits.api_reads_per_minute",
        "limits.api_writes_per_minute",
        "limits.api_heavy_per_minute"
    ]) {
        if (config.integer($cfg, $k) < 1) {
            throw Error{kind: "config", message: $k + " must be at least 1"};
        }
    }
    if ($l.signInWindow < 1) {
        throw Error{kind: "config", message: "limits.sign_in_window must be at least a second"};
    }
    return $l;
}

/**
 * The `oidc` settings of a configuration; `on` false in another mode.
 * @param cfg {config.Config} the configuration
 * @return {oidc.Settings} the settings
 * @throws {Error} kind "config" in `oidc` mode without an issuer, a client
 *     id and secret, or `base_url` (the provider sends readers back there)
 */
export func oidcSettings(cfg as config.Config) as oidc.Settings {
    def s as oidc.Settings init oidc.Settings{
        on: config.str($cfg, "mode") == "oidc",
        issuer: config.str($cfg, "oidc.issuer"),
        clientId: config.str($cfg, "oidc.client_id"),
        clientSecret: config.str($cfg, "LORE_OIDC_CLIENT_SECRET"),
        scope: config.str($cfg, "oidc.scope"),
        userClaim: config.str($cfg, "oidc.user_claim"),
        groupsClaim: config.str($cfg, "oidc.groups_claim"),
        emailClaim: config.str($cfg, "oidc.email_claim"),
        redirectUrl: ""
    };
    if (not $s.on) {
        return $s;
    }
    for (def need in [
        ["oidc.issuer", $s.issuer],
        ["oidc.client_id", $s.clientId],
        ["LORE_OIDC_CLIENT_SECRET", $s.clientSecret],
        ["base_url", config.str($cfg, "base_url")]
    ]) {
        if ($need[1] == "") {
            throw Error{kind: "config", message: "mode = \"oidc\" needs " + $need[0]};
        }
    }
    $s.redirectUrl = strings.trimRightSet(config.str($cfg, "base_url"), "/") + "/oidc/callback";
    return $s;
}

/**
 * The `sso` settings of a configuration; `on` false in `static` mode.
 * @param cfg {config.Config} the configuration
 * @return {sso.Settings} the settings
 * @throws {Error} kind "config" in `sso` mode without valid trusted proxies
 */
export func ssoSettings(cfg as config.Config) as sso.Settings {
    def off as sso.Settings;
    if (config.str($cfg, "mode") != "sso") {
        return $off;
    }
    return sso.settings(
        config.items($cfg, "sso.trusted_proxies"),
        [
            config.str($cfg, "sso.user_header"),
            config.str($cfg, "sso.groups_header"),
            config.str($cfg, "sso.email_header"),
            config.str($cfg, "sso.name_header")
        ],
        config.str($cfg, "sso.logout_url"));
}

/**
 * The password rules in one sentence, for the change-password form.
 * @param minLength {int} `password.min_length`
 * @param classes {list of string} `password.classes`
 * @return {string} e.g. `At least 12 characters.`
 */
export func rulesText(minLength as int, classes as list of string) as string {
    def out as string init "At least {$minLength} characters";
    if (len($classes) > 0) {
        def words as map of string to string init {
            "lower": "a lower-case letter",
            "upper": "an upper-case letter",
            "digit": "a digit",
            "symbol": "a symbol"
        };
        def need as list of string;
        for (def c in $classes) {
            $need[] = $words[$c];
        }
        $out = $out + ", with " + strings.join($need, ", ");
    }
    return $out + ".";
}

/**
 * Build the wiki the handlers serve.
 * @param appDir {string} lore's install directory
 * @param cfg {config.Config} the configuration
 * @param st {store.Store} the open, current store
 * @param logger {log.Logger} the log
 * @return {site.Wiki} the wiki
 */
export func wiki(
    appDir as string,
    cfg as config.Config,
    st as store.Store,
    logger as log.Logger) as site.Wiki {
    def spec as string init config.str($cfg, "theme");
    if (themefile.isFile($spec)) {
        $spec = config.filePath($cfg, "theme");
    }
    def l as themefile.Loaded init theme.resolve($spec);
    def front as string init names.normalize(config.str($cfg, "front_page"));
    def w as site.Wiki;
    $w.st = $st;
    $w.cache = cache.open();
    $w.view = view.load(path.join($appDir, "templates"), config.filePath($cfg, "templates_dir"));
    $w.site = view.Site{
        root: "/",
        mode: theme.rootMode(config.str($cfg, "theme_mode")),
        frontPage: $front,
        version: version.NUMBER
    };
    if ($st.archived) {
        $w.site.archived = ops.ARCHIVED;
    }
    $w.staticDir = path.join($appDir, "static");
    $w.themeCss = theme.stylesheet($l);
    $w.themeDir = $l.dir;
    $w.themeFiles = $l.files;
    $w.logger = $logger;
    $w.auth = auth.open(config.str($cfg, "LORE_SESSIONS_PATH"), limitsOf($cfg));
    $w.publicRead = config.str($cfg, "read") == "public";
    def classes as list of string init config.items($cfg, "password.classes");
    def minLength as int init config.integer($cfg, "password.min_length");
    $w.rules = auth.rules($minLength, $classes);
    $w.rulesText = rulesText($minLength, $classes);
    $w.defaultFormat = config.str($cfg, "default_format");
    $w.baseUrl = config.str($cfg, "base_url");
    $w.sso = ssoSettings($cfg);
    $w.oidc = oidcSettings($cfg);
    $w.oidcPending = kv.open();
    $w.look = look($cfg, $l);
    def mb as int init config.integer($cfg, "files.max_mb");
    if ($mb < 1 or $mb > 1024) {
        throw Error{kind: "config", message: "files.max_mb is between 1 and 1024"};
    }
    $w.maxFileBytes = $mb * 1048576;
    $w.stripMetadata = config.flag($cfg, "files.strip_metadata");
    $w.externalImages = config.flag($cfg, "files.external_images");
    if (config.flag($cfg, "metrics.enabled")) {
        $w.stats = metrics.open();
    }
    $w.api = api.Ctx{
        st: $st,
        cache: $w.cache,
        auth: $w.auth,
        limits: kvstore.inProcessStore(),
        sso: $w.sso,
        ssoMaxAge: config.seconds($cfg, "sso.groups_max_age"),
        publicRead: $w.publicRead,
        defaultFormat: $w.defaultFormat,
        frontPage: $w.site.frontPage,
        baseUrl: $w.baseUrl,
        look: $w.look,
        publisher: publisher($w, $cfg),
        targets: $cfg.targets,
        logger: $logger,
        cookie: site.cookieName(),
        mode: config.str($cfg, "mode"),
        openapi: fs.readString(path.join($appDir, "static", "openapi.json")),
        stats: $w.stats,
        maxFileBytes: $w.maxFileBytes,
        stripMetadata: $w.stripMetadata
    };
    $w.hasApi = true;
    return $w;
}

func cmdServe(appDir as string, r as args.Result) as int {
    def cfg as config.Config init config.load(args.asString($r, "config"));
    ssoSettings($cfg);
    oidcSettings($cfg);
    def logger as log.Logger init log.toStderr("text", "info");
    def migrate as bool init args.asBool($r, "migrate") or config.flag($cfg, "LORE_MIGRATE");
    def st as store.Store init openStore($cfg, $migrate, $logger);
    if (config.str($cfg, "LORE_INIT_ADMIN") != "") {
        if (initPages($st, config.str($cfg, "front_page"))) {
            log.info($logger, "initialized the wiki", {"page": config.str($cfg, "front_page")});
        }
        def name as string init adminName($cfg);
        def pw as string init "";
        # In sso mode the portal has the users; its admins group is lore's.
        if (config.str($cfg, "mode") == "static") {
            $pw = initAdmin($st, $name);
        }
        if ($pw != "") {
            # Once, on the console: the only way to the first password.
            io.eprintf(
                "lore: created the admin %s with the password %s - change it at first sign-in\n",
                $name,
                $pw);
        }
    }
    def w as site.Wiki init wiki($appDir, $cfg, $st, $logger);
    if ($w.oidc.on) {
        # At start, so a wrong issuer stops lore, not the first sign-in.
        $w.oidcProvider = oidc.discover($w.oidc);
        log.info($logger, "oidc provider", {"issuer": $w.oidcProvider.issuer});
    }
    cache.fill($w.cache, $st);
    def poller as task of null init spawn {
        cache.run($w.cache, $st, $logger);
    };
    task.discard($poller);
    if (args.asBool($r, "publish") and len($cfg.targets) > 0) {
        def pub as publish.Publisher init publisher($w, $cfg);
        def publisherTask as task of null init spawn {
            publishLoop($pub, $cfg.targets, $logger);
        };
        task.discard($publisherTask);
    }
    def addr as string init config.str($cfg, "LORE_LISTEN");
    log.info($logger, "serving", {"listen": $addr, "version": version.NUMBER});
    site.serve(site.app($w), $addr, $w.maxFileBytes);
    return 0;
}

/**
 * The URL `lore health` asks: `/healthz` on the address `LORE_LISTEN` names,
 * on loopback when it names every interface.
 * @param listen {string} `LORE_LISTEN`, e.g. `:8080`
 * @return {string} the URL
 */
export func healthUrl(listen as string) as string {
    def colon as int init strings.lastIndexOf($listen, ":");
    def host as string init $listen[..$colon];
    if ($host == "" or $host == "0.0.0.0" or $host == "[::]") {
        $host = "127.0.0.1";
    }
    return "http://" + $host + ":" + $listen[$colon + 1..] + "/healthz";
}

func cmdCheck(appDir as string, cfg as config.Config, r as args.Result) as int {
    if (args.asBool($r, "settings")) {
        for (def line in check.settings($cfg)) {
            io.printf("%s\n", $line);
        }
        return 0;
    }
    def st as store.Store init store.open(config.str($cfg, "LORE_DATABASE"));
    defer store.close($st);
    def found as list of check.Finding init check.schema($st);
    # A schema that is not current may lack the tables the rest reads.
    if (len($found) == 0) {
        for (def f in check.checksums($st)) {
            $found[] = $f;
        }
        for (def f in check.pages($st)) {
            $found[] = $f;
        }
    }
    for (def f in check.templates(
        path.join($appDir, "templates"),
        config.filePath($cfg, "templates_dir"))) {
        $found[] = $f;
    }
    def counts as map of string to int init {"error": 0, "warning": 0, "note": 0};
    for (def f in $found) {
        io.printf("%s: %s\n", $f.level, $f.what);
        $counts[$f.level] = $counts[$f.level] + 1;
    }
    io.printf(
        "lore check: %s, %s\n",
        check.count($counts["error"], "error", "errors"),
        check.count($counts["warning"], "warning", "warnings"));
    if ($counts["error"] > 0) {
        return 1;
    }
    return 0;
}

func cmdHealth(cfg as config.Config) as int {
    def url as string init healthUrl(config.str($cfg, "LORE_LISTEN"));
    def resp as http.Response init http.get($url, {});
    io.printf("%s\n", strings.trim($resp.body));
    if ($resp.status != 200) {
        return 1;
    }
    return 0;
}

# readPassword reads one line from stdin, the line break dropped.
func readPassword() as string {
    def line as string init io.readLine();
    return strings.trimRightSet($line, "\r\n");
}

# newPassword is the password `user add` and `user passwd` set: from stdin,
# checked against the rules, or generated (and then to be changed).
func newPassword(cfg as config.Config, r as args.Result) as string {
    if (not args.asBool($r, "password-stdin")) {
        return auth.generate();
    }
    def pw as string init readPassword();
    def problems as list of string init auth.problems(
        auth.rules(
            config.integer($cfg, "password.min_length"),
            config.items($cfg, "password.classes")),
        $pw);
    if (len($problems) > 0) {
        throw Error{
            kind: "value",
            message: "the password is refused: " + strings.join($problems, ", ")
        };
    }
    return $pw;
}

func cmdUser(cfg as config.Config, r as args.Result) as int {
    def action as string init args.asString($r, "action");
    def anonymizing as bool init $action == "remove" and args.asBool($r, "anonymize");
    if (config.str($cfg, "mode") != "static" and not $anonymizing) {
        throw Error{
            kind: "config",
            message: "users are managed by lore only in static mode (but remove --anonymize)"
        };
    }
    def name as string init strings.lower(args.asString($r, "name"));
    if ($action != "list" and $name == "") {
        throw Error{kind: "args", message: "lore user " + $action + " needs a name"};
    }
    def logger as log.Logger init log.toStderr("text", "info");
    def st as store.Store init openStore($cfg, false, $logger);
    defer store.close($st);
    match ($action) {
        when "list" {
            for (def u in store.users($st)) {
                def seen as string init $u.lastSeenAt;
                if ($seen == "") {
                    $seen = "never signed in";
                }
                def groups as string init strings.join(store.userGroups($st, $u.name), ",");
                if ($groups == "") {
                    $groups = "-";
                }
                io.printf("%s\t%s\t%s\n", $u.name, $groups, $seen);
            }
        }
        when "add" {
            auth.checkName($name);
            def pw as string init newPassword($cfg, $r);
            def generated as bool init not args.asBool($r, "password-stdin");
            store.addUser(
                $st,
                store.User{
                    name: $name,
                    passwordHash: auth.hash($pw),
                    mustChange: $generated,
                    email: "",
                    lastSeenAt: ""
                });
            for (def g in perm.roleGroups(args.asString($r, "role"))) {
                store.addMember($st, $g, $name);
            }
            io.printf("lore: added %s (%s)\n", $name, args.asString($r, "role"));
            if ($generated) {
                io.printf(
                    "lore: the password is %s - it must be changed at the first sign-in\n",
                    $pw);
            }
        }
        when "passwd" {
            def pw as string init newPassword($cfg, $r);
            def generated as bool init not args.asBool($r, "password-stdin");
            store.setPassword($st, $name, auth.hash($pw), $generated);
            io.printf("lore: changed the password of %s\n", $name);
            if ($generated) {
                io.printf(
                    "lore: the password is %s - it must be changed at the next sign-in\n",
                    $pw);
            }
        }
        else {
            if ($anonymizing) {
                def placeholder as string init store.anonymize(
                    $st,
                    $name,
                    "console",
                    args.asString($r, "reason"));
                io.printf("lore: removed %s; their revisions now name %s\n", $name, $placeholder);
                if (len($cfg.targets) > 0) {
                    io.printf("lore: published copies keep the name until they are published again\n");
                }
            } else {
                store.removeUser($st, $name);
                io.printf("lore: removed %s; their revisions keep their name\n", $name);
            }
        }
    }
    return 0;
}

# shown names a prefix for the console: `""` for the whole wiki.
func shown(p as string) as string {
    if ($p == "") {
        return "\"\" (the whole wiki)";
    }
    return $p;
}

# printGroups lists the groups, their members and their grants.
func printGroups(st as store.Store) as null {
    def rules as perm.Rules init store.rules($st);
    def lines as map of string to list of string;
    for (def gr in $rules.grants) {
        if (not maps.has($lines, $gr.group)) {
            $lines[$gr.group] = [];
        }
        $lines[$gr.group][] = strings.join($gr.perms, ",") + " on " + shown($gr.prefix);
    }
    for (def g in store.groups($st)) {
        io.printf("%s\t%s\n", $g.name, strings.join($g.members, ","));
        if (maps.has($lines, $g.name)) {
            for (def l in $lines[$g.name]) {
                io.printf("\t%s\n", $l);
            }
        }
    }
}

func cmdGroup(cfg as config.Config, r as args.Result) as int {
    def action as string init args.asString($r, "action");
    def name as string init strings.lower(args.asString($r, "name"));
    if ($action != "list" and $name == "") {
        throw Error{kind: "args", message: "lore group " + $action + " needs a group"};
    }
    def logger as log.Logger init log.toStderr("text", "info");
    def st as store.Store init openStore($cfg, false, $logger);
    defer store.close($st);
    match ($action) {
        when "list" { printGroups($st); }
        when "add" {
            ops.checkGroupName($name);
            store.addGroup($st, $name, args.asString($r, "description"));
            io.printf("lore: added the group %s\n", $name);
        }
        when "remove" {
            store.removeGroup($st, $name);
            io.printf("lore: removed the group %s, its members and its grants\n", $name);
        }
        when "members" {
            if (config.str($cfg, "mode") != "static") {
                throw Error{
                    kind: "config",
                    message: "in sso mode the identity provider keeps the members"
                };
            }
            for (def u in args.asList($r, "add")) {
                store.addMember($st, $name, strings.lower($u));
            }
            for (def u in args.asList($r, "remove")) {
                store.removeMember($st, $name, strings.lower($u));
            }
            for (def g in store.groups($st)) {
                if ($g.name == $name) {
                    io.printf("%s: %s\n", $name, strings.join($g.members, ", "));
                }
            }
        }
        when "grant" {
            def p as string init perm.prefix(args.asString($r, "prefix"));
            def perms as list of string init strings.split(args.asString($r, "perms"), ",");
            store.grant($st, $name, $p, $perms);
            io.printf("lore: %s may %s on %s\n", $name, strings.join($perms, ", "), shown($p));
        }
        else {
            def p as string init perm.prefix(args.asString($r, "prefix"));
            store.revoke($st, $name, $p);
            io.printf("lore: took back the grant of %s on %s\n", $name, shown($p));
        }
    }
    return 0;
}

func cmdPolicy(cfg as config.Config, r as args.Result) as int {
    def logger as log.Logger init log.toStderr("text", "info");
    def st as store.Store init openStore($cfg, false, $logger);
    defer store.close($st);
    if (args.asString($r, "action") == "list") {
        def all as list of store.Policy init store.policies($st);
        if (len($all) == 0) {
            io.printf("review is optional everywhere\n");
        }
        for (def p in $all) {
            io.printf("%s\t%s\n", $p.review, shown($p.prefix));
        }
        return 0;
    }
    def p as string init perm.prefix(args.asString($r, "prefix"));
    store.setPolicy($st, $p, args.asString($r, "review"));
    io.printf("lore: review on %s is %s\n", shown($p), args.asString($r, "review"));
    return 0;
}

/** How often `serve --publish` looks for changes to publish, in milliseconds. */
export def const PUBLISH_POLL_MS as int init 5000;

/**
 * How documents look: the theme's print layer, `pdf_font`, the wiki's title
 * and language.
 * @param cfg {config.Config} the configuration
 * @param l {themefile.Loaded} the resolved theme
 * @return {books.Look} the look; `date` is the document's own
 */
export func look(cfg as config.Config, l as themefile.Loaded) as books.Look {
    def title as string init config.str($cfg, "title");
    if ($title == "") {
        $title = config.str($cfg, "front_page");
    }
    return books.Look{
        paper: theme.paper($l),
        fontFile: config.filePath($cfg, "pdf_font"),
        title: $title,
        date: "",
        lang: config.str($cfg, "lang"),
        authors: [],
        creator: "lore " + version.NUMBER,
        pdfa: false
    };
}

# parts is what the HTML export renders with: what the wiki serves with.
func parts(w as site.Wiki) as htmlsite.Parts {
    return htmlsite.Parts{
        view: $w.view,
        site: $w.site,
        staticDir: $w.staticDir,
        themeCss: $w.themeCss,
        themeDir: $w.themeDir,
        themeFiles: $w.themeFiles,
        baseUrl: $w.baseUrl,
        authors: false,
        strict: false
    };
}

func publisher(w as site.Wiki, cfg as config.Config) as publish.Publisher {
    return publish.Publisher{st: $w.st, parts: parts($w), front: $w.site.frontPage, dir: $cfg.dir};
}

# publishLoop is serve --publish's task: every target behind the wiki's last
# change is published again (a full export), a failure logged and retried at
# the next look.
func publishLoop(
    p as publish.Publisher,
    targets as list of config.Target,
    logger as log.Logger) as null {
    while (true) {
        try {
            for (def t in publish.behind($p, $targets)) {
                publishOne($p, $t, $logger);
            }
        } catch (e) {
            if ($e.kind == "cancelled") {
                throw $e;
            }
            log.warn($logger, "publish failed", {"error": $e.message});
        }
        time.sleep(time.fromMilliseconds(PUBLISH_POLL_MS));
    }
}

func publishOne(p as publish.Publisher, t as config.Target, logger as log.Logger) as null {
    def o as publish.Outcome init publish.run($p, $t);
    log.info(
        $logger,
        "published",
        {"target": $t.name, "change": "{$o.change}", "files": "{$o.files}"});
    for (def n in $o.notes) {
        log.warn($logger, "publish", {"target": $t.name, "note": $n});
    }
}

func cmdExport(appDir as string, cfg as config.Config, r as args.Result) as int {
    def logger as log.Logger init log.toStderr("text", "info");
    def st as store.Store init openStore($cfg, false, $logger);
    defer store.close($st);
    def w as site.Wiki init wiki($appDir, $cfg, $st, $logger);
    def kind as string init args.asString($r, "kind");
    def out as string init args.asString($r, "out");
    def authors as bool init args.asBool($r, "with-authors");
    if (lists.contains(books.FORMATS, $kind)) {
        return exportBook($w, $cfg, $r, $kind, $out);
    }
    if (fs.exists($out)) {
        throw Error{kind: "value", message: $out + " exists: lore export writes a new folder"};
    }
    def s as ex.Snapshot init ex.snapshot($st, $authors, "");
    def rep as ex.Report;
    if ($kind == "html") {
        def p as htmlsite.Parts init parts($w);
        $p.authors = $authors;
        $p.strict = args.asBool($r, "strict");
        $rep = htmlsite.writeHtml($s, store.recent($st, 100), $out, $p);
    } else {
        def target as string init args.asString($r, "to");
        if ($target != "" and $target != "markdown") {
            throw Error{kind: "args", message: "--to takes markdown"};
        }
        $rep = ex.writeSource(
            $s,
            $out,
            $w.site.frontPage,
            ex.SourceOptions{
                toMarkdown: $target == "markdown",
                lossy: args.asBool($r, "lossy"),
                authors: $authors,
                bare: args.asBool($r, "bare")
            });
    }
    return report($rep, $out);
}

# report prints what an export did; it fails on a problem.
func report(rep as ex.Report, out as string) as int {
    for (def n in $rep.notes) {
        io.eprintf("note: %s\n", $n);
    }
    for (def p in $rep.problems) {
        io.eprintf("error: %s\n", $p);
    }
    if (len($rep.problems) > 0) {
        io.eprintf("lore export: nothing usable written\n");
        return 1;
    }
    io.printf("lore: wrote %d files to %s\n", len($rep.files), $out);
    return 0;
}

func exportBook(
    w as site.Wiki,
    cfg as config.Config,
    r as args.Result,
    kind as string,
    out as string) as int {
    def s as ex.Snapshot init ex.snapshot(
        $w.st,
        args.asBool($r, "with-authors"),
        args.asString($r, "prefix"));
    if (len($s.pages) == 0) {
        throw Error{kind: "value", message: "no pages to put in a book"};
    }
    def pages as list of ex.Page init books.order($s, $w.site.frontPage);
    def newest as string init "";
    def authors as list of string;
    for (def p in $pages) {
        if ($p.savedAt > $newest) {
            $newest = $p.savedAt;
        }
        for (def a in $p.authors) {
            if (not lists.contains($authors, $a)) {
                $authors[] = $a;
            }
        }
    }
    def l as books.Look init $w.look;
    $l.date = $newest;
    $l.authors = $authors;
    $l.pdfa = args.asBool($r, "pdfa");
    def tree as doctree.Node init books.bookTree($pages, $l.title, $newest);
    def lost as list of string init books.losses($tree, $kind);
    for (def x in $lost) {
        io.eprintf("dropped: %s\n", $x);
    }
    if (len($lost) > 0 and args.asBool($r, "strict")) {
        io.eprintf("lore export: --strict, and the book would lose what is listed\n");
        return 1;
    }
    if ($l.fontFile == "" and $kind == "pdf") {
        io.eprintf("note: without pdf_font the PDF uses the standard-14 fonts and is not tagged\n");
    }
    $l.images = books.fileImages($w.st, $tree);
    fs.writeBytes($out, books.render($tree, $l, $kind));
    io.printf("lore: wrote %s, %d pages\n", $out, len($pages));
    return 0;
}

func cmdPublish(appDir as string, cfg as config.Config, r as args.Result) as int {
    def name as string init args.asString($r, "name");
    def chosen as list of config.Target;
    for (def t in $cfg.targets) {
        if ($name == "" or $t.name == $name) {
            $chosen[] = $t;
        }
    }
    if (len($chosen) == 0) {
        throw Error{kind: "config", message: "no [[publish]] target " + $name};
    }
    def logger as log.Logger init log.toStderr("text", "info");
    def st as store.Store init openStore($cfg, false, $logger);
    defer store.close($st);
    def p as publish.Publisher init publisher(wiki($appDir, $cfg, $st, $logger), $cfg);
    for (def t in $chosen) {
        def o as publish.Outcome init publish.run($p, $t);
        for (def n in $o.notes) {
            io.eprintf("note: %s: %s\n", $t.name, $n);
        }
        def committed as string init "";
        if ($o.commit != "") {
            $committed = ", commit " + $o.commit[..12];
        }
        io.printf(
            "lore: published %s (change %d, %d files%s)\n",
            $t.name,
            $o.change,
            $o.files,
            $committed);
    }
    return 0;
}

func cmdToken(cfg as config.Config, r as args.Result) as int {
    def logger as log.Logger init log.toStderr("text", "info");
    def st as store.Store init openStore($cfg, false, $logger);
    defer store.close($st);
    def name as string init args.asString($r, "name");
    match (args.asString($r, "action")) {
        when "list" {
            for (def t in store.tokens($st)) {
                def expires as string init $t.expiresAt;
                if ($expires == "") {
                    $expires = "never";
                }
                io.printf(
                    "%s\t%s\t%s\t%s\texpires %s\n",
                    $t.name,
                    $t.user,
                    $t.scope,
                    shown($t.prefix),
                    $expires);
            }
        }
        when "remove" {
            store.removeToken($st, $name);
            io.printf("lore: removed the token %s\n", $name);
        }
        else {
            def expires as string init "";
            if (args.asString($r, "expires") != "") {
                $expires = expiry(args.asString($r, "expires"));
            }
            def token as string init api.makeToken(
                $st,
                store.Token{
                    name: $name,
                    user: strings.lower(args.asString($r, "user")),
                    scope: args.asString($r, "scope"),
                    prefix: args.asString($r, "prefix"),
                    createdAt: "",
                    expiresAt: $expires,
                    lastUsedAt: ""
                });
            io.printf("lore: the token %s (shown only now):\n%s\n", $name, $token);
        }
    }
    return 0;
}

# expiry is when a token made now stops working: `90d`, `12h` from now.
func expiry(after as string) as string {
    def c as config.Config;
    $c.values = {"x": $after};
    if (not regex.matches('^[0-9]{1,9}[smhd]$', $after)) {
        throw Error{kind: "value", message: "--expires takes a duration such as 90d or 12h"};
    }
    def at as time.Time init time.add(time.utc(), time.fromSeconds(config.seconds($c, "x")));
    return regex.replace('\.[0-9]+Z$', time.iso($at), "Z");
}

func cmdConvert(cfg as config.Config, r as args.Result) as int {
    if (config.flag($cfg, "archived")) {
        throw Error{
            kind: "config",
            message: "the wiki is archived (archived = true): nothing is changed"
        };
    }
    def logger as log.Logger init log.toStderr("text", "info");
    def st as store.Store init openStore($cfg, false, $logger);
    defer store.close($st);
    def name as string init names.normalize(args.asString($r, "page"));
    def target as string init args.asString($r, "format");
    def p as store.Page init store.page($st, $name);
    if ($p.deleted or $p.redirectTo != "") {
        throw Error{
            kind: "value",
            message: $name + " is deleted or a redirect: nothing to convert"
        };
    }
    def cur as store.Revision init store.revision($st, $name, $p.rev);
    if ($cur.format == $target) {
        io.printf("lore: %s is %s already\n", $name, $target);
        return 0;
    }
    def c as markup.Converted init markup.convert($cur.format, $target, $cur.body);
    for (def l in $c.losses) {
        io.eprintf("%s: %s\n", $target, $l);
    }
    if (len($c.losses) > 0 and not args.asBool($r, "lossy")) {
        io.eprintf("lore convert: %s cannot hold what is listed; --lossy drops it\n", $target);
        return 1;
    }
    def comment as string init args.asString($r, "comment");
    if ($comment == "") {
        $comment = "converted from " + $cur.format + " to " + $target;
    }
    def s as store.Saved init ops.saveText(
        $st,
        $name,
        $target,
        $c.text,
        store.Act{author: "console", via: "console", comment: $comment, baseRev: $p.rev});
    io.printf("lore: %s is %s now (revision %d)\n", $name, $target, $s.rev);
    return 0;
}

func cmdPurge(cfg as config.Config, r as args.Result) as int {
    def logger as log.Logger init log.toStderr("text", "info");
    def st as store.Store init openStore($cfg, false, $logger);
    defer store.close($st);
    def name as string init names.normalize(args.asString($r, "page"));
    def rev as int;
    try {
        $rev = convert.toInt(args.asString($r, "rev"));
    } catch (e) {
        throw Error{kind: "args", message: "the revision is a number"};
    }
    store.purge($st, $name, $rev, "console", args.asString($r, "reason"));
    io.printf("lore: purged revision %d of %s\n", $rev, $name);
    if (len($cfg.targets) > 0) {
        io.printf("lore: a git publish target keeps the old text in its own history\n");
    }
    return 0;
}

func cmdAudit(cfg as config.Config) as int {
    def logger as log.Logger init log.toStderr("text", "info");
    def st as store.Store init openStore($cfg, false, $logger);
    defer store.close($st);
    for (def a in store.audit($st)) {
        def what as string init $a.user;
        if ($a.action == "purge") {
            $what = $a.page + " revision {$a.rev} (by " + $a.user + ")";
        }
        io.printf("%s\t%s\t%s\t%s\t%s\n", $a.createdAt, $a.action, $what, $a.by, $a.reason);
    }
    return 0;
}

func cmdDump(cfg as config.Config, r as args.Result) as int {
    def out as string init args.asString($r, "out");
    if ($out == "") {
        throw Error{
            kind: "args",
            message: "lore dump needs --out FILE (never stdout: the file holds password hashes)"
        };
    }
    def logger as log.Logger init log.toStderr("text", "info");
    def st as store.Store init openStore($cfg, false, $logger);
    defer store.close($st);
    def rep as dump.Report init dump.write($st, $out, version.NUMBER);
    io.printf(
        "lore: wrote %d rows (%d revisions) to %s, mode 0600\n",
        $rep.rows,
        $rep.revisions,
        $out);
    return 0;
}

func cmdLoad(cfg as config.Config, r as args.Result) as int {
    def logger as log.Logger init log.toStderr("text", "info");
    def st as store.Store init openStore($cfg, true, $logger);
    defer store.close($st);
    def rep as dump.Report init dump.load($st, args.asString($r, "file"));
    io.printf(
        "lore: loaded %d rows (%d revisions, schema %s)\n",
        $rep.rows,
        $rep.revisions,
        $rep.schema);
    return 0;
}

func cmdImport(cfg as config.Config, r as args.Result) as int {
    def logger as log.Logger init log.toStderr("text", "info");
    if (config.flag($cfg, "archived")) {
        throw Error{
            kind: "config",
            message: "the wiki is archived (archived = true): nothing is imported"
        };
    }
    def st as store.Store init openStore($cfg, false, $logger);
    defer store.close($st);
    def kind as string init args.asString($r, "kind");
    def where as string init args.asString($r, "path");
    def rep as importer.Report;
    match ($kind) {
        when "docx", "odt" {
            def name as string init args.asString($r, "name");
            if ($name == "") {
                $name = path.base($where);
                if (strings.lastIndexOf($name, ".") > 0) {
                    $name = $name[..strings.lastIndexOf($name, ".")];
                }
            }
            $rep = importer.importDocument(
                $st,
                fs.readBytes($where),
                $kind,
                names.normalize($name),
                "import");
        }
        when "dokuwiki" {
            $rep = importer.importDokuwiki($st, $where, args.asString($r, "prefix"), "import");
        }
        else { $rep = importer.importSource($st, $where, "import"); }
    }
    io.printf(
        "lore: %d created, %d updated, %d unchanged, %d failed\n",
        len($rep.created),
        len($rep.updated),
        $rep.unchanged,
        len($rep.failed));
    for (def f in $rep.failed) {
        io.eprintf("  %s\n", $f);
    }
    if (len($rep.failed) > 0) {
        return 1;
    }
    return 0;
}
