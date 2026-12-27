# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1

/**
 * White-box tests for `cache.j`, against the database `LORE_TEST_DATABASE`
 * names (emptied first).
 * @module cache_test
 */
use testing;
use os;

func save(st as store.Store, name as string, base as int) as null {
    store.save(
        $st,
        store.Save{
            name: $name,
            format: "markdown",
            body: "x {$base}",
            title: $name,
            links: [],
            author: "a",
            via: "test",
            comment: "",
            baseRev: $base
        });
}

func testRenderedPagesAreKeyedByRevision() {
    def c as Cache init open();
    keep($c, "Home", 1, "<p>one</p>");
    testing.assertEqual(rendered($c, "Home", 1), "<p>one</p>");
    testing.assertEqual(rendered($c, "Home", 2), "");
}

func testFillAndPoll() {
    if (os.getEnv("LORE_TEST_DATABASE") == "") {
        return;
    }
    def st as store.Store init store.open(os.getEnv("LORE_TEST_DATABASE"));
    store.dropAll($st);
    store.migrate($st);
    save($st, "Home", 0);
    def c as Cache init open();
    fill($c, $st);
    testing.assertTrue(exists($c, "Home"));
    testing.assertFalse(exists($c, "Other"));
    testing.assertEqual(last($c), 1);
    keep($c, "Home", 1, "<p>old</p>");

    save($st, "Other", 0);
    save($st, "Home", 1);
    testing.assertEqual(poll($c, $st), 2);
    testing.assertEqual(last($c), 3);
    testing.assertEqual(names($c), ["Home", "Other"]);
    testing.assertEqual(existing($c, ["Home", "Nope", "Other"]), {"Home": true, "Other": true});
    # Every change retires every rendered page.
    testing.assertEqual(rendered($c, "Home", 1), "");
    testing.assertEqual(poll($c, $st), 0);
    store.close($st);
}

func saveText(
    st as store.Store,
    name as string,
    body as string,
    links as list of string,
    base as int) as null {
    store.save(
        $st,
        store.Save{
            name: $name,
            format: "markdown",
            body: $body,
            title: $name,
            links: $links,
            author: "a",
            via: "test",
            comment: "",
            baseRev: $base
        });
}

# Search and backlinks follow saves, deletes and moves.
func testSearchAndBacklinksFollowChanges() {
    if (os.getEnv("LORE_TEST_DATABASE") == "") {
        return;
    }
    def st as store.Store init store.open(os.getEnv("LORE_TEST_DATABASE"));
    store.dropAll($st);
    store.migrate($st);
    saveText($st, "Home", "Welcome to the zebra wiki.", ["Guide"], 0);
    def c as Cache init open();
    fill($c, $st);
    testing.assertEqual(backlinks($c, "Guide"), ["Home"]);
    testing.assertEqual(find($c, "zebra")[0].name, "Home");
    saveText($st, "Other", "Also the zebra, and [[Guide]].", ["Guide"], 0);
    saveText($st, "Home", "Welcome, no animals.", [], 1);
    poll($c, $st);
    testing.assertEqual(backlinks($c, "Guide"), ["Other"]);
    testing.assertEqual(len(find($c, "zebra")), 1);
    store.move($st, "Other", "Third", store.Act{author: "a", via: "test", comment: "", baseRev: 1});
    poll($c, $st);
    testing.assertEqual(backlinks($c, "Guide"), ["Third"]);
    testing.assertEqual(find($c, "zebra")[0].name, "Third");
    store.remove($st, "Third", store.Act{author: "a", via: "test", comment: "", baseRev: 2});
    poll($c, $st);
    testing.assertEqual(backlinks($c, "Guide"), []);
    testing.assertEqual(find($c, "zebra"), []);
    store.close($st);
}
