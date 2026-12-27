# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

/**
 * White-box tests for `markup.j`.
 * @module markup_test
 */
use testing;

func testEachFormatParses() {
    testing.assertEqual(title(parse("markdown", "# Hello\n\ntext"), "P"), "Hello");
    testing.assertEqual(title(parse("myst", "# Hello\n\ntext"), "P"), "Hello");
    testing.assertEqual(title(parse("rst", "Hello\n=====\n\ntext\n"), "P"), "Hello");
    testing.assertEqual(title(parse("markdown", "just text"), "Page name"), "Page name");
}

func testMarkdownHasWikiLinksAndMaths() {
    def h as string init toHtml(parse("markdown", "[[Home]] and $x^2$"));
    testing.assertContains($h, "<a href=\"Home\">Home</a>");
    testing.assertTrue(not strings.contains($h, "$x^2$"));
}

func testAnUnknownFormatIsRefused() {
    testing.assertThrowsArgs("parse", ["textile", "x"], "value");
}

# Raw HTML never reaches the page, in any format.
func testRawHtmlIsNotRendered() {
    testing.assertFalse(strings.contains(
        toHtml(parse("markdown", "<script>x()</script>")),
        "<script>"));
    testing.assertFalse(strings.contains(
        toHtml(parse("myst", "<div onclick=\"x()\">a</div>")),
        "<div"));
    testing.assertFalse(strings.contains(
        toHtml(parse("rst", ".. raw:: html\n\n   <script>x()</script>\n")),
        "<script>"));
}

func testCheckReportsReaderDiagnostics() {
    testing.assertEqual(check("markdown", '```{nosuch}' + "\nx\n```\n"), []);
    testing.assertTrue(len(check("myst", '```{nosuchdirective}' + "\nx\n```\n")) > 0);
    testing.assertTrue(len(check("rst", ".. nosuchdirective::\n\n   x\n")) > 0);
}

func testExtensions() {
    testing.assertEqual(extension("markdown"), ".md");
    testing.assertEqual(extension("myst"), ".md");
    testing.assertEqual(extension("rst"), ".rst");
}

func testSplitMarkdownFrontMatter() {
    def f as PageFile init splitFile(
        ".md",
        "---\ntitle: Install\npage: Deck guide/Install\nformat: myst\n---\n\n# Install\n");
    testing.assertEqual($f.meta["page"], "Deck guide/Install");
    testing.assertEqual($f.meta["format"], "myst");
    testing.assertEqual($f.meta["title"], "Install");
    testing.assertEqual($f.body, "# Install\n");
    testing.assertEqual(splitFile(".md", "# No front matter\n").body, "# No front matter\n");
    testing.assertEqual(splitFile(".md", "---\nunclosed\n").body, "---\nunclosed\n");
}

func testSplitRstDocinfo() {
    def f as PageFile init splitFile(
        ".rst",
        ":page: Deck guide/Setup\n:revision: 3\n\nSetup\n=====\n");
    testing.assertEqual($f.meta["page"], "Deck guide/Setup");
    testing.assertEqual($f.body, "Setup\n=====\n");
    # A field list of other keys is the page's own.
    testing.assertEqual(splitFile(".rst", ":Author: me\n\nText\n").body, ":Author: me\n\nText\n");
}

func testConvertKeepsPageLinks() {
    def c as Converted init convert("markdown", "rst", "See [[Deck guide]].\n");
    testing.assertContains($c.text, "`Deck guide <Deck_guide>`__");
    testing.assertEqual($c.losses, []);
    testing.assertEqual(links.targets(parse("rst", $c.text)), ["Deck guide"]);
    def back as Converted init convert("rst", "markdown", $c.text);
    testing.assertEqual(links.targets(parse("markdown", $back.text)), ["Deck guide"]);
}

func testConvertListsLosses() {
    def c as Converted init convert("markdown", "rst", "| a | b |\n|:--|--:|\n| 1 | 2 |\n");
    testing.assertEqual($c.losses, ["a cell's align (left out), 4 times"]);
    testing.assertContains($c.text, "+---+---+");
    testing.assertThrowsArgs("convert", ["markdown", "html", "x"], "value");
}
