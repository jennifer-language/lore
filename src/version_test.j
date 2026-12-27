# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1

/**
 * White-box tests for `version.j`.
 * @module version_test
 */
use testing;
use fs;
use regex;

func testTheNumberIsPlainSemver() {
    testing.assertTrue(regex.matches(
        '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$',
        NUMBER));
}

func testTheLineNamesTheProgram() {
    testing.assertEqual(line(), "lore " + NUMBER);
}

# The manifest names the same version; CI checks the PKGBUILD as well.
func testTheManifestAgrees() {
    def manifest as string init fs.readString("deck.toml");
    testing.assertContains($manifest, "version = \"" + NUMBER + "\"");
}
