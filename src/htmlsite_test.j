# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1

/**
 * White-box tests for `htmlsite.j`, against the database
 * `LORE_TEST_DATABASE` names (emptied first).
 * @module htmlsite_test
 */
use testing;
use os;
import "@jennifer/themes/themefile.j" as themefile;
import "./theme.j" as theme;

func parts(baseUrl as string, strict as bool) as Parts {
    def l as themefile.Loaded init theme.resolve("nordic");
    return Parts{
        view: view.load("templates", ""),
        site: view.Site{root: "", mode: "", frontPage: "Home", version: "test"},
        staticDir: "static",
        themeCss: theme.stylesheet($l),
        themeDir: $l.dir,
        themeFiles: $l.files,
        baseUrl: $baseUrl,
        authors: false,
        strict: $strict
    };
}

func save(st as store.Store, name as string, format as string, body as string) as null {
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
            comment: "first",
            baseRev: 0
        });
}

func wiki() as store.Store {
    def st as store.Store init store.open(os.getEnv("LORE_TEST_DATABASE"));
    store.dropAll($st);
    store.migrate($st);
    save(
        $st,
        "Home",
        "markdown",
        "# Home\n\nSee [[Deck guide/Setup]], [[Old name]] and [[Nowhere]].\n");
    save($st, "Old name", "markdown", "Moved soon.\n");
    store.move(
        $st,
        "Old name",
        "New name",
        store.Act{author: "a", via: "t", comment: "", baseRev: 1});
    save($st, "Deck guide/Setup", "rst", "Setup\n=====\n\nBack `home <Home>`__.\n");
    return $st;
}

func testAStaticSite() {
    if (os.getEnv("LORE_TEST_DATABASE") == "") {
        return;
    }
    def st as store.Store init wiki();
    def dir as string init fs.makeTempDir(os.tempDir(), "lore-html-");
    def out as string init path.join($dir, "site");
    def rep as ex.Report init writeHtml(
        ex.snapshot($st, false, ""),
        store.recent($st, 100),
        $out,
        parts("https://wiki.example/", false));
    testing.assertEqual($rep.problems, []);
    testing.assertEqual($rep.notes, ["missing page Nowhere, linked from Home"]);
    for (def f in [
        "index.html",
        "wiki/Home.html",
        "wiki/Deck_guide/Setup.html",
        "wiki/Old_name.html",
        "wiki/New_name.html",
        "all.html",
        "recent.html",
        "recent.xml",
        "search.json",
        "static/lore.css",
        "static/lore.js",
        "static/theme.css"
    ]) {
        testing.assertTrue(fs.isFile(path.join($out, $f)));
    }
    def setup as string init fs.readString(path.join($out, "wiki/Deck_guide/Setup.html"));
    testing.assertContains($setup, 'href="../../static/theme.css"');
    testing.assertContains($setup, '<a href="../../wiki/Home.html">home</a>');
    testing.assertContains($setup, 'Linked from <a href="../../wiki/Home.html">Home</a>');
    testing.assertFalse(strings.contains($setup, "/edit/"));
    testing.assertFalse(strings.contains($setup, "Sign in"));
    def home as string init fs.readString(path.join($out, "index.html"));
    testing.assertContains($home, '<a href="wiki/Deck_guide/Setup.html">Deck guide/Setup</a>');
    testing.assertContains($home, "<em>Nowhere</em>");
    testing.assertContains($home, 'data-index="search.json"');
    testing.assertContains(
        fs.readString(path.join($out, "wiki/Old_name.html")),
        'url=../wiki/New_name.html');
    testing.assertContains(
        fs.readString(path.join($out, "search.json")),
        '"u":"wiki/Deck_guide/Setup.html"');
    testing.assertContains(
        fs.readString(path.join($out, "recent.xml")),
        "https://wiki.example/wiki/Home.html");
    testing.assertFalse(strings.contains(fs.readString(path.join($out, "recent.html")), "alice"));
    fs.removeAll($dir);
    store.close($st);
}

func testStrictRefusesMissingPages() {
    if (os.getEnv("LORE_TEST_DATABASE") == "") {
        return;
    }
    def st as store.Store init wiki();
    def dir as string init fs.makeTempDir(os.tempDir(), "lore-html-");
    def rep as ex.Report init writeHtml(
        ex.snapshot($st, false, ""),
        [],
        path.join($dir, "site"),
        parts("", true));
    testing.assertEqual($rep.problems, ["missing page Nowhere, linked from Home"]);
    testing.assertFalse(fs.exists(path.join($dir, "site")));
    fs.removeAll($dir);
    store.close($st);
}

func testTheCheckFindsABrokenLink() {
    def dir as string init fs.makeTempDir(os.tempDir(), "lore-html-");
    fs.writeString(
        path.join($dir, "a.html"),
        "<html><head><title>A</title></head><body><main><a href=\"b.html\">b</a>" +
            "<a href=\"https://elsewhere.example/\">x</a>" +
            "<a href=\"#top\">t</a></main></body></html>");
    testing.assertEqual(check($dir), ["a.html: b.html is not a file of the export"]);
    fs.writeString(path.join($dir, "b.html"), "<html><head></head><body></body></html>");
    testing.assertEqual(check($dir), ["b.html: 0 main and 0 title elements, not one each"]);
    fs.removeAll($dir);
}
