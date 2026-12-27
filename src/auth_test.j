# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

/**
 * White-box tests for `auth.j`.
 * @module auth_test
 */
use testing;

func testUserNames() {
    checkName("ann");
    checkName("a.b_c-1");
    testing.assertThrowsArgs("checkName", ["Ann"], "value");
    testing.assertThrowsArgs("checkName", [""], "value");
    testing.assertThrowsArgs("checkName", ["-ann"], "value");
    testing.assertThrowsArgs("checkName", ["a b"], "value");
}

# Length counts most: by default only the length is a rule.
func testPasswordRules() {
    def r as password.Schema init rules(12, []);
    testing.assertEqual(problems($r, "correct horse battery"), []);
    testing.assertEqual(len(problems($r, "short")), 1);
    testing.assertEqual(problems($r, " padded password "), ["starts or ends with a space"]);
    def strict as password.Schema init rules(8, ["upper", "digit"]);
    testing.assertEqual(len(problems($strict, "lowercase only")), 2);
    testing.assertEqual(problems($strict, "Upper and 1 digit"), []);
}

func testAGeneratedPasswordPassesStrictRules() {
    def pw as string init generate();
    testing.assertEqual(len($pw), 20);
    testing.assertEqual(problems(rules(20, ["lower", "upper", "digit", "symbol"]), $pw), []);
    testing.assertNotEqual(generate(), $pw);
}

func testHashes() {
    def h as string init hash("a long password");
    testing.assertTrue(strings.startsWith($h, HASH_PREFIX));
    testing.assertTrue(verify("a long password", $h));
    testing.assertFalse(verify("a wrong password", $h));
    testing.assertFalse(verify("anything", ""));
    testing.assertFalse(needsRehash($h));
    testing.assertTrue(needsRehash(crypto.hashPassword("bcrypt", encoding.encode("utf-8", "x"))));
}

# Signing in gives the session a new id and keeps its CSRF secret.
func testSessions() {
    def a as Auth init open("");
    testing.assertEqual(visit($a, "").id, "");
    testing.assertEqual(visit($a, "not-a-session").id, "");
    def v as Visit init begin($a);
    testing.assertEqual(visit($a, $v.id), $v);
    def s as Visit init signIn($a, $v, "ann");
    testing.assertNotEqual($s.id, $v.id);
    testing.assertEqual($s.csrf, $v.csrf);
    testing.assertEqual(visit($a, $s.id).user, "ann");
    testing.assertEqual(visit($a, $v.id).id, "");
    signOut($a, $s);
    testing.assertEqual(visit($a, $s.id).id, "");
}

func testTheLockOut() {
    def a as Auth init open("");
    testing.assertEqual(lockedFor($a, "ann", "192.0.2.1"), 0);
    for (def i in 0..LOCK_PER_USER) {
        failed($a, "ann", "192.0.2.1");
    }
    testing.assertTrue(lockedFor($a, "ann", "192.0.2.1") > 0);
    # Another user from the same address is not locked yet.
    testing.assertEqual(lockedFor($a, "bob", "192.0.2.1"), 0);
    for (def i in 0..LOCK_PER_ADDRESS) {
        failed($a, "user{$i}", "192.0.2.2");
    }
    testing.assertTrue(lockedFor($a, "carol", "192.0.2.2") > 0);
}

func testLimitsDefaultWhereZero() {
    def l as Limits init resolveLimits(Limits{apiWrites: 7});
    testing.assertEqual($l.apiWrites, 7);
    testing.assertEqual($l.apiReads, API_READS_PER_MINUTE);
    testing.assertEqual($l.signInsPerUser, LOCK_PER_USER);
    testing.assertThrowsArgs("resolveLimits", [Limits{searchesPerMinute: -1}], "config");
    # A lower sign-in limit locks sooner.
    def a as Auth init open("", Limits{signInsPerUser: 2});
    failed($a, "ann", "192.0.2.1");
    testing.assertEqual(lockedFor($a, "ann", "192.0.2.9"), 0);
    failed($a, "ann", "192.0.2.2");
    testing.assertTrue(lockedFor($a, "ann", "192.0.2.9") > 0);
}
