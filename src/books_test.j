# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1

/**
 * White-box tests for `books.j`.
 * @module books_test
 */
use testing;
use images;
use encoding;
import "@jennifer/themes/themefile.j" as themefile;
import "./theme.j" as theme;

func page(name as string, format as string, body as string) as ex.Page {
    return ex.Page{
        name: $name,
        title: $name,
        rev: 1,
        format: $format,
        body: $body,
        savedAt: "2026-12-17T10:00:00Z",
        editor: "a",
        authors: [],
        file: noFile()
    };
}

func noFile() as store.File {
    def none as store.File;
    return $none;
}

func pages() as list of ex.Page {
    return [
        page(
            "Home",
            "markdown",
            "# Home\n\nSee [[Deck guide]] and [[Nowhere]].\n\n### Deep\n\nText.\n"),
        page("Deck guide", "rst", "Deck guide\n==========\n\nBack `home <Home>`__.\n")
    ];
}

func look() as Look {
    def l as themefile.Loaded init theme.resolve("grimoire");
    return Look{
        paper: theme.paper($l),
        fontFile: "",
        title: "The wiki",
        date: "2026-12-17T10:00:00Z",
        lang: "en",
        authors: [],
        creator: "lore test",
        pdfa: false
    };
}

func testAnchors() {
    testing.assertEqual(anchor("Deck guide/Install"), "page-deck-guide-install");
    testing.assertEqual(anchor("Café"), "page-cafe");
}

# A title, the contents, then one chapter per page: links between chapters,
# others plain, no heading level skipped.
func testABook() {
    def tree as doctree.Node init bookTree(pages(), "The wiki", "2026-12-17T10:00:00Z");
    def kinds as list of string;
    for (def k in $tree.children) {
        $kinds[] = $k.kind;
    }
    testing.assertEqual($kinds[..3], ["heading", "paragraph", "toc"]);
    testing.assertEqual($tree.children[3].attrs["id"], "page-home");
    def html as string init markup.toHtml($tree);
    testing.assertContains($html, '<a href="#page-deck-guide">Deck guide</a>');
    testing.assertContains($html, "<em>Nowhere</em>");
    testing.assertContains($html, '<h2 id="page-home--deep">Deep</h2>');
    testing.assertContains($html, '<h1 id="page-deck-guide">Deck guide</h1>');
}

func testAPageAlone() {
    def tree as doctree.Node init pageTree(
        page("Note", "markdown", "Just [[Home]].\n"),
        "https://wiki.example/");
    testing.assertEqual($tree.children[0].kind, "heading");
    testing.assertContains(markup.toHtml($tree), 'href="https://wiki.example/wiki/Home"');
    testing.assertContains(
        markup.toHtml(pageTree(page("Note", "markdown", "Just [[Home]].\n"), "")),
        "<em>Home</em>");
}

func testEachFormat() {
    def tree as doctree.Node init bookTree(pages(), "The wiki", "2026-12-17T10:00:00Z");
    testing.assertEqual(encoding.decode("iso-8859-1", render($tree, look(), "pdf")[..5]), "%PDF-");
    testing.assertEqual(encoding.decode("iso-8859-1", render($tree, look(), "docx")[..2]), "PK");
    testing.assertEqual(encoding.decode("iso-8859-1", render($tree, look(), "odt")[..2]), "PK");
    testing.assertThrowsArgs("render", [$tree, look(), "rtf"], "value");
    def a as Look init look();
    $a.pdfa = true;
    testing.assertThrowsArgs("render", [$tree, $a, "pdf"], "value");
    testing.assertEqual(losses(bookTree(pages(), "T", "2026-12-17T10:00:00Z"), "pdf"), []);
    testing.assertEqual(
        losses(markup.parse("markdown", "```js\nx\n```\n"), "pdf"),
        ["code lang (1)"]);
}

# A page's image is in its PDF and its DOCX, from Look.images.
func testImagesAreEmbedded() {
    def p as ex.Page init page("Project1", "markdown", "# P\n\n![a dot](./Project1/dot.png)\n");
    def tree as doctree.Node init pageTree($p, "");
    def plain as Look init look();
    def with as Look init look();
    $with.images = {"Project1/dot.png": images.encode("png", images.create(40, 30))};
    testing.assertTrue(len(render($tree, $with, "pdf")) > len(render($tree, $plain, "pdf")));
    testing.assertTrue(len(render($tree, $with, "docx")) > len(render($tree, $plain, "docx")));
}

# Two chapters with a heading of the same name: each page's link stays in it.
func testLinksToAHeadingStayInTheirChapter() {
    def text as string init "# T\n\n[top](#t) [go](#setup)\n\n## Setup\n";
    def html as string init markup.toHtml(bookTree(
        [
            page("One", "markdown", $text),
            page("Two", "myst", $text)
        ],
        "Book",
        "2026-12-17T10:00:00Z"));
    testing.assertContains($html, '<a href="#page-one">top</a> <a href="#page-one--setup">go</a>');
    testing.assertContains($html, '<h2 id="page-one--setup">');
    testing.assertContains($html, '<a href="#page-two--setup">go</a>');
    testing.assertContains($html, '<h2 id="page-two--setup">');
    testing.assertContains(
        markup.toHtml(pageTree(page("One", "markdown", $text), "")),
        '<h2 id="setup">');
}
