# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1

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

func testAnchorsAreGithubs() {
    testing.assertEqual(anchor("Setup steps"), "setup-steps");
    testing.assertEqual(anchor("What's new in 0.2?"), "whats-new-in-02");
    testing.assertEqual(anchor("Größe & Gewicht"), "größe--gewicht");
    testing.assertEqual(anchor("snake_case"), "snake_case");
    testing.assertEqual(anchor("???"), "section");
}

func testEveryHeadingHasAnAnchor() {
    def h as string init toHtml(parse(
        "markdown",
        "# Setup `now`\n\n## Again\n\n## Again\n\n> ## Again\n\n## Again 1\n"));
    testing.assertContains($h, '<h1 id="setup-now">');
    testing.assertContains($h, '<h2 id="again">');
    testing.assertContains($h, '<h2 id="again-1">');
    testing.assertContains($h, '<h2 id="again-2">');
    testing.assertContains($h, '<h2 id="again-1-1">');
}

# A label keeps its id, and no made-up anchor takes it, whatever the order.
func testAPagesOwnIdsWin() {
    def h as string init toHtml(parse("myst", "# Setup\n\n(setup)=\n## Other\n"));
    testing.assertContains($h, '<h1 id="setup-1">Setup</h1>');
    testing.assertContains($h, '<h2 id="setup">Other</h2>');
    testing.assertContains(
        toHtml(parse("markdown", "# fn 1\n\nx[^1]\n\n[^1]: n\n")),
        'id="fn-1-1"');
}

func testCodeIsHighlighted() {
    def h as string init toHtml(parse(
        "markdown",
        "```python\nx = \"<b>\"  # one\n```\n\n- a\n\n  ```sql\n  SELECT 1\n  ```\n\n```nosuch\na < b\n```\n"));
    testing.assertContains($h, '<span class="hljs-string">&quot;&lt;b&gt;&quot;</span>');
    testing.assertContains($h, '<span class="hljs-comment"># one</span></code></pre>');
    testing.assertContains($h, '<span class="hljs-keyword">SELECT</span>');
    testing.assertContains($h, '<code class="language-nosuch">a &lt; b</code>');
    testing.assertFalse(strings.contains($h, "<b>"));
    testing.assertContains(
        toHtml(parse("rst", ".. code-block:: python\n\n   def f(): pass\n")),
        '<span class="hljs-keyword">def</span>');
}

func testMuchCodeStaysPlain() {
    def big as string init strings.replicate("x = 1\n", MAX_HIGHLIGHT // 6 + 1);
    def h as string init toHtml(parse("markdown", "```py\n" + $big + "```\n\n```py\ny = 2\n```\n"));
    testing.assertEqual(strings.count($h, "<span"), 1);
    testing.assertContains($h, 'y = <span class="hljs-number">2</span>');
}
