# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

/**
 * The templates and the data for every one of them, live or exported: the
 * URLs and the escaping rule live here.
 *
 * `tengine` does not escape, so every value a template prints goes through
 * `| html`, the page body aside: `doctree.renderHtml` already escaped it, and
 * the data carries it under the one key `bodyHtml`. `src/view_test.j` checks
 * the rule on every shipped template, and renders each with hostile data.
 * @module view
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use fs;
use path;
use json;
use strings;
use lists;
use maps;
import "tengine.j" as tengine;
import "uri.j" as uri;
import "./names.j" as names;

/** The templates lore ships, besides `layout`. */
export def const PAGES as list of string init [
    "page",
    "missing",
    "list",
    "error",
    "edit",
    "history",
    "login",
    "password",
    "move",
    "delete",
    "recent",
    "groups",
    "proposals",
    "search",
    "purge",
    "audit",
    "upload"
];

/** The values a template may print without `| html`: HTML doctree wrote. */
export def const BARE as list of string init [".bodyHtml", ".previewHtml"];

/**
 * The loaded templates.
 * @field base {tengine.Set} the layout
 * @field pages {map of string to string} each page template's source
 */
export def struct View {
    base as tengine.Set,
    pages as map of string to string
};

/**
 * What every page shares.
 * @field root {string} the prefix of every lore URL: `/` live, a relative
 *     `../` chain in an export
 * @field mode {string} the root's `data-theme`, `""` to follow the system
 * @field frontPage {string} the front page's name
 * @field version {string} lore's version
 * @field suffix {string} appended to a page's and a list's URL: `""` live,
 *     `.html` in an export
 * @field exported {bool} whether the pages are a static export: no edit,
 *     sign-in or server search
 * @field lang {string} the pages' language
 * @field archived {string} the notice of an archived wiki, on every page;
 *     `""` when it is not
 */
export def struct Site {
    root as string,
    mode as string,
    frontPage as string,
    version as string,
    suffix as string init "",
    exported as bool init false,
    lang as string init "en",
    archived as string init ""
};

# readTemplate reads `name.tmpl` from `override` when it has one, else from
# `dir`.
func readTemplate(dir as string, override as string, name as string) as string {
    if ($override != "") {
        def own as string init path.join($override, $name + ".tmpl");
        if (fs.exists($own)) {
            return fs.readString($own);
        }
    }
    return fs.readString(path.join($dir, $name + ".tmpl"));
}

/**
 * Load the templates: lore's own, each replaced by a file of the same name in
 * `override` when there is one. Every page is checked once here, so a broken
 * template stops lore at start.
 * @param dir {string} lore's `templates/`
 * @param override {string} `templates_dir`, `""` for none
 * @return {View} the templates
 * @throws {Error} kind "tengine" for a malformed template; "fs" for a missing one
 */
export func load(dir as string, override as string) as View {
    def v as View;
    $v.base = tengine.add(tengine.newSet(), "layout", readTemplate($dir, $override, "layout"));
    for (def p in PAGES) {
        $v.pages[$p] = readTemplate($dir, $override, $p);
        def checked as tengine.Set init tengine.add($v.base, $p, $v.pages[$p]);
        tengine.render($checked, "layout", json.map());
    }
    return $v;
}

/**
 * Render a page template inside the layout.
 * @param v {View} the templates
 * @param page {string} one of `PAGES`
 * @param data {json.Value} the page's data, from one of the builders below
 * @return {string} the HTML page
 */
export func render(v as View, page as string, data as json.Value) as string {
    return tengine.render(tengine.add($v.base, $page, $v.pages[$page]), "layout", $data);
}

/**
 * Who is reading, for the header and the forms.
 * @field user {string} the signed-in user, `""` for none
 * @field canManage {bool} whether they may change groups, grants or
 *     policies anywhere (the Groups link)
 * @field csrf {string} the CSRF token for the page's forms, `""` without a
 *     session
 * @field signIn {bool} whether the wiki has sign-in
 * @field passwords {bool} whether lore keeps the passwords (`static` mode),
 *     so the user's name links to the change-password form
 */
export def struct Viewer {
    user as string,
    canManage as bool,
    csrf as string,
    signIn as bool,
    passwords as bool init true
};

/**
 * Add who is reading to a page's data.
 * @param d {json.Value} the data, from one of the builders below
 * @param v {Viewer} the reader
 * @return {json.Value} the data with `user`, `canManage`, `csrf`, `signIn`
 */
export func withViewer(d as json.Value, v as Viewer) as json.Value {
    def out as json.Value init json.set($d, "/user", json.scalar($v.user));
    $out = json.set($out, "/canManage", json.scalar($v.canManage));
    $out = json.set($out, "/csrf", json.scalar($v.csrf));
    $out = json.set($out, "/passwords", json.scalar($v.passwords));
    return json.set($out, "/signIn", json.scalar($v.signIn));
}

/**
 * A page's URL.
 * @param site {Site} the site
 * @param name {string} a normalized page name
 * @return {string} e.g. `/wiki/Deck_guide/Install`
 */
export func pageUrl(site as Site, name as string) as string {
    return $site.root + "wiki/" + names.urlPath($name) + $site.suffix;
}

/**
 * The list of the pages under a prefix: `/all?prefix=Project1/` live;
 * `""` in an export, which has no such list.
 * @param site {Site} the site
 * @param prefix {string} a folder, ending in `/`
 * @return {string} the URL
 */
export func folderUrl(site as Site, prefix as string) as string {
    if ($site.exported) {
        return "";
    }
    return $site.root + "all?prefix=" + uri.encode(names.slug($prefix));
}

/**
 * A page's folders and subpages: the breadcrumbs above it (each folder a
 * link to its page, or else to the list of its pages) and the pages right
 * under it, each with how many lie further down.
 * @param site {Site} the site
 * @param d {json.Value} a page's data
 * @param name {string} the page
 * @param live {list of string} the names of the pages that exist
 * @return {json.Value} the data with `crumbs` and `subpages`
 */
export func withFolder(
    site as Site,
    d as json.Value,
    name as string,
    live as list of string) as json.Value {
    def exists as map of string to bool;
    for (def n in $live) {
        $exists[names.key($n)] = true;
    }
    def parts as list of string init strings.split($name, "/");
    def crumbs as list of json.Value;
    def sofar as string init "";
    for (def i in 0..len($parts) - 1) {
        if ($sofar != "") {
            $sofar = $sofar + "/";
        }
        $sofar = $sofar + $parts[$i];
        def url as string init folderUrl($site, $sofar + "/");
        if (maps.has($exists, names.key($sofar))) {
            $url = pageUrl($site, $sofar);
        }
        $crumbs[] = json.map({"text": $parts[$i], "url": $url});
    }
    # The pages right under it, by their next part, and how many lie below.
    def k as string init names.key($name) + "/";
    def below as map of string to int;
    def first as map of string to string;
    def order as list of string;
    for (def n in lists.sort($live)) {
        if (not strings.startsWith(names.key($n), $k)) {
            continue;
        }
        def rest as string init $n[len($name) + 1..];
        def slash as int init strings.indexOf($rest, "/");
        def part as string init $rest;
        if ($slash >= 0) {
            $part = $rest[..$slash];
        }
        def pk as string init names.key($part);
        if (not maps.has($below, $pk)) {
            $below[$pk] = 0;
            $first[$pk] = $part;
            $order[] = $pk;
        }
        if ($slash >= 0) {
            $below[$pk] = $below[$pk] + 1;
        }
    }
    def subs as list of json.Value;
    for (def pk in $order) {
        def child as string init $name + "/" + $first[$pk];
        def url as string init folderUrl($site, $child + "/");
        if (maps.has($exists, names.key($child))) {
            $url = pageUrl($site, $child);
        }
        def note as string init "";
        if ($below[$pk] > 0) {
            $note = plural($below[$pk], "page") + " below";
        }
        $subs[] = json.map({"text": $first[$pk], "url": $url, "note": $note});
    }
    def out as json.Value init json.set($d, "/crumbs", json.list($crumbs));
    # The search form offers the page's own folder.
    if (len($parts) > 1) {
        def folder as list of string init $parts[..len($parts) - 1];
        $out = json.set($out, "/folder", json.scalar(strings.join($folder, "/") + "/"));
    }
    return json.set($out, "/subpages", json.list($subs));
}

/**
 * A page's edit form's URL.
 * @param site {Site} the site
 * @param name {string} a normalized page name
 * @return {string} e.g. `/edit/Deck_guide`
 */
export func editUrl(site as Site, name as string) as string {
    return $site.root + "edit/" + names.urlPath($name);
}

/**
 * A page's history's URL.
 * @param site {Site} the site
 * @param name {string} a normalized page name
 * @return {string} e.g. `/history/Deck_guide`
 */
export func historyUrl(site as Site, name as string) as string {
    return $site.root + "history/" + names.urlPath($name);
}

/**
 * The URL of one of a page's actions.
 * @param site {Site} the site
 * @param action {string} `move`, `delete`, `restore`, `presence`
 * @param name {string} a normalized page name
 * @return {string} e.g. `/move/Deck_guide`
 */
export func actionUrl(site as Site, action as string, name as string) as string {
    return $site.root + $action + "/" + names.urlPath($name);
}

# common is the data every page has, under its `title`; `mayEdit` and
# `mayChange` are false until the handler says what the reader may do.
func common(site as Site, title as string) as json.Value {
    def d as json.Value init json.map({
        "title": $title,
        "root": $site.root,
        "lang": $site.lang,
        "allUrl": $site.root + "all" + $site.suffix,
        "recentUrl": $site.root + "recent" + $site.suffix,
        "missingUrl": $site.root + "missing",
        "searchUrl": $site.root + "search",
        "mode": $site.mode,
        "frontPage": $site.frontPage,
        "frontUrl": pageUrl($site, $site.frontPage),
        "version": $site.version,
        "query": ""
    });
    $d = json.set($d, "/exported", json.scalar($site.exported));
    $d = json.set($d, "/archived", json.scalar($site.archived));
    $d = json.set($d, "/folder", json.scalar(""));
    $d = json.set($d, "/within", json.scalar(""));
    if ($site.exported) {
        # Without a server, the search box asks lore.js and the index; without
        # JavaScript it lands on all pages.
        $d = json.set($d, "/searchUrl", json.scalar($site.root + "all" + $site.suffix));
        $d = json.set($d, "/searchIndex", json.scalar($site.root + "search.json"));
    } else {
        $d = json.set($d, "/searchIndex", json.scalar(""));
    }
    $d = json.set($d, "/linkedFrom", json.list([]));
    $d = json.set($d, "/mayEdit", json.scalar(false));
    return json.set($d, "/mayChange", json.scalar(false));
}

/**
 * The data of `page`: one revision of a page.
 * @param site {Site} the site
 * @param name {string} the page name
 * @param heading {string} its title
 * @param bodyHtml {string} the body, rendered and escaped by doctree
 * @param rev {int} the revision
 * @param updated {string} when it was saved, ISO 8601
 * @param format {string} its format
 * @return {json.Value} the data
 */
export func pageData(
    site as Site,
    name as string,
    heading as string,
    bodyHtml as string,
    rev as int,
    updated as string,
    format as string) as json.Value {
    def d as json.Value init common($site, $heading);
    $d = json.set($d, "/name", json.scalar($name));
    # A body that opens with its own top heading shows that one, not a second.
    def shown as string init $heading;
    if (strings.startsWith($bodyHtml, "<h1")) {
        $shown = "";
    }
    $d = json.set($d, "/heading", json.scalar($shown));
    $d = json.set($d, "/notice", json.scalar(""));
    $d = json.set($d, "/bodyHtml", json.scalar($bodyHtml));
    $d = json.set($d, "/rev", json.scalar("{$rev}"));
    $d = json.set($d, "/updated", json.scalar($updated));
    $d = json.set($d, "/format", json.scalar($format));
    $d = json.set($d, "/editUrl", json.scalar(editUrl($site, $name)));
    $d = json.set($d, "/historyUrl", json.scalar(historyUrl($site, $name)));
    $d = json.set($d, "/moveUrl", json.scalar(actionUrl($site, "move", $name)));
    $d = json.set($d, "/backlinksUrl", json.scalar(actionUrl($site, "backlinks", $name)));
    for (def f in ["pdf", "docx", "odt"]) {
        $d = json.set($d, "/" + $f + "Url", json.scalar(actionUrl($site, $f, $name)));
    }
    $d = json.set($d, "/deleteUrl", json.scalar(actionUrl($site, "delete", $name)));
    $d = json.set($d, "/editing", json.scalar(""));
    $d = json.set($d, "/redirect", json.scalar(false));
    $d = json.set($d, "/crumbs", json.list([]));
    $d = json.set($d, "/subpages", json.list([]));
    $d = json.set($d, "/file", json.scalar(false));
    $d = json.set($d, "/proposalNote", json.scalar(""));
    $d = json.set($d, "/proposalUrl", json.scalar(""));
    return $d;
}

/**
 * The data of `missing`: a page that does not exist.
 * @param site {Site} the site
 * @param name {string} the page name
 * @return {json.Value} the data
 */
export func missingData(site as Site, name as string) as json.Value {
    def d as json.Value init common($site, $name);
    $d = json.set($d, "/name", json.scalar($name));
    $d = json.set($d, "/heading", json.scalar($name));
    $d = json.set($d, "/editUrl", json.scalar(editUrl($site, $name)));
    $d = json.set($d, "/uploadUrl", json.scalar(""));
    return $d;
}

/**
 * A file page's file, shown above its description.
 * @field url {string} the file's bytes (`/file/NAME`)
 * @field contentType {string} its type
 * @field size {int} its length in bytes
 * @field width {int} an image's width, 0 for another file
 * @field height {int} an image's height
 * @field image {bool} whether the page shows it as an image
 * @field uploadUrl {string} the form for a new version, `""` when the reader
 *     may not upload
 */
export def struct FileView {
    url as string,
    contentType as string,
    size as int,
    width as int,
    height as int,
    image as bool,
    uploadUrl as string
};

# sizeText is a file's size for a reader: `812 bytes`, `2.4 MB`.
func sizeText(n as int) as string {
    if ($n < 1024) {
        return "{$n} bytes";
    }
    if ($n < 1048576) {
        def kb as int init $n // 1024;
        return "{$kb} KB";
    }
    def tenths as int init $n * 10 // 1048576;
    def whole as int init $tenths // 10;
    def part as int init $tenths % 10;
    return "{$whole}.{$part} MB";
}

/**
 * A page's data with its file, for a file page.
 * @param d {json.Value} the page's data
 * @param f {FileView} the file
 * @return {json.Value} the data with `file`
 */
export func withFile(d as json.Value, f as FileView) as json.Value {
    def v as json.Value init json.map({
        "url": $f.url,
        "contentType": $f.contentType,
        "size": sizeText($f.size),
        "uploadUrl": $f.uploadUrl
    });
    $v = json.set($v, "/image", json.scalar($f.image));
    if ($f.width > 0) {
        $v = json.set($v, "/dimensions", json.scalar("{$f.width} x {$f.height}"));
    } else {
        $v = json.set($v, "/dimensions", json.scalar(""));
    }
    return json.set($d, "/file", $v);
}

/**
 * The data of `upload`: the form that uploads a file.
 * @param site {Site} the site
 * @param name {string} the file page, `""` when the form asks for it
 * @param baseRev {int} the page's current revision, 0 for a new file
 * @param maxMb {int} the largest file taken, in MB
 * @param message {string} why the last try failed, `""` for none
 * @return {json.Value} the data
 */
export func uploadData(
    site as Site,
    name as string,
    baseRev as int,
    maxMb as int,
    message as string) as json.Value {
    def heading as string init "Upload a file";
    if ($name != "") {
        $heading = "Upload " + $name;
    }
    def d as json.Value init common($site, $heading);
    $d = json.set($d, "/heading", json.scalar($heading));
    $d = json.set($d, "/name", json.scalar($name));
    def action as string init $site.root + "upload";
    if ($name != "") {
        $action = actionUrl($site, "upload", $name);
    }
    $d = json.set($d, "/action", json.scalar($action));
    $d = json.set($d, "/baseRev", json.scalar("{$baseRev}"));
    $d = json.set($d, "/maxMb", json.scalar("{$maxMb}"));
    $d = json.set($d, "/message", json.scalar($message));
    $d = json.set($d, "/pageUrl", json.scalar(pageUrl($site, $name)));
    return $d;
}

/**
 * One entry of a list page.
 * @field url {string} where it links
 * @field label {string} its text
 * @field note {string} a remark after it, `""` for none
 * @field class {string} the link's class, `""` for none
 */
export def struct Item {
    url as string,
    label as string,
    note as string,
    class as string
};

/**
 * The data of `list`: all pages, missing pages, ...
 * @param site {Site} the site
 * @param heading {string} the heading
 * @param intro {string} a sentence under it, `""` for none
 * @param items {list of Item} the entries
 * @param empty {string} what an empty list says
 * @return {json.Value} the data
 */
export func listData(
    site as Site,
    heading as string,
    intro as string,
    items as list of Item,
    empty as string) as json.Value {
    def d as json.Value init common($site, $heading);
    $d = json.set($d, "/heading", json.scalar($heading));
    $d = json.set($d, "/intro", json.scalar($intro));
    $d = json.set($d, "/empty", json.scalar($empty));
    def rows as list of json.Value;
    for (def it in $items) {
        $rows[] = json.map({
            "url": $it.url,
            "label": $it.label,
            "note": $it.note,
            "class": $it.class
        });
    }
    $d = json.set($d, "/items", json.list($rows));
    return $d;
}

/**
 * The data of `error`.
 * @param site {Site} the site
 * @param heading {string} e.g. `Not found`
 * @param message {string} one sentence for the reader
 * @return {json.Value} the data
 */
export func errorData(site as Site, heading as string, message as string) as json.Value {
    def d as json.Value init common($site, $heading);
    $d = json.set($d, "/heading", json.scalar($heading));
    $d = json.set($d, "/message", json.scalar($message));
    return $d;
}

/**
 * What the edit form shows.
 * @field name {string} the page
 * @field creating {bool} whether the page does not exist yet
 * @field baseRev {int} the revision the text was edited from, 0 for a new page
 * @field format {string} the text's format
 * @field body {string} the text
 * @field comment {string} the edit comment
 * @field notice {string} a sentence above the form, `""` for none
 * @field problems {list of string} the reader's diagnostics
 * @field losses {list of string} what a format switch left out
 * @field previewHtml {string} the rendered text, `""` when not previewed
 * @field saveAnyway {bool} whether to offer "Save anyway" (the text has
 *     diagnostics)
 * @field current {string} the current text, shown beside the editor's after a
 *     conflict; `""` for none
 * @field currentRev {int} its revision
 * @field currentAuthor {string} who saved it, `""` to name no one
 * @field editing {string} who else has the form open, one sentence, `""`
 *     for no one
 * @field action {string} where the form posts, `""` for the page's edit URL
 * @field heading {string} the heading, `""` for "Editing NAME"
 * @field buttons {list of Button} the buttons after Preview
 */
export def struct Edit {
    name as string,
    creating as bool,
    baseRev as int,
    format as string,
    body as string,
    comment as string,
    notice as string,
    problems as list of string,
    losses as list of string,
    previewHtml as string,
    saveAnyway as bool,
    current as string,
    currentRev as int,
    currentAuthor as string,
    editing as string,
    action as string,
    heading as string,
    buttons as list of Button
};

/**
 * One submit button of a form: `action=value`.
 * @field value {string} the action
 * @field label {string} its text
 */
export def struct Button {
    value as string,
    label as string
};

/**
 * The data of `edit`.
 * @param site {Site} the site
 * @param e {Edit} the form's state
 * @return {json.Value} the data
 */
export func editData(site as Site, e as Edit) as json.Value {
    def heading as string init "Editing " + $e.name;
    if ($e.creating) {
        $heading = "Creating " + $e.name;
    }
    if ($e.heading != "") {
        $heading = $e.heading;
    }
    def d as json.Value init common($site, $heading);
    $d = json.set($d, "/heading", json.scalar($heading));
    $d = json.set($d, "/name", json.scalar($e.name));
    def action as string init editUrl($site, $e.name);
    if ($e.action != "") {
        $action = $e.action;
    }
    $d = json.set($d, "/action", json.scalar($action));
    def buttons as list of json.Value;
    for (def b in $e.buttons) {
        $buttons[] = json.map({"value": $b.value, "label": $b.label});
    }
    $d = json.set($d, "/buttons", json.list($buttons));
    $d = json.set($d, "/pageUrl", json.scalar(pageUrl($site, $e.name)));
    $d = json.set($d, "/creating", json.scalar($e.creating));
    $d = json.set($d, "/baseRev", json.scalar("{$e.baseRev}"));
    $d = json.set($d, "/textFormat", json.scalar($e.format));
    def formats as list of json.Value;
    for (def f in ["markdown", "myst", "rst"]) {
        $formats[] = json.map({"value": $f, "selected": $f == $e.format});
    }
    $d = json.set($d, "/formats", json.list($formats));
    $d = json.set($d, "/body", json.scalar($e.body));
    $d = json.set($d, "/comment", json.scalar($e.comment));
    $d = json.set($d, "/notice", json.scalar($e.notice));
    $d = json.set($d, "/problems", json.list(scalars($e.problems)));
    $d = json.set($d, "/losses", json.list(scalars($e.losses)));
    $d = json.set($d, "/previewHtml", json.scalar($e.previewHtml));
    $d = json.set($d, "/saveAnyway", json.scalar($e.saveAnyway));
    $d = json.set($d, "/current", json.scalar($e.current));
    $d = json.set($d, "/currentRev", json.scalar("{$e.currentRev}"));
    $d = json.set($d, "/currentAuthor", json.scalar($e.currentAuthor));
    $d = json.set($d, "/editing", json.scalar($e.editing));
    $d = json.set($d, "/presenceUrl", json.scalar(actionUrl($site, "presence", $e.name)));
    $d = json.set($d, "/previewUrl", json.scalar(actionUrl($site, "preview", $e.name)));
    return $d;
}

/**
 * Strings as JSON scalars, for a template's list.
 * @param xs {list of string} the strings
 * @return {list of json.Value} the scalars
 */
export func scalars(xs as list of string) as list of json.Value {
    def out as list of json.Value;
    for (def x in $xs) {
        $out[] = json.scalar($x);
    }
    return $out;
}

/**
 * One line of the history page.
 * @field rev {int} the revision
 * @field when {string} when it was saved, ISO 8601
 * @field author {string} who saved it, `""` when names are not shown
 * @field via {string} how
 * @field comment {string} the edit comment
 * @field format {string} its format
 * @field size {int} its size in bytes
 * @field delta {int} the size change against the revision before
 * @field purged {bool} whether its text was purged
 */
export def struct HistoryRow {
    rev as int,
    when as string,
         author as string,
         via as string,
         comment as string,
         format as string,
         size as int,
         delta as int,
         purged as bool init false
};

/**
 * The data of `history`.
 * @param site {Site} the site
 * @param name {string} the page
 * @param rows {list of HistoryRow} the revisions, newest first
 * @param authors {bool} whether to show who saved each
 * @param current {int} the current revision: the others may be restored
 * @param admin {bool} whether the reader may purge the older revisions
 * @return {json.Value} the data
 */
export func historyData(
    site as Site,
    name as string,
    rows as list of HistoryRow,
    authors as bool,
    current as int,
    admin as bool) as json.Value {
    def d as json.Value init common($site, "History of " + $name);
    $d = json.set($d, "/admin", json.scalar($admin));
    $d = json.set($d, "/heading", json.scalar("History of " + $name));
    $d = json.set($d, "/name", json.scalar($name));
    $d = json.set($d, "/pageUrl", json.scalar(pageUrl($site, $name)));
    $d = json.set($d, "/authors", json.scalar($authors));
    $d = json.set($d, "/baseRev", json.scalar("{$current}"));
    $d = json.set($d, "/restoreUrl", json.scalar(actionUrl($site, "restore", $name)));
    def out as list of json.Value;
    for (def r in $rows) {
        def delta as string init "{$r.delta}";
        if ($r.delta > 0) {
            $delta = "+" + $delta;
        }
        def row as json.Value init json.map({
            "rev": "{$r.rev}",
            "url": pageUrl($site, $name) + "?rev={$r.rev}",
            "when": $r.when,
                            "author": $r.author,
                            "via": $r.via,
                            "comment": $r.comment,
                            "format": $r.format,
                            "size": "{$r.size}",
                            "delta": $delta
        });
        $row = json.set($row, "/purged", json.scalar($r.purged));
        def purge as string init "";
        if ($admin and $r.rev != $current and not $r.purged) {
            $purge = actionUrl($site, "purge", $name) + "?rev={$r.rev}";
        }
        $row = json.set($row, "/purgeUrl", json.scalar($purge));
        $out[] = json.set(
            $row,
            "/restorable",
            json.scalar($r.rev != $current and $r.size > 0 and not $r.purged));
    }
    $d = json.set($d, "/rows", json.list($out));
    return $d;
}

/**
 * The data of `move`: the form that gives a page a new name.
 * @param site {Site} the site
 * @param name {string} the page
 * @param baseRev {int} its current revision
 * @param target {string} the new name typed so far
 * @param message {string} why the last try failed, `""` for none
 * @param subpages {int} how many live pages are under `NAME/`: the form
 *     offers to move them too
 * @param linking {int} how many other pages link to it: the form offers to
 *     change their links
 * @return {json.Value} the data
 */
export func moveData(
    site as Site,
    name as string,
    baseRev as int,
    target as string,
    message as string,
    subpages as int,
    linking as int) as json.Value {
    def d as json.Value init common($site, "Moving " + $name);
    $d = json.set($d, "/heading", json.scalar("Moving " + $name));
    $d = json.set($d, "/name", json.scalar($name));
    $d = json.set($d, "/action", json.scalar(actionUrl($site, "move", $name)));
    $d = json.set($d, "/pageUrl", json.scalar(pageUrl($site, $name)));
    $d = json.set($d, "/baseRev", json.scalar("{$baseRev}"));
    $d = json.set($d, "/target", json.scalar($target));
    $d = json.set($d, "/message", json.scalar($message));
    $d = json.set($d, "/subpages", json.scalar(plural($subpages, "subpage")));
    $d = json.set($d, "/linking", json.scalar(plural($linking, "page")));
    return $d;
}

# plural is `3 pages`, `1 page`, `""` for none.
func plural(n as int, word as string) as string {
    if ($n == 0) {
        return "";
    }
    if ($n == 1) {
        return "1 " + $word;
    }
    return "{$n} " + $word + "s";
}

/**
 * The data of `purge`: the form that confirms blanking one revision's text.
 * @param site {Site} the site
 * @param name {string} the page
 * @param rev {int} the revision
 * @param message {string} why the last try failed, `""` for none
 * @return {json.Value} the data
 */
export func purgeData(site as Site, name as string, rev as int, message as string) as json.Value {
    def d as json.Value init common($site, "Purging " + $name);
    $d = json.set($d, "/heading", json.scalar("Purge revision {$rev} of " + $name));
    $d = json.set($d, "/action", json.scalar(actionUrl($site, "purge", $name)));
    $d = json.set($d, "/rev", json.scalar("{$rev}"));
    $d = json.set($d, "/revisionUrl", json.scalar(pageUrl($site, $name) + "?rev={$rev}"));
    $d = json.set($d, "/historyUrl", json.scalar(historyUrl($site, $name)));
    $d = json.set($d, "/message", json.scalar($message));
    return $d;
}

/**
 * One line of the audit page.
 * @field when {string} when, ISO 8601
 * @field what {string} what was done (`purge Home revision 3`, `anonymize`)
 * @field user {string} whose text or name
 * @field by {string} who did it
 * @field reason {string} why
 */
export def struct AuditRow {
    when as string,
         what as string,
         user as string,
         by as string,
         reason as string
};

/**
 * The data of `audit`: every purge and anonymization, newest first, and the
 * form that anonymizes a user.
 * @param site {Site} the site
 * @param rows {list of AuditRow} the audit
 * @param message {string} what the last action did or why it failed
 * @return {json.Value} the data
 */
export func auditData(site as Site, rows as list of AuditRow, message as string) as json.Value {
    def d as json.Value init common($site, "Audit");
    $d = json.set($d, "/heading", json.scalar("Purges and anonymizations"));
    $d = json.set($d, "/message", json.scalar($message));
    def out as list of json.Value;
    for (def r in $rows) {
        $out[] = json.map({
            "when": $r.when, "what": $r.what, "user": $r.user, "by": $r.by, "reason": $r.reason
        });
    }
    $d = json.set($d, "/rows", json.list($out));
    return $d;
}

/**
 * The data of `delete`: the form that confirms a delete.
 * @param site {Site} the site
 * @param name {string} the page
 * @param baseRev {int} its current revision
 * @param linked {list of string} the pages that link to it
 * @param message {string} why the last try failed, `""` for none
 * @return {json.Value} the data
 */
export func deleteData(
    site as Site,
    name as string,
    baseRev as int,
    linked as list of string,
    message as string) as json.Value {
    def d as json.Value init common($site, "Deleting " + $name);
    $d = json.set($d, "/heading", json.scalar("Deleting " + $name));
    $d = json.set($d, "/name", json.scalar($name));
    $d = json.set($d, "/action", json.scalar(actionUrl($site, "delete", $name)));
    $d = json.set($d, "/pageUrl", json.scalar(pageUrl($site, $name)));
    $d = json.set($d, "/baseRev", json.scalar("{$baseRev}"));
    $d = json.set($d, "/linked", json.list(scalars($linked)));
    $d = json.set($d, "/message", json.scalar($message));
    return $d;
}

/**
 * One line of the recent changes page.
 * @field page {string} the page
 * @field rev {int} the revision
 * @field when {string} when, ISO 8601
 * @field author {string} who, `""` when names are not shown
 * @field comment {string} the edit comment
 * @field delta {string} the size change, signed, `""` when unknown
 */
export def struct RecentRow {
    page as string,
    rev as int,
    when as string,
         author as string,
         comment as string,
         delta as string
};

/**
 * The data of `recent`.
 * @param site {Site} the site
 * @param rows {list of RecentRow} the changes, newest first
 * @param authors {bool} whether to show who made each
 * @param feed {bool} whether the wiki has a feed (`base_url` is set)
 * @return {json.Value} the data
 */
export func recentData(
    site as Site,
    rows as list of RecentRow,
    authors as bool,
    feed as bool) as json.Value {
    def d as json.Value init common($site, "Recent changes");
    $d = json.set($d, "/heading", json.scalar("Recent changes"));
    $d = json.set($d, "/authors", json.scalar($authors));
    $d = json.set($d, "/feed", json.scalar($feed));
    def out as list of json.Value;
    for (def r in $rows) {
        def url as string init pageUrl($site, $r.page) + "?rev={$r.rev}";
        if ($site.exported) {
            $url = pageUrl($site, $r.page);
        }
        $out[] = json.map({
            "page": $r.page,
            "url": $url,
            "pageUrl": pageUrl($site, $r.page),
            "rev": "{$r.rev}",
            "when": $r.when,
                            "author": $r.author,
                            "comment": $r.comment,
                            "delta": $r.delta
        });
    }
    $d = json.set($d, "/rows", json.list($out));
    return $d;
}

/**
 * One group on the groups page.
 * @field name {string} the group
 * @field description {string} what it is for
 * @field members {list of string} its users
 * @field grants {list of string} its grants, one line each
 *     (`edit, review on Handbook/`)
 */
export def struct GroupRow {
    name as string,
    description as string,
    members as list of string,
    grants as list of string
};

/**
 * The data of `groups`: groups, members, grants and review policies, and the
 * forms that change them.
 * @param site {Site} the site
 * @param rows {list of GroupRow} the groups
 * @param policies {list of string} the review policies, one line each
 * @param admin {bool} whether the reader is an admin (groups and members)
 * @param members {bool} whether members are kept by lore (`static` mode)
 * @param message {string} the outcome of the last change, `""` for none
 * @return {json.Value} the data
 */
export func groupsData(
    site as Site,
    rows as list of GroupRow,
    policies as list of string,
    admin as bool,
    members as bool,
    message as string) as json.Value {
    def d as json.Value init common($site, "Groups and permissions");
    $d = json.set($d, "/heading", json.scalar("Groups and permissions"));
    $d = json.set($d, "/admin", json.scalar($admin));
    $d = json.set($d, "/keepsMembers", json.scalar($members));
    $d = json.set($d, "/message", json.scalar($message));
    def out as list of json.Value;
    for (def g in $rows) {
        def row as json.Value init json.map({"name": $g.name, "description": $g.description});
        $row = json.set($row, "/members", json.list(scalars($g.members)));
        $out[] = json.set($row, "/grants", json.list(scalars($g.grants)));
    }
    $d = json.set($d, "/groups", json.list($out));
    $d = json.set($d, "/policies", json.list(scalars($policies)));
    return $d;
}

/**
 * The data of `proposals`: a user's own proposals, and those waiting for
 * their review.
 * @param site {Site} the site
 * @param own {list of Item} theirs
 * @param waiting {list of Item} the others', in review on pages they review
 * @return {json.Value} the data
 */
export func proposalsData(
    site as Site,
    own as list of Item,
    waiting as list of Item) as json.Value {
    def d as json.Value init common($site, "Proposals");
    $d = json.set($d, "/heading", json.scalar("Proposals"));
    $d = json.set($d, "/own", json.list(itemValues($own)));
    $d = json.set($d, "/waiting", json.list(itemValues($waiting)));
    return $d;
}

func itemValues(items as list of Item) as list of json.Value {
    def out as list of json.Value;
    for (def it in $items) {
        $out[] = json.map({
            "url": $it.url,
            "label": $it.label,
            "note": $it.note,
            "class": $it.class
        });
    }
    return $out;
}

/**
 * A proposal's URL.
 * @param site {Site} the site
 * @param id {int} the proposal
 * @return {string} e.g. `/proposals/7`
 */
export func proposalUrl(site as Site, id as int) as string {
    return $site.root + "proposals/{$id}";
}

/**
 * Add the pages that link to a page, for an export's footer.
 * @param site {Site} the site
 * @param d {json.Value} a page's data
 * @param from {list of string} the linking pages, by name
 * @return {json.Value} the data with `linkedFrom`
 */
export func withLinkedFrom(site as Site, d as json.Value, from as list of string) as json.Value {
    def out as list of json.Value;
    for (def n in $from) {
        $out[] = json.map({"url": pageUrl($site, $n), "label": $n});
    }
    return json.set($d, "/linkedFrom", json.list($out));
}

/**
 * One search result.
 * @field name {string} the page
 * @field title {string} its title
 * @field snippet {string} plain text around the first hit
 */
export def struct Result {
    name as string,
    title as string,
    snippet as string
};

/**
 * The data of `search`.
 * @param site {Site} the site
 * @param query {string} what was searched for, `""` before a search
 * @param results {list of Result} the results, best first
 * @param message {string} a sentence instead of results, `""` for none
 * @return {json.Value} the data
 */
export func searchData(
    site as Site,
    query as string,
    results as list of Result,
    message as string) as json.Value {
    def title as string init "Search";
    if ($query != "") {
        $title = "Search: " + $query;
    }
    def d as json.Value init common($site, $title);
    $d = json.set($d, "/heading", json.scalar("Search"));
    $d = json.set($d, "/query", json.scalar($query));
    $d = json.set($d, "/message", json.scalar($message));
    def out as list of json.Value;
    for (def r in $results) {
        def label as string init $r.title;
        if ($label == "") {
            $label = $r.name;
        }
        def note as string init "";
        if ($label != $r.name) {
            $note = $r.name;
        }
        $out[] = json.map({
            "url": pageUrl($site, $r.name),
            "label": $label,
            "note": $note,
            "snippet": $r.snippet
        });
    }
    $d = json.set($d, "/results", json.list($out));
    return $d;
}

/**
 * The data of `login`.
 * @param site {Site} the site
 * @param next {string} where to go after signing in, a path on this site
 * @param user {string} the name to fill in
 * @param message {string} why the last try failed, `""` for none
 * @return {json.Value} the data
 */
export func loginData(
    site as Site,
    next as string,
    user as string,
    message as string) as json.Value {
    def d as json.Value init common($site, "Sign in");
    $d = json.set($d, "/heading", json.scalar("Sign in"));
    $d = json.set($d, "/next", json.scalar($next));
    $d = json.set($d, "/name", json.scalar($user));
    $d = json.set($d, "/message", json.scalar($message));
    return $d;
}

/**
 * The data of `password`.
 * @param site {Site} the site
 * @param forced {bool} whether the user must change a first password
 * @param rules {string} the rules, one sentence
 * @param problems {list of string} what the new password lacked
 * @param message {string} a sentence above the form, `""` for none
 * @return {json.Value} the data
 */
export func passwordData(
    site as Site,
    forced as bool,
    rules as string,
    problems as list of string,
    message as string) as json.Value {
    def d as json.Value init common($site, "Change your password");
    $d = json.set($d, "/heading", json.scalar("Change your password"));
    $d = json.set($d, "/forced", json.scalar($forced));
    $d = json.set($d, "/rules", json.scalar($rules));
    $d = json.set($d, "/problems", json.list(scalars($problems)));
    $d = json.set($d, "/message", json.scalar($message));
    return $d;
}

/**
 * The output actions of a template that print a value without `| html`: the
 * escaping rule, checked by the tests and, for a site's own templates, by
 * `lore check`. The values in `BARE` are the ones allowed bare.
 * @param src {string} a template's source
 * @return {list of string} each offending action, as written
 */
export func unescaped(src as string) as list of string {
    def out as list of string;
    def rest as string init $src;
    while (strings.contains($rest, '{{')) {
        def open as int init strings.indexOf($rest, '{{');
        def close as int init strings.indexOf($rest, '}}', $open);
        if ($close < 0) {
            break;
        }
        def action as string init $rest[$open..$close + 2];
        if (printsBare($action)) {
            $out[] = $action;
        }
        $rest = $rest[$close + 2..];
    }
    return $out;
}

# Words that start an action which prints nothing.
def const CONTROL as list of string init [
    "if",
    "else",
    "end",
    "range",
    "with",
    "define",
    "block",
    "template",
    '/*'
];

# printsBare reports whether `action` prints a value other than those in BARE
# without a final `| html`.
func printsBare(action as string) as bool {
    def inner as string init strings.trim(strings.trimSet($action[2..len($action) - 2], "-"));
    if ($inner == "" or strings.contains($inner, ":=")) {
        return false;
    }
    def first as string init strings.split($inner, " ")[0];
    for (def word in CONTROL) {
        if ($first == $word or strings.startsWith($inner, '/*')) {
            return false;
        }
    }
    if (lists.contains(BARE, $inner)) {
        return false;
    }
    def pipes as list of string init strings.split($inner, "|");
    return strings.trim($pipes[len($pipes) - 1]) != "html";
}
