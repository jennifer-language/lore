# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1

/**
 * White-box tests for `links.j`.
 * @module links_test
 */
use testing;
import "markdown.j" as markdown;
import "myst.j" as myst;
import "rst.j" as rst;

func md(s as string) as doctree.Node {
    return wikiLinks(markdown.parse($s));
}

func html(tree as doctree.Node, existing as map of string to bool) as string {
    return doctree.renderHtml(resolve($tree, $existing, "/wiki/", ""));
}

func testWikiLinksBecomeLinkNodes() {
    testing.assertEqual(
        targets(md("See [[Home]], [[deck_guide/install|the guide]].")),
        ["Home", "Deck guide/install"]);
    def h as string init html(md("See [[Home|start here]] now"), {"Home": true});
    testing.assertContains($h, '<a href="/wiki/Home">start here</a>');
    testing.assertContains($h, "See ");
    testing.assertContains($h, " now");
}

func testWikiLinksInsideEmphasisAndCodeSpans() {
    testing.assertEqual(targets(md("**[[Bold link]]** and `[[not a link]]`")), ["Bold link"]);
}

# The same page links in every format's own syntax.
func testEveryFormatsPageLinks() {
    def want as list of string init ["Home", "Deck guide/Install"];
    testing.assertEqual(targets(md('[[Home]] and [x](<Deck guide/Install>)')), $want);
    testing.assertEqual(
        targets(myst.parse('{doc}`start <Home>` and {doc}`Deck guide/Install`')),
        $want);
    # reST drops the spaces of a link target, so names are written with `_`.
    testing.assertEqual(
        targets(rst.parse('`start <Home>`__ and `x <Deck_guide/Install>`__')),
        $want);
}

func testOtherLinksAreNotPageLinks() {
    testing.assertEqual(
        targets(md("[a](https://x.org) [b](/abs) [c](#top) [d](mailto:a@b) [[a<b]]")),
        []);
}

func testEachTargetOnce() {
    testing.assertEqual(targets(md("[[Home]] [[home]] [[Home#top]] [x](Home)")), ["Home"]);
}

func testResolveMarksMissingAndBadLinks() {
    def h as string init html(md("[[Home#install]] [[No such page]] [x](<a|b>)"), {"Home": true});
    testing.assertContains($h, 'href="/wiki/Home#install"');
    testing.assertContains($h, 'href="/wiki/No_such_page" class="' + MISSING_CLASS + '"');
    testing.assertContains($h, 'class="' + BAD_CLASS + '"');
}

func testResolveForAnExport() {
    def t as doctree.Node init resolve(md("[[Deck guide/Install]]"), {}, "../", ".html");
    testing.assertContains(doctree.renderHtml($t), 'href="../Deck_guide/Install.html"');
}

func testRelativeLinksResolveFromThePagesFolder() {
    testing.assertEqual(
        resolveName("Project1/Database/Index", "./Schema"),
        "Project1/Database/Schema");
    testing.assertEqual(resolveName("Project1/Database/Index", "../Overview"), "Project1/Overview");
    testing.assertEqual(resolveName("Project1/Database/Index", "../../Home"), "Home");
    testing.assertEqual(resolveName("Project1", "./Project1/Schema"), "Project1/Schema");
    testing.assertEqual(resolveName("Home", "../X"), "");
    testing.assertEqual(resolveName("A/B", "./"), "");
    testing.assertEqual(resolveName("A/B", "./C/./D"), "A/C/./D");
}

func testRelativeNames() {
    testing.assertEqual(relativeName("A/B", "A/C"), "./C");
    testing.assertEqual(relativeName("A/B/C", "A/D"), "../D");
    testing.assertEqual(relativeName("A/B/C", "A/B/D Two"), "./D_Two");
    testing.assertEqual(relativeName("Home", "Other"), "Other");
    testing.assertEqual(relativeName("A/B", "X/Y"), "X/Y");
    testing.assertEqual(relativeName("A", "A/x"), "A/x");
    for (def pair in [["A/B", "A/C"], ["A/B/C", "A/D"], ["P/Q/R/S", "P/T"]]) {
        testing.assertEqual(resolveName($pair[0], relativeName($pair[0], $pair[1])), $pair[1]);
    }
}

func testAbsoluteRewritesOnlyRelativeLinks() {
    def tree as doctree.Node init wikiLinks(markdown.parse(
        "[[./Schema]] [[../Overview|up]] [[Home]] [[../../../Nope]] [[./Café#x]]\n",
        markdown.ParseOptions{}));
    def abs as doctree.Node init absolute($tree, "Project1/Database/Index");
    testing.assertEqual(
        urls($abs),
        [
            "Project1/Database/Schema",
            "Project1/Overview",
            "Home",
            "../../../Nope",
            "Project1/Database/Caf%C3%A9#x"
        ]);
    testing.assertEqual(
        targets($abs),
        ["Project1/Database/Schema", "Project1/Overview", "Home", "Project1/Database/Café"]);
    testing.assertEqual(badTargets($abs), ["../../../Nope"]);
    # [[./Schema]] shows "Schema".
    testing.assertEqual(doctree.text($tree.children[0].children[0]), "Schema");
}
