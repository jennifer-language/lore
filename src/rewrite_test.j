# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1

/**
 * White-box tests for `rewrite.j`.
 * @module rewrite_test
 */
use testing;

func renamer(from as string, target as string) as func(string) as string {
    return func(t as string) as string {
        if ($t == $from) {
            return $target;
        }
        return $t;
    };
}

func testMarkdownEveryForm() {
    def text as string init "See [[Old]], [[Old|the old one]] and [text](<Old>) or [x](Old).\n\n" +
        "`[[Old]]` in code stays.\n\n[ref]: Old\n\nAnd [[Other]].\n";
    def r as Rewritten init rewrite("markdown", $text, renamer("Old", "New_place"));
    testing.assertTrue($r.ok);
    testing.assertEqual(
        $r.text,
        "See [[New_place]], [[New_place|the old one]] and [text](<New_place>) or [x](New_place).\n\n" +
            "`[[Old]]` in code stays.\n\n[ref]: New_place\n\nAnd [[Other]].\n");
    testing.assertEqual($r.changed, 5);
}

func testABareTargetGainsAngles() {
    def r as Rewritten init rewrite("markdown", "[x](Old)\n", renamer("Old", "A (b)"));
    testing.assertTrue($r.ok);
    testing.assertEqual($r.text, "[x](<A (b)>)\n");
}

func testMystAndRst() {
    def m as Rewritten init rewrite(
        "myst",
        '{doc}`Old` and {doc}`text <Old>` and [x](<Old>).' + "\n",
        renamer("Old", "Dir/New"));
    testing.assertTrue($m.ok);
    testing.assertEqual(
        $m.text,
        '{doc}`Dir/New` and {doc}`text <Dir/New>` and [x](<Dir/New>).' + "\n");
    def r as Rewritten init rewrite(
        "rst",
        "Title\n=====\n\nBack `home <Old>`__ and ``code <Old>``.\n",
        renamer("Old", "../Up"));
    testing.assertTrue($r.ok);
    testing.assertEqual($r.text, "Title\n=====\n\nBack `home <../Up>`__ and ``code <Old>``.\n");
}

func testCodeIsLeftAlone() {
    def text as string init "[[Old]]\n\n```\n[[Old]]\n```\n\n    [[Old]]\n";
    def r as Rewritten init rewrite("markdown", $text, renamer("Old", "New"));
    testing.assertTrue($r.ok);
    testing.assertEqual($r.text, "[[New]]\n\n```\n[[Old]]\n```\n\n    [[Old]]\n");
}

func testNothingToDo() {
    def r as Rewritten init rewrite("markdown", "[[Keep]]\n", renamer("Old", "New"));
    testing.assertTrue($r.ok);
    testing.assertEqual($r.changed, 0);
}

# A link the patterns cannot reach safely (here inside an indented list
# continuation, masked as code) fails the read-back check: the text is kept.
func testWhenInDoubtNothingChanges() {
    def text as string init "- item\n\n    more [[Old]] here\n";
    def r as Rewritten init rewrite("markdown", $text, renamer("Old", "New"));
    testing.assertFalse($r.ok);
    testing.assertEqual($r.text, $text);
}
