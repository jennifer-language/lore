# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1

/**
 * White-box tests for `sso.j`.
 * @module sso_test
 */
use testing;
use maps;

def const HEADERS as list of string init [
    "Remote-User",
    "Remote-Groups",
    "Remote-Email",
    "Remote-Name"
];

func headers(m as map of string to string) as func(string) as string {
    return func(name as string) as string {
        if (maps.has($m, $name)) {
            return $m[$name];
        }
        return "";
    };
}

func testSettings() {
    def s as Settings init settings(["10.0.0.0/8", "192.0.2.7", "::1", "unix:"], HEADERS, "");
    testing.assertEqual(len($s.nets), 3);
    testing.assertTrue($s.unix);
    testing.assertThrowsArgs("settings", [[], HEADERS, ""], "config");
    testing.assertThrowsArgs("settings", [["proxy.example"], HEADERS, ""], "config");
}

func testFromProxy() {
    def s as Settings init settings(["10.0.0.0/8", "192.0.2.7"], HEADERS, "");
    testing.assertTrue(fromProxy($s, "10.1.2.3"));
    testing.assertTrue(fromProxy($s, "192.0.2.7"));
    testing.assertTrue(fromProxy($s, "::ffff:10.0.0.1"));
    testing.assertFalse(fromProxy($s, "192.0.2.8"));
    # A Unix socket's peer only when unix: is listed.
    testing.assertFalse(fromProxy($s, "@"));
    testing.assertTrue(fromProxy(settings(["unix:"], HEADERS, ""), "@"));
}

func testGroups() {
    testing.assertEqual(groups(" editors, admins,editors,,bad group"), ["admins", "editors"]);
    testing.assertEqual(groups(""), []);
}

func testIdentity() {
    def s as Settings init settings(["10.0.0.0/8"], HEADERS, "");
    def id as Identity init identity(
        $s,
        "10.0.0.5",
        headers({
            "Remote-User": "ann",
            "Remote-Groups": "editors",
            "Remote-Email": "ann@example.org"
        }));
    testing.assertEqual($id.user, "ann");
    testing.assertEqual($id.groups, ["editors"]);
    testing.assertEqual($id.email, "ann@example.org");
    testing.assertEqual($id.refused, "");
    # From the proxy without a user: anonymous.
    testing.assertEqual(identity($s, "10.0.0.5", headers({})).user, "");
    # The headers from anywhere else are refused, not ignored.
    def spoofed as Identity init identity($s, "192.0.2.9", headers({"Remote-User": "admin"}));
    testing.assertEqual($spoofed.user, "");
    testing.assertContains($spoofed.refused, "not one of sso.trusted_proxies");
    testing.assertEqual(identity($s, "192.0.2.9", headers({})).refused, "");
    testing.assertContains(
        identity($s, "10.0.0.5", headers({"Remote-User": "a b"})).refused,
        "cannot take");
}
