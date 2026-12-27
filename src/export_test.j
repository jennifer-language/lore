# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1

/**
 * White-box tests for `export.j`; the round trip against the database
 * `LORE_TEST_DATABASE` names (emptied first).
 * @module export_test
 */
use testing;
use os;
use encoding;
import "./importer.j" as importer;
import "./links.j" as links;

func testRelativePaths() {
    testing.assertEqual(relative("Home.md", "Deck_guide/Install.md"), "Deck_guide/Install.md");
    testing.assertEqual(relative("Deck_guide/Install.md", "Home.md"), "../Home.md");
    testing.assertEqual(relative("Deck_guide/Install.md", "Deck_guide/Setup.rst"), "Setup.rst");
    testing.assertEqual(relative("A/B/C.md", "A/D/E.md"), "../D/E.md");
}

func page(name as string, format as string, body as string) as Page {
    return Page{
        name: $name,
        title: $name,
        rev: 3,
        format: $format,
        body: $body,
        savedAt: "2026-12-11T14:02:33Z",
        editor: "alice",
        authors: ["bob", "alice"],
        file: noFile()
    };
}

func noFile() as store.File {
    def none as store.File;
    return $none;
}

func testAPageFile() {
    def formats as map of string to string init {"Home": "markdown", "Deck guide/Setup": "rst"};
    def f as list of string init pageFile(
        page("Home", "markdown", "# Home\n\nSee [[Deck guide/Setup]] and [[Nowhere]].\n"),
        $formats,
        SourceOptions{toMarkdown: false, lossy: false, authors: false, bare: false});
    testing.assertEqual($f[0], "Home.md");
    testing.assertContains($f[1], 'page: "Home"');
    testing.assertContains($f[1], 'revision: "3"');
    testing.assertContains($f[1], "](<Deck_guide/Setup.rst>)");
    testing.assertContains($f[1], "](<Nowhere.md>)");
    testing.assertFalse(strings.contains($f[1], "alice"));
    def r as list of string init pageFile(
        page("Deck guide/Setup", "rst", "Setup\n=====\n\nBack `home <Home>`__.\n"),
        $formats,
        SourceOptions{toMarkdown: false, lossy: false, authors: true, bare: false});
    testing.assertEqual($r[0], "Deck_guide/Setup.rst");
    testing.assertContains($r[1], ":page: Deck guide/Setup\n");
    testing.assertContains($r[1], ":authors: bob, alice\n");
    testing.assertContains($r[1], "`home <../Home.md>`__");
}

# Converting to CommonMark refuses what it cannot hold (a labelled equation),
# unless lossy.
func testToMarkdownAndLosses() {
    def table as Page init page("T", "markdown", "| a | b |\n|:--|--:|\n| 1 | 2 |\n");
    def myst as Page init page("M", "myst", '```{math}' + "\n:label: eq1\nx^2\n```\n");
    def o as SourceOptions init SourceOptions{
        toMarkdown: true,
        lossy: false,
        authors: false,
        bare: true
    };
    testing.assertEqual(pageFile($table, {}, $o)[0], "T.md");
    def refused as list of string init pageFile($myst, {}, $o);
    testing.assertEqual($refused[0], "");
    testing.assertContains($refused[1], "--lossy");
    $o.lossy = true;
    testing.assertEqual(pageFile($myst, {}, $o)[0], "M.md");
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
            comment: "",
            baseRev: 0
        });
}

# Export, then import into an empty wiki: the same pages, the same text, the
# same links.
func testExportThenImport() {
    if (os.getEnv("LORE_TEST_DATABASE") == "") {
        return;
    }
    def st as store.Store init store.open(os.getEnv("LORE_TEST_DATABASE"));
    store.dropAll($st);
    store.migrate($st);
    save($st, "Home", "markdown", "# Home\n\nSee [[Deck guide]] and [[Deck guide/Setup]].\n");
    save(
        $st,
        "Deck guide",
        "myst",
        "# Deck guide\n\n" + '```{note}' + "\nRead " + '{doc}`setup <Deck_guide/Setup>`' +
            ".\n```\n");
    save($st, "Deck guide/Setup", "rst", "Setup\n=====\n\nBack `home <Home>`__.\n");
    def s as Snapshot init snapshot($st, false, "");
    testing.assertEqual(len($s.pages), 3);
    def dir as string init fs.makeTempDir(os.tempDir(), "lore-export-");
    def out as string init path.join($dir, "out");
    def rep as Report init writeSource(
        $s,
        $out,
        "Home",
        SourceOptions{toMarkdown: false, lossy: false, authors: false, bare: false});
    testing.assertEqual($rep.problems, []);
    testing.assertEqual(
        lists.sort($rep.files),
        ["Deck_guide.md", "Deck_guide/Setup.rst", "Home.md", "SUMMARY.md"]);
    testing.assertContains(
        fs.readString(path.join($out, "SUMMARY.md")),
        "- [Home](<Home.md>)\n- [Deck guide](<Deck_guide.md>)\n" +
            "  - [Setup](<Deck_guide/Setup.rst>)");
    def before as map of string to string;
    for (def p in $s.pages) {
        $before[$p.name] = search.plainText(markup.parse($p.format, $p.body));
    }
    store.dropAll($st);
    store.migrate($st);
    def imp as importer.Report init importer.importSource($st, $out, "import");
    testing.assertEqual($imp.failed, []);
    testing.assertEqual(len($imp.created), 3);
    for (def name in $before) {
        def r as store.Revision init store.revision($st, $name, 1);
        testing.assertEqual(search.plainText(markup.parse($r.format, $r.body)), $before[$name]);
    }
    testing.assertEqual(store.revision($st, "Deck guide", 1).format, "myst");
    testing.assertEqual(store.linksFrom($st, "Home"), ["Deck guide", "Deck guide/Setup"]);
    testing.assertEqual(store.linksFrom($st, "Deck guide/Setup"), ["Home"]);
    testing.assertEqual(store.linksFrom($st, "Deck guide"), ["Deck guide/Setup"]);
    fs.removeAll($dir);
    store.close($st);
}

# A file page is the file itself, at its name; links and images point at it;
# its description, when it has one, sits beside it as NAME.md.
func testAFileExports() {
    def dir as string init fs.makeTempDir(os.tempDir(), "lore-files-");
    def img as Page init page("Project1/dot.png", "markdown", "");
    $img.file = store.File{
        page: "Project1/dot.png",
        rev: 1,
        contentType: "image/png",
        size: 3,
        sha256: "",
        width: 1,
        height: 1,
        data: encoding.encode("utf-8", "PNG")
    };
    def doc as Page init page("Project1/Report.pdf", "markdown", "The yearly report.\n");
    $doc.file = $img.file;
    $doc.file.page = "Project1/Report.pdf";
    def user as Page init page(
        "Project1",
        "markdown",
        "![dot](<Project1/dot.png>) and [report](<Project1/Report.pdf>)\n");
    def s as Snapshot init Snapshot{change: 3, pages: [$user, $img, $doc], redirects: {}};
    def o as SourceOptions init SourceOptions{
        toMarkdown: false,
        lossy: false,
        authors: false,
        bare: false
    };
    def rep as Report init writeSource($s, path.join($dir, "out"), "Project1", $o);
    testing.assertEqual($rep.problems, []);
    def out as string init path.join($dir, "out");
    testing.assertEqual(
        encoding.decode("utf-8", fs.readBytes(path.join($out, "Project1/dot.png"))),
        "PNG");
    testing.assertTrue(fs.exists(path.join($out, "Project1/Report.pdf")));
    testing.assertTrue(fs.exists(path.join($out, "Project1/Report.pdf.md")));
    testing.assertFalse(fs.exists(path.join($out, "Project1/dot.png.md")));
    def text as string init fs.readString(path.join($out, "Project1.md"));
    testing.assertContains($text, "![dot](<Project1/dot.png>)");
    testing.assertContains($text, "[report](<Project1/Report.pdf>)");
    testing.assertFalse(strings.contains(fs.readString(path.join($out, "SUMMARY.md")), "dot.png"));
    fs.removeAll($dir);
}
