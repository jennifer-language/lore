# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1

/**
 * White-box tests for `metrics.j`: what needs no database (the end-to-end
 * test of `/metrics` is in `web_test.j`).
 * @module metrics_test
 */
use testing;

func testRoutes() {
    testing.assertEqual(route("/"), "page");
    testing.assertEqual(route("/wiki/Deck_guide/Setup"), "page");
    testing.assertEqual(route("/edit/Home"), "edit");
    testing.assertEqual(route("/recent.xml"), "feed");
    testing.assertEqual(route("/recent"), "history");
    testing.assertEqual(route("/api/v1/pages"), "api");
    testing.assertEqual(route("/book.pdf"), "document");
    testing.assertEqual(route("/nothing/here"), "other");
    for (def p in ["/", "/wiki/x", "/edit/x", "/x"]) {
        testing.assertTrue(lists.contains(ROUTES, route($p)));
    }
}

func testCountersKeepTheirLabels() {
    def s as Stats init open();
    count($s, "lore_x_total", {"b": "2", "a": "1"});
    count($s, "lore_x_total", {"a": "1", "b": "2"});
    count($s, "lore_x_total", {"a": "3"});
    def m as prometheus.Metric init counters($s, "lore_x_total", "x");
    testing.assertEqual(
        prometheus.render([$m]),
        "# HELP lore_x_total x\n# TYPE lore_x_total counter\n" +
            'lore_x_total{a="1",b="2"} 2.0' + "\n" + 'lore_x_total{a="3"} 1.0' + "\n");
}

func testOffCountsNothing() {
    def s as Stats;
    count($s, "lore_x_total", {});
    seen($s, "alice");
    testing.assertFalse($s.on);
}

func testActiveUsersAreKeysNotLabels() {
    def s as Stats init open();
    seen($s, "alice");
    seen($s, "alice");
    seen($s, "bob");
    seen($s, "");
    testing.assertEqual(len(kv.keys($s.kv, "u:")), 2);
}
