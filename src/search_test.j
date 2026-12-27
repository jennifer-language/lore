# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

/**
 * White-box tests for `search.j`.
 * @module search_test
 */
use testing;
import "./markup.j" as markup;

func testTerms() {
    testing.assertEqual(terms("Café au lait, 2 times!"), ["cafe", "au", "lait", "2", "times"]);
    testing.assertEqual(terms("Straße"), ["strasse"]);
    testing.assertEqual(terms("-- ..."), []);
}

func testPlainTextKeepsBlocksApart() {
    def tree as doctree.Node init markup.parse(
        "markdown",
        "# Title\n\nOne *two*.\n\n- three\n- four\n\n```\ncode here\n```\n");
    testing.assertEqual(plainText($tree), "Title One two . three four code here");
}

func index() as kv.Store {
    def s as kv.Store init kv.open();
    put($s, "Home", "Welcome", "The front page of the deck wiki, about decks and guides.");
    put($s, "Deck guide", "Deck guide", "How to write a deck. A deck has a manifest.");
    put($s, "Other", "Other", "Nothing about the topic here, only a guide or two.");
    return $s;
}

func names(hits as list of Hit) as list of string {
    def out as list of string;
    for (def h in $hits) {
        $out[] = $h.name;
    }
    return $out;
}

# Title (and name) hits first, then the count, then the name.
func testRanking() {
    def s as kv.Store init index();
    testing.assertEqual(names(find($s, "deck")), ["Deck guide", "Home"]);
    testing.assertEqual(names(find($s, "guide")), ["Deck guide", "Other"]);
    testing.assertEqual(names(find($s, "DECK Manifest")), ["Deck guide"]);
    testing.assertEqual(find($s, "nowhere"), []);
    testing.assertEqual(find($s, "  "), []);
    # The title and the name count too.
    testing.assertEqual(find($s, "deck")[0].score, 4);
}

func testReindexAndDrop() {
    def s as kv.Store init index();
    put($s, "Other", "Other", "Now about a deck? Yes: about a deck.");
    testing.assertEqual(names(find($s, "deck")), ["Deck guide", "Other", "Home"]);
    testing.assertEqual(find($s, "topic"), []);
    drop($s, "Deck guide");
    testing.assertEqual(names(find($s, "manifest")), []);
    testing.assertFalse(kv.has($s, "t:Deck guide"));
    drop($s, "Other");
    drop($s, "Home");
    testing.assertEqual(kv.keys($s, ""), []);
}

func testSnippet() {
    def text as string init "Lorem ipsum dolor sit amet, consectetur adipiscing elit, " +
        "sed do eiusmod " +
        "tempor incididunt ut labore et dolore magna aliqua. Ut enim ad minim veniam, quis " +
        "nostrud exercitation ullamco laboris nisi ut aliquip ex ea commodo consequat.";
    testing.assertEqual(snippet("short text", ["text"]), "short text");
    def s as string init snippet($text, ["exercitation"]);
    testing.assertTrue(strings.startsWith($s, "..."));
    testing.assertContains($s, "exercitation");
    testing.assertTrue(len($s) <= SNIPPET + 6);
    testing.assertTrue(strings.startsWith(snippet($text, ["lorem"]), "Lorem ipsum"));
}
