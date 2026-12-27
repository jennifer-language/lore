# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

/**
 * White-box tests for `names.j`.
 * @module names_test
 */
use testing;

func refused(raw as string) as null {
    testing.assertThrowsArgs("normalize", [$raw], "name");
}

func testUnderscoreIsASpace() {
    testing.assertEqual(normalize("Deck_guide"), "Deck guide");
    testing.assertEqual(normalize("deck guide"), "Deck guide");
    testing.assertEqual(normalize("  Deck   guide "), "Deck guide");
    testing.assertEqual(normalize("Deck__guide"), "Deck guide");
}

func testSegmentsAreTrimmedAndOnlyTheFirstLetterRaised() {
    testing.assertEqual(normalize("deck guide / install"), "Deck guide/install");
    testing.assertEqual(normalize("Deck_guide/Install"), "Deck guide/Install");
    testing.assertEqual(normalize("éclair"), "Éclair");
    testing.assertEqual(normalize("iOS tips"), "IOS tips");
}

func testRefusedNames() {
    for (def raw in [
        "",
        " ",
        "/Home",
        "Home/",
        "a//b",
        "..",
        "a/../b",
        ".hidden",
        "a/.git",
        "back\\slash",
        "a#b",
        "[x]",
        "a|b",
        "<a>",
        '{doc}',
        "what?",
        "tab\there"
    ]) {
        refused($raw);
    }
}

func testTheLengthIsCountedInBytes() {
    testing.assertEqual(len(normalize(strings.replicate("a", MAX_BYTES))), MAX_BYTES);
    refused(strings.replicate("a", MAX_BYTES + 1));
    # 100 two-byte letters are 200 bytes; one more is over.
    testing.assertTrue(isValid(strings.replicate("é", 100)));
    testing.assertFalse(isValid(strings.replicate("é", 101)));
}

func testKeyFoldsCaseAndDiacritics() {
    testing.assertEqual(key("Foo"), key("FOO"));
    testing.assertEqual(key("Café"), key("Cafe"));
    testing.assertTrue(key("Foo") != key("Bar"));
}

func testSlugAndUrlPath() {
    testing.assertEqual(slug("Deck guide/Install"), "Deck_guide/Install");
    testing.assertEqual(urlPath("Deck guide/Café"), "Deck_guide/Caf%C3%A9");
}

func testFromPathMapsBackToExactlyOneName() {
    testing.assertEqual(fromPath("Deck_guide/Install.md"), "Deck guide/Install");
    testing.assertEqual(fromPath("Home.rst"), "Home");
    testing.assertEqual(fromPath("v1.2_notes.md"), "V1.2 notes");
    for (def name in ["Home", "Deck guide/Install", "A b/C d/E"]) {
        testing.assertEqual(fromPath(slug($name) + ".md"), $name);
    }
}

func testPageUrls() {
    for (def url in ["Home", "Deck guide/Install", "Home#install", "Deck_guide", "a%20b"]) {
        testing.assertTrue(isPageUrl($url));
    }
    for (def url in [
        "",
        "http://a.b",
        "mailto:x@y",
        "/abs",
        "#top",
        "?q=1",
        "javascript:alert(1)"
    ]) {
        testing.assertFalse(isPageUrl($url));
    }
}

func testTargetSplitsTheFragmentAndDecodes() {
    testing.assertEqual(target("Home#install"), Target{name: "Home", fragment: "install"});
    testing.assertEqual(target("Deck%20guide"), Target{name: "Deck guide", fragment: ""});
    testing.assertEqual(target("100%"), Target{name: "100%", fragment: ""});
}

# NFC: a composed é and e + a combining acute are one name.
func testNamesAreNfc() {
    def composed as string init "Caf\u00e9";
    def decomposed as string init "Cafe\u0301";
    testing.assertEqual(normalize($decomposed), $composed);
    testing.assertEqual(key($decomposed), key($composed));
    testing.assertEqual(normalize("deck guide/" + $decomposed), "Deck guide/" + $composed);
}
