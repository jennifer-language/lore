# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

/**
 * White-box tests for `files.j`.
 * @module files_test
 */
use testing;
use encoding;

func png() as bytes {
    return images.encode("png", images.create(3, 2));
}

func testTypesAndTheirServing() {
    testing.assertEqual(typeOf("Project1/schema.PNG"), "image/png");
    testing.assertEqual(typeOf("Handbook/Report.pdf"), "application/pdf");
    testing.assertEqual(typeOf("Notes/x.unknownext"), "application/octet-stream");
    testing.assertTrue(inline("image/png"));
    testing.assertFalse(inline("text/html; charset=utf-8"));
    testing.assertFalse(inline("image/svg+xml"));
    testing.assertFalse(isImage("image/svg+xml"));
    testing.assertTrue(looksLikeFile("A/b.txt"));
    testing.assertFalse(looksLikeFile("A/Schema"));
    testing.assertFalse(looksLikeFile("A/v1."));
}

func testAnImageMustBeWhatItsNameSays() {
    def c as Checked init check("x.png", png(), 1000000, true);
    testing.assertEqual($c.width, 3);
    testing.assertEqual($c.height, 2);
    testing.assertEqual(images.info($c.data).format, "png");
    testing.assertThrowsArgs("check", ["x.jpg", png(), 1000000, true], "value");
    testing.assertThrowsArgs(
        "check",
        ["x.png", encoding.encode("utf-8", "not a png"), 1000000, true],
        "value");
    testing.assertThrowsArgs("check", ["x.png", png(), 10, true], "value");
    testing.assertThrowsArgs("check", ["noextension", png(), 1000000, true], "value");
    def text as Checked init check("notes.txt", encoding.encode("utf-8", "hello"), 1000, true);
    testing.assertEqual($text.contentType, "text/plain; charset=utf-8");
    testing.assertEqual($text.width, 0);
}

func testMetadataIsDropped() {
    def jpeg as bytes init images.encode("jpeg", images.create(4, 4));
    def kept as Checked init check("p.jpg", $jpeg, 1000000, false);
    testing.assertEqual($kept.data, $jpeg);
    def stripped as Checked init check("p.jpg", $jpeg, 1000000, true);
    testing.assertEqual(images.info($stripped.data).width, 4);
}
