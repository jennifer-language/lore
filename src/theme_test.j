# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1

/**
 * White-box tests for `theme.j`. The themes themselves are tested in
 * `@jennifer/themes`; what is lore's is the prefix, the modes, and that
 * `lore.css` reads only properties the deck writes.
 * @module theme_test
 */
use testing;
use strings;
use regex;
use os;
use lists;

# A renamed token fails here, not on the page.
func testLoreCssReadsOnlyPropertiesTheDeckWrites() {
    def css as string init fs.readString("static/lore.css");
    for (def name in names()) {
        def sheet as string init stylesheet(resolve($name));
        for (def m in regex.findAll('var\((--lore-[a-z0-9-]+)\)', $css)) {
            testing.assertContains($sheet, $m.groups[0] + ":");
        }
    }
}

func testEveryShippedThemeResolves() {
    for (def name in names()) {
        def sheet as string init stylesheet(resolve($name));
        testing.assertContains($sheet, "--lore-bg:");
        testing.assertContains($sheet, ':root[data-theme="dark"]');
        testing.assertContains($sheet, "prefers-color-scheme: dark");
    }
}

func testAnUnknownThemeIsRefused() {
    testing.assertThrowsArgs("resolve", ["nordik"], "theme");
}

func testTheFallbackShips() {
    testing.assertTrue(lists.contains(names(), FALLBACK));
}

func testRootMode() {
    testing.assertEqual(rootMode("auto"), "");
    testing.assertEqual(rootMode("dark"), "dark");
}

func testAThemeFileAddsItsFontsAndStylesheet() {
    def dir as string init fs.makeTempDir(os.tempDir(), "lore-theme-");
    fs.mkdirAll(path.join($dir, "fonts"));
    fs.writeString(path.join($dir, "fonts/house.woff2"), "x");
    fs.writeString(path.join($dir, "house.css"), '.house { }');
    fs.writeString(
        path.join($dir, "house.toml"),
        'extends = "nordic"' + "\n" + 'stylesheet = "house.css"' + "\n[[font]]\n" +
            'family = "House Sans"' + "\n" + 'file = "fonts/house.woff2"' + "\n");
    def l as themefile.Loaded init resolve(path.join($dir, "house.toml"));
    testing.assertEqual($l.files, ["fonts/house.woff2"]);
    def sheet as string init stylesheet($l);
    testing.assertContains($sheet, 'url("theme/fonts/house.woff2")');
    testing.assertTrue(strings.indexOf($sheet, "--lore-bg") < strings.indexOf($sheet, ".house"));
    fs.removeAll($dir);
}

func testPaperIsThePrintLayer() {
    def l as themefile.Loaded init resolve("nordic");
    testing.assertEqual(paper($l).layer, "print");
    testing.assertEqual(web($l).layer, "web");
}
