# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1
# pragma-jennifer-capability: sql

/**
 * The HTML export: a static site in the wiki's own look, rendered by the
 * templates `serve` uses, without edit, sign-in or server search, every link
 * relative, so it works from any sub-path and from `file://`.
 *
 * ```
 * OUT/index.html            the front page
 * OUT/wiki/Name.html        one file per page, subpages in folders
 * OUT/all.html, recent.html all pages, recent changes
 * OUT/recent.xml            the feed (with base_url)
 * OUT/search.json           the index lore.js searches
 * OUT/static/               lore.css, lore.js, theme.css, theme/ (a theme file's files)
 * ```
 *
 * A moved page's old name is a small page that sends readers on. A link to
 * a missing page is plain text, listed by the export. Every file is checked:
 * each internal link and asset resolves to a file of the export, and each
 * page has its one `main` and `title`.
 * @module htmlsite
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use fs;
use path;
use strings;
use lists;
use maps;
use json;
use regex;
use time;
import "doctree.j" as doctree;
import "html.j" as html;
import "feed.j" as feed;
import "uri.j" as uri;
import "./names.j" as names;
import "./markup.j" as markup;
import "./links.j" as links;
import "./files.j" as files;
import "./store.j" as store;
import "./view.j" as view;
import "./search.j" as search;
import "./export.j" as ex;

/**
 * What the export renders with: what `serve` has.
 * @field view {view.View} the templates
 * @field site {view.Site} the site; `root`, `suffix` and `exported` are set
 *     per file here
 * @field staticDir {string} lore's `static/`
 * @field themeCss {string} the generated `theme.css`
 * @field themeDir {string} a theme file's directory, `""` for a shipped theme
 * @field themeFiles {list of string} the files it names, relative to `themeDir`
 * @field baseUrl {string} `base_url`; `""` writes no feed
 * @field authors {bool} name who edited (`--with-authors`)
 * @field strict {bool} fail on a link to a missing page (`--strict`)
 * @field files {map of string to bool} the file pages (`writeHtml` fills it)
 */
export def struct Parts {
    view as view.View,
    site as view.Site,
    staticDir as string,
    themeCss as string,
    themeDir as string,
    themeFiles as list of string,
    baseUrl as string,
    authors as bool,
    strict as bool,
    files as map of string to bool init {}
};

# addTo adds `value` under `key`.
func addTo(
    m as map of string to list of string,
    key as string,
    value as string) as map of string to list of string {
    def out as map of string to list of string init $m;
    if (not maps.has($out, $key)) {
        $out[$key] = [];
    }
    $out[$key][] = $value;
    return $out;
}

# siteAt is the site for a file `depth` folders below OUT.
func siteAt(p as Parts, depth as int) as view.Site {
    def s as view.Site init $p.site;
    $s.root = strings.replicate("../", $depth);
    $s.suffix = ".html";
    $s.exported = true;
    return $s;
}

# depthOf is how many folders below OUT a page's file is: wiki/ and one per
# `/` in its name.
func depthOf(name as string) as int {
    return 1 + strings.count($name, "/");
}

# fileOf is a page's file below OUT: the name's path, not percent-encoded (the
# URL is; a browser and a server decode it to this).
func fileOf(name as string) as string {
    return "wiki/" + names.slug($name) + ".html";
}

func anonymous() as view.Viewer {
    return view.Viewer{user: "", canManage: false, csrf: "", signIn: false, passwords: false};
}

# plainMissing turns the links that `links.resolve` marked missing or bad
# into their text: no file answers them.
func plainMissing(tree as doctree.Node) as doctree.Node {
    return doctree.transformKinds(
        $tree,
        func(n as doctree.Node) as doctree.Node {
            if (not maps.has($n.attrs, "class")) {
                return $n;
            }
            def c as string init $n.attrs["class"];
            if ($c != links.MISSING_CLASS and $c != links.BAD_CLASS) {
                return $n;
            }
            return doctree.Node{kind: "emphasis", children: $n.children};
        },
        ["link"]);
}

/**
 * The HTML of one page.
 * @param p {Parts} the parts
 * @param page {ex.Page} the page
 * @param depth {int} how many folders below OUT its file is
 * @param existing {map of string to bool} the pages that exist (redirects too)
 * @param from {list of string} the pages linking to it
 * @return {string} the HTML
 */
export func pageHtml(
    p as Parts,
    page as ex.Page,
    depth as int,
    existing as map of string to bool,
    from as list of string) as string {
    def site as view.Site init siteAt($p, $depth);
    def tree as doctree.Node init markup.parsePage($page.format, $page.body, $page.name);
    $tree = links.resolveFiles($tree, $p.files, $site.root + "file/");
    $tree = links.resolve($tree, $existing, $site.root + "wiki/", ".html");
    def body as string init markup.toHtml(plainMissing($tree));
    def d as json.Value init view.pageData(
        $site,
        $page.name,
        $page.title,
        $body,
        $page.rev,
        $page.savedAt,
        $page.format);
    $d = view.withLinkedFrom($site, $d, $from);
    $d = view.withFolder($site, $d, $page.name, maps.keys($existing));
    if ($page.file.rev > 0) {
        $d = view.withFile(
            $d,
            view.FileView{
                url: $site.root + "file/" + names.urlPath($page.name),
                contentType: $page.file.contentType,
                size: $page.file.size,
                width: $page.file.width,
                height: $page.file.height,
                image: files.isImage($page.file.contentType),
                uploadUrl: ""
            });
    }
    return view.render($p.view, "page", view.withViewer($d, anonymous()));
}

# redirectHtml is a moved page's old name: a page that sends readers on.
func redirectHtml(p as Parts, name as string, target as string) as string {
    def site as view.Site init siteAt($p, depthOf($name));
    def url as string init html.escape(view.pageUrl($site, $target));
    def t as string init html.escape($name);
    return "<!doctype html>\n<html lang=\"" + html.escape($site.lang) + "\">\n<head>\n" +
        "<meta charset=\"utf-8\">\n<meta http-equiv=\"refresh\" content=\"0; url=" + $url +
        "\">\n" +
        "<title>" + $t + "</title>\n</head>\n<body>\n<main><p>" + $t + " was moved to <a href=\"" +
        $url + "\">" + html.escape($target) + "</a>.</p></main>\n</body>\n</html>\n";
}

/**
 * Export the wiki as a static site into a folder that must not exist (a
 * publish writes into a fresh folder and swaps it in).
 * @param s {ex.Snapshot} the snapshot
 * @param recent {list of store.Recent} the latest changes, newest first
 * @param out {string} the folder
 * @param given {Parts} what it renders with
 * @return {ex.Report} the files and notes, or the problems
 */
export func writeHtml(
    s as ex.Snapshot,
    recent as list of store.Recent,
    out as string,
    given as Parts) as ex.Report {
    def rep as ex.Report;
    def p as Parts init $given;
    def existing as map of string to bool;
    for (def page in $s.pages) {
        $existing[$page.name] = true;
        if ($page.file.rev > 0) {
            $p.files[$page.name] = true;
        }
    }
    for (def r in $s.redirects) {
        $existing[$r] = true;
    }
    # Backlinks and missing pages, from the exported texts.
    def back as map of string to list of string;
    def missing as map of string to list of string;
    for (def page in $s.pages) {
        for (def t in links.targets(markup.parsePage($page.format, $page.body, $page.name))) {
            if (maps.has($existing, $t)) {
                $back = addTo($back, $t, $page.name);
            } else {
                $missing = addTo($missing, $t, $page.name);
            }
        }
    }
    for (def m in lists.sort(maps.keys($missing))) {
        def line as string init "missing page " + $m + ", linked from " +
            strings.join($missing[$m], ", ");
        if ($p.strict) {
            $rep.problems[] = $line;
        } else {
            $rep.notes[] = $line;
        }
    }
    if (len($rep.problems) > 0) {
        return $rep;
    }
    fs.mkdirAll($out);
    def put as func(string, string) as null init func(rel as string, text as string) as null {
        def target as string init path.join($out, $rel);
        fs.mkdirAll(path.dir($target));
        fs.writeString($target, $text);
    };
    # Every file at file/NAME, as the live wiki serves it.
    for (def page in $s.pages) {
        if ($page.file.rev > 0) {
            def target as string init path.join($out, "file", names.slug($page.name));
            fs.mkdirAll(path.dir($target));
            fs.writeBytes($target, $page.file.data);
            $rep.files[] = "file/" + names.slug($page.name);
        }
    }
    for (def page in $s.pages) {
        def from as list of string;
        if (maps.has($back, $page.name)) {
            $from = $back[$page.name];
        }
        $put(fileOf($page.name), pageHtml($p, $page, depthOf($page.name), $existing, $from));
        $rep.files[] = fileOf($page.name);
        if ($page.name == $p.site.frontPage) {
            $put("index.html", pageHtml($p, $page, 0, $existing, $from));
            $rep.files[] = "index.html";
        }
    }
    for (def r in lists.sort(maps.keys($s.redirects))) {
        $put(fileOf($r), redirectHtml($p, $r, $s.redirects[$r]));
        $rep.files[] = fileOf($r);
    }
    $rep = lists0($rep, $s, $recent, $p, $put);
    for (def f in ["lore.css", "lore.js"]) {
        $put("static/" + $f, fs.readString(path.join($p.staticDir, $f)));
    }
    $put("static/theme.css", $p.themeCss);
    for (def f in $p.themeFiles) {
        def target as string init path.join($out, "static/theme", $f);
        fs.mkdirAll(path.dir($target));
        fs.writeBytes($target, fs.readBytes(path.join($p.themeDir, $f)));
    }
    for (def problem in check($out)) {
        $rep.problems[] = $problem;
    }
    return $rep;
}

# lists0 writes the lists: all pages, recent changes (and their feed), and the
# search index.
func lists0(
    rep as ex.Report,
    s as ex.Snapshot,
    recent as list of store.Recent,
    p as Parts,
    put as func(string, string) as null) as ex.Report {
    def out as ex.Report init $rep;
    def site as view.Site init siteAt($p, 0);
    def items as list of view.Item;
    def index as list of json.Value;
    for (def page in $s.pages) {
        $items[] = view.Item{
            url: view.pageUrl($site, $page.name),
            label: $page.name,
            note: "",
            class: ""
        };
        $index[] = json.map({
            "n": $page.name,
            "t": $page.title,
            "u": view.pageUrl($site, $page.name),
            "x": search.plainText(markup.parse($page.format, $page.body))
        });
    }
    $put(
        "all.html",
        view.render(
            $p.view,
            "list",
            view.withViewer(
                view.listData($site, "All pages", "", $items, "No pages yet."),
                anonymous())));
    $put("search.json", json.encode(json.list($index)));
    def rows as list of view.RecentRow;
    for (def r in $recent) {
        if (lists.contains(pageNames($s), $r.page)) {
            def row as view.RecentRow init view.RecentRow{
                page: $r.page,
                rev: $r.rev,
                when: $r.createdAt,
                     author: "",
                     comment: $r.comment,
                     delta: ""
            };
            if ($p.authors) {
                $row.author = $r.author;
            }
            $rows[] = $row;
        }
    }
    $put(
        "recent.html",
        view.render(
            $p.view,
            "recent",
            view.withViewer(
                view.recentData($site, $rows, $p.authors, $p.baseUrl != ""),
                anonymous())));
    for (def f in ["all.html", "recent.html", "search.json"]) {
        $out.files[] = $f;
    }
    if ($p.baseUrl == "") {
        $out.notes[] = "no recent.xml: the feed needs base_url";
        return $out;
    }
    $put("recent.xml", feedOf($rows, $p.baseUrl, $site));
    $out.files[] = "recent.xml";
    return $out;
}

func pageNames(s as ex.Snapshot) as list of string {
    def out as list of string;
    for (def p in $s.pages) {
        $out[] = $p.name;
    }
    return $out;
}

# feedOf is the recent changes as Atom, the links under `base_url`.
func feedOf(rows as list of view.RecentRow, baseUrl as string, site as view.Site) as string {
    def base as string init strings.trimRightSet($baseUrl, "/") + "/";
    def f as feed.Feed init feed.feed("Recent changes", $base + "index.html");
    $f = feed.feedAuthor($f, regex.replace('^[a-z]+://', strings.trimRightSet($baseUrl, "/"), ""));
    def entries as list of feed.Entry;
    for (def r in $rows) {
        def link as string init $base + view.pageUrl($site, $r.page);
        def e as feed.Entry init feed.entry($r.page + ", revision {$r.rev}", $link);
        $e = feed.entryId($e, $link + "#{$r.rev}");
        $e = feed.entryUpdated($e, time.fromIso($r.when));
        if ($r.comment != "") {
            $e = feed.entrySummary($e, $r.comment);
        }
        $entries[] = $e;
    }
    if (len($rows) > 0) {
        $f = feed.feedUpdated($f, time.fromIso($rows[0].when));
    }
    return feed.build("atom", feed.addAll($f, $entries));
}

/**
 * Check an exported site: every internal `href` / `src` of an `a`, `link`,
 * `script` and `img` resolves to a file of the export, and every page has one
 * `main` and one `title`.
 * @param out {string} the folder
 * @return {list of string} the problems, empty when there are none
 */
export func check(out as string) as list of string {
    def problems as list of string;
    for (def entry in fs.walk($out)) {
        if ($entry.isDir or path.ext($entry.path) != ".html") {
            continue;
        }
        def rel as string init strings.trimPrefix(strings.trimPrefix($entry.path, $out), "/");
        def found as Found init walk(
            html.parse(fs.readString($entry.path)),
            Found{refs: [], mains: 0, titles: 0});
        if ($found.mains != 1 or $found.titles != 1) {
            $problems[] = $rel +
                ": {$found.mains} main and {$found.titles} title elements, not one each";
        }
        for (def ref in $found.refs) {
            if (not resolves($out, $rel, $ref)) {
                $problems[] = $rel + ": " + $ref + " is not a file of the export";
            }
        }
    }
    return $problems;
}

def struct Found {
    refs as list of string,
    mains as int,
    titles as int
};

func walk(n as html.Node, f as Found) as Found {
    def out as Found init $f;
    if ($n.kind == html.NodeKind.Element) {
        match ($n.tag) {
            when "main" { $out.mains = $out.mains + 1; }
            when "title" { $out.titles = $out.titles + 1; }
            when "a", "link" { $out.refs[] = html.attrOf($n, "href"); }
            when "script", "img" { $out.refs[] = html.attrOf($n, "src"); }
            else {
            }
        }
    }
    for (def c in $n.children) {
        $out = walk($c, $out);
    }
    return $out;
}

# resolves reports whether a reference from file `rel` is outside the export (a
# scheme, `//`, a fragment alone) or names a file of it.
func resolves(out as string, rel as string, ref as string) as bool {
    if ($ref == "" or strings.startsWith($ref, "#") or strings.startsWith($ref, "//") or
        regex.matches('^[A-Za-z][A-Za-z0-9+.-]*:', $ref)) {
        return true;
    }
    def target as string init regex.replace('[?#].*$', $ref, "");
    def file as string init path.clean(path.join(path.dir($rel), uri.decode($target)));
    if (strings.startsWith($file, "..")) {
        return false;
    }
    return fs.isFile(path.join($out, $file));
}
