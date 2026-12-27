# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

/**
 * White-box tests for `importer.j`; the import itself runs against the
 * database `LORE_TEST_DATABASE` names (emptied first).
 * @module importer_test
 */
use testing;
use os;
use lists;

func testTheNameComesFromThePath() {
    def p as Imported init readPage("Deck_guide/Install.md", "# Install\n\nSee [[Home]].\n");
    testing.assertEqual($p.name, "Deck guide/Install");
    testing.assertEqual($p.format, "markdown");
    testing.assertEqual($p.title, "Install");
    testing.assertEqual($p.links, ["Home"]);
}

func testFrontMatterWins() {
    def p as Imported init readPage(
        "x.md",
        "---\npage: Deck guide/Install\nformat: myst\nrevision: 12\n---\n# Install\n");
    testing.assertEqual($p.name, "Deck guide/Install");
    testing.assertEqual($p.format, "myst");
    testing.assertEqual($p.body, "# Install\n");
}

func testRstFiles() {
    def p as Imported init readPage("Setup.rst", ":page: Deck guide/Setup\n\nSetup\n=====\n");
    testing.assertEqual($p.name, "Deck guide/Setup");
    testing.assertEqual($p.format, "rst");
    testing.assertEqual($p.title, "Setup");
}

func testAFormatThatDoesNotFitTheExtensionIsRefused() {
    testing.assertThrowsArgs("readPage", ["x.md", "---\nformat: rst\n---\nx\n"], "value");
    testing.assertThrowsArgs("readPage", ["x.md", "---\nformat: textile\n---\nx\n"], "value");
    testing.assertThrowsArgs("readPage", ["a|b.md", "x"], "name");
}

func testWhichFilesArePages() {
    testing.assertTrue(isPageFile("Home.md"));
    testing.assertTrue(isPageFile("a/b.rst"));
    testing.assertFalse(isPageFile("SUMMARY.md"));
    testing.assertFalse(isPageFile(".git/HEAD.md"));
    testing.assertFalse(isPageFile("notes.txt"));
}

func testImportAFolderTwice() {
    if (os.getEnv("LORE_TEST_DATABASE") == "") {
        return;
    }
    def st as store.Store init store.open(os.getEnv("LORE_TEST_DATABASE"));
    store.dropAll($st);
    store.migrate($st);
    def dir as string init fs.makeTempDir(os.tempDir(), "lore-import-");
    fs.mkdirAll(path.join($dir, "Deck_guide"));
    fs.writeString(path.join($dir, "Home.md"), "# Home\n\n[[Deck guide/Install]]\n");
    fs.writeString(path.join($dir, "Deck_guide/Install.md"), "# Install\n");
    fs.writeString(path.join($dir, "SUMMARY.md"), "- [Home](Home.md)\n");
    fs.writeString(path.join($dir, "bad|name.md"), "x");
    def rep as Report init importSource($st, $dir, "import");
    testing.assertEqual(lists.sort($rep.created), ["Deck guide/Install", "Home"]);
    testing.assertEqual(len($rep.failed), 1);
    testing.assertEqual(store.links($st), {"Home": ["Deck guide/Install"]});

    fs.writeString(path.join($dir, "Home.md"), "# Home\n\nChanged.\n");
    fs.remove(path.join($dir, "bad|name.md"));
    $rep = importSource($st, $dir, "import");
    testing.assertEqual($rep.created, []);
    testing.assertEqual($rep.updated, ["Home"]);
    testing.assertEqual($rep.unchanged, 1);
    testing.assertEqual(store.page($st, "Home").rev, 2);
    testing.assertEqual(store.revision($st, "Home", 2).via, "import");
    fs.removeAll($dir);
    store.close($st);
}
