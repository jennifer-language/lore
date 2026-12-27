# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

/**
 * White-box tests for `dokuwiki.j`.
 * @module dokuwiki_test
 */
use testing;

func testNames() {
    testing.assertEqual(pageName("wiki:syntax_guide"), "wiki/syntax_guide");
    testing.assertEqual(pageName(":start"), "start");
    testing.assertEqual(target("page", ""), "./page");
    testing.assertEqual(target("wiki:syntax", ""), "wiki/syntax");
    testing.assertEqual(target(":start", ""), "start");
    testing.assertEqual(target(".:sibling", ""), "./sibling");
    testing.assertEqual(target("..:..:up", ""), "../../up");
}

func testInline() {
    testing.assertEqual(
        inline("**bold** //it// __un__ ''code //x//'' <del>gone</del>", ""),
        "**bold** *it* *un* `code //x//` ~~gone~~");
    testing.assertEqual(
        inline("see [[wiki:syntax|the syntax]] and [[other]]", ""),
        "see [[wiki/syntax|the syntax]] and [[./other]]");
    testing.assertEqual(
        inline("[[https://example.org|site]] and https://example.org/a//b", ""),
        "[site](https://example.org) and https://example.org/a//b");
    testing.assertEqual(
        inline('{{wiki:dokuwiki-128.png?200|The logo}}', ""),
        "![The logo](wiki/dokuwiki-128.png)");
    testing.assertEqual(inline('{{:manual.pdf|Manual}}', ""), "[Manual](manual.pdf)");
    testing.assertEqual(inline("a note((the note)) here", ""), "a note (the note) here");
    testing.assertEqual(inline("[[wp>Wiki]] and [[#top|up]]", ""), "Wiki and [up](#top)");
    testing.assertEqual(inline('a\\ b', ""), "a  \nb");
}

func testAPrefix() {
    testing.assertEqual(
        inline("[[wiki:syntax]] [[here]]", "Old/"),
        "[[Old/wiki/syntax]] [[./here]]");
}

func testAPage() {
    def text as string init "====== Title ======\n\nSome **text**.\n\n===== Part =====\n\n" +
        "  * one\n    * deeper\n  - first\n\n<code php>\necho 1;\n</code>\n\n" +
        "^ A ^ B ^\n| 1 | 2 |\n\n----\n\n> quoted\n\n  indented code\n";
    testing.assertEqual(
        toMarkdown($text, ""),
        "# Title\n\nSome **text**.\n\n## Part\n\n- one\n   - deeper\n1. first\n\n```php\necho 1;\n```\n\n" +
            "| A | B |\n| --- | --- |\n| 1 | 2 |\n\n---\n\n> quoted\n\n```\nindented code\n```\n");
}
