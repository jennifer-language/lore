# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

/**
 * White-box tests for `api.j`; the routes end to end are in `web_test.j`.
 * The token parts against the database `LORE_TEST_DATABASE` names.
 * @module api_test
 */
use testing;
use os;

func testTokenHashes() {
    testing.assertEqual(len(tokenSha("lore_x")), 64);
    testing.assertNotEqual(tokenSha("lore_x"), tokenSha("lore_y"));
    def t as string init auth.newToken();
    testing.assertTrue(strings.startsWith($t, "lore_"));
    testing.assertTrue(len($t) > 40);
}

func ctx(st as store.Store) as Ctx {
    def c as Ctx;
    $c.st = $st;
    return $c;
}

func token(name as string, user as string, scope as string, expires as string) as store.Token {
    return store.Token{
        name: $name,
        user: $user,
        scope: $scope,
        prefix: "",
        createdAt: "",
        expiresAt: $expires,
        lastUsedAt: ""
    };
}

func testTokensAndCallers() {
    if (os.getEnv("LORE_TEST_DATABASE") == "") {
        return;
    }
    def st as store.Store init store.open(os.getEnv("LORE_TEST_DATABASE"));
    store.dropAll($st);
    store.migrate($st);
    store.addUser(
        $st,
        store.User{name: "ann", passwordHash: "", mustChange: false, email: "", lastSeenAt: ""});
    store.addMember($st, "editors", "ann");
    testing.assertThrowsArgs("makeToken", [$st, token("Bad Name", "ann", "edit", "")], "value");
    testing.assertThrowsArgs("makeToken", [$st, token("t", "ann", "write", "")], "value");
    testing.assertThrowsArgs("makeToken", [$st, token("t", "nobody", "edit", "")], "notfound");
    def t as string init makeToken($st, token("bot", "ann", "edit", ""));
    testing.assertThrowsArgs("makeToken", [$st, token("bot", "ann", "edit", "")], "conflict");
    def k as Caller init caller(ctx($st), $t);
    testing.assertTrue($k.ok);
    testing.assertEqual($k.who.user, "ann");
    # The personal group comes with every user: their User/ann space.
    testing.assertEqual($k.who.groups, ["editors", "~ann"]);
    testing.assertEqual($k.who.scope, "edit");
    testing.assertEqual($k.who.via, "token bot");
    testing.assertFalse(caller(ctx($st), "lore_nothing").ok);
    testing.assertFalse(caller(ctx($st), "").ok);
    # An expired token is no token.
    def old as string init makeToken($st, token("old", "ann", "edit", "2020-01-01T00:00:00Z"));
    testing.assertFalse(caller(ctx($st), $old).ok);
    store.close($st);
}
