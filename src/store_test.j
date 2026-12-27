# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1

/**
 * White-box tests for `store.j`, against a real database: the one
 * `LORE_TEST_DATABASE` names, which they empty first. Without it they test
 * only what needs no database (CI always sets it, with a PostgreSQL service
 * container; locally `compose.yaml` starts one).
 * @module store_test
 */
use testing;
use os;
use task;

func db() as Store {
    def st as Store init open(os.getEnv("LORE_TEST_DATABASE"));
    dropAll($st);
    migrate($st);
    return $st;
}

func haveDb() as bool {
    return os.getEnv("LORE_TEST_DATABASE") != "";
}

func sv(name as string, body as string, base as int) as Save {
    return Save{
        name: $name,
        format: "markdown",
        body: $body,
        title: $name,
        links: [],
        author: "alice",
        via: "test",
        comment: "",
        baseRev: $base
    };
}

func testMigrationsRenderForPostgres() {
    def ms as list of sqlmigrate.Migration init migrations(orm.Dialect.Postgres);
    testing.assertEqual($ms[0].version, "0001");
    testing.assertContains(strings.join($ms[0].up, "\n"), "CREATE TABLE \"users\"");
    testing.assertContains(strings.join($ms[0].up, "\n"), "COLLATE \"C\"");
    testing.assertEqual(len($ms), 1);
}

func testOpenRefusesWhatIsNoDatabase() {
    testing.assertThrowsArgs("open", [""], "config");
    testing.assertThrowsArgs("open", ["mysql://x"], "config");
    testing.assertThrowsArgs("open", ["sqlite:wiki.db"], "config");
}

func testMysqlUrls() {
    def rc as string init "?transaction_isolation=%27READ-COMMITTED%27&clientFoundRows=true";
    testing.assertEqual(
        mysqlDsn("mysql://lore:s%40cret@db.example:3307/lore"),
        "lore:s@cret@tcp(db.example:3307)/lore" + $rc);
    testing.assertEqual(
        mysqlDsn("mariadb://lore@127.0.0.1/wiki"),
        "lore@tcp(127.0.0.1:3306)/wiki" + $rc);
    testing.assertEqual(
        mysqlDsn("mysql://lore:pw@/lore?socket=/run/mysqld/mysqld.sock"),
        "lore:pw@unix(/run/mysqld/mysqld.sock)/lore" + $rc);
    testing.assertThrowsArgs("mysqlDsn", ["mysql://lore@host/"], "config");
}

func testNowIsSecondsInUtc() {
    testing.assertTrue(regex.matches(
        '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$',
        now()));
}

func testMigrateTwiceAppliesOnce() {
    if (not haveDb()) {
        return;
    }
    def st as Store init db();
    testing.assertEqual(migrate($st), 0);
    testing.assertEqual(status($st).pending, []);
    testing.assertEqual(status($st).unknown, []);
}

func testCreateReadAndUpdateAPage() {
    if (not haveDb()) {
        return;
    }
    def st as Store init db();
    def first as Save init sv("Home", "# Home\n", 0);
    $first.links = ["Deck guide", "Deck guide", "Missing"];
    def a as Saved init save($st, $first);
    testing.assertEqual($a.rev, 1);
    testing.assertEqual($a.changeId, 1);
    def p as Page init page($st, "Home");
    testing.assertEqual($p.rev, 1);
    testing.assertFalse($p.deleted);
    testing.assertEqual($p.redirectTo, "");
    def r as Revision init revision($st, "Home", 1);
    testing.assertEqual($r.body, "# Home\n");
    testing.assertEqual($r.author, "alice");
    testing.assertEqual(len($r.sha256), 64);
    testing.assertEqual(links($st), {"Home": ["Deck guide", "Missing"]});

    def b as Saved init save($st, sv("Home", "# Home\n\nMore.\n", 1));
    testing.assertEqual($b.rev, 2);
    testing.assertEqual($b.changeId, 2);
    testing.assertEqual(page($st, "Home").rev, 2);
    testing.assertEqual(revision($st, "Home", 1).body, "# Home\n");
    # The new revision's links replace the old ones.
    testing.assertEqual(links($st), {});
    testing.assertEqual(lastChange($st), 2);
    testing.assertEqual(len(changesSince($st, 0, 100)), 2);
    testing.assertEqual(changesSince($st, 1, 100), [Change{id: 2, page: "Home", rev: 2}]);
    testing.assertTrue(hasPage($st, "Home"));
    testing.assertFalse(hasPage($st, "Nope"));
    close($st);
}

func testAStaleBaseIsAConflict() {
    if (not haveDb()) {
        return;
    }
    def st as Store init db();
    save($st, sv("Home", "one", 0));
    save($st, sv("Home", "two", 1));
    try {
        save($st, sv("Home", "three", 1));
        testing.assertTrue(false);
    } catch (e) {
        testing.assertEqual($e.kind, "conflict");
    }
    testing.assertEqual(page($st, "Home").rev, 2);
    testing.assertEqual(lastChange($st), 2);
    close($st);
}

func testANameKeyIsTakenOnce() {
    if (not haveDb()) {
        return;
    }
    def st as Store init db();
    save($st, sv("Café", "x", 0));
    try {
        save($st, sv("CAFE", "y", 0));
        testing.assertTrue(false);
    } catch (e) {
        testing.assertEqual($e.kind, "conflict");
    }
    testing.assertEqual(len(pages($st)), 1);
    close($st);
}

func testMissingThingsAreNotFound() {
    if (not haveDb()) {
        return;
    }
    def st as Store init db();
    testing.assertThrowsArgs("page", [$st, "Nope"], "notfound");
    testing.assertThrowsArgs("revision", [$st, "Nope", 1], "notfound");
    close($st);
}

# Saves from several tasks at once each get their own change id, and the ids
# leave no gap.
func testConcurrentSavesTakeDistinctChangeIds() {
    if (not haveDb()) {
        return;
    }
    def st as Store init db();
    def dsn as string init os.getEnv("LORE_TEST_DATABASE");
    def tasks as list of task of int;
    for (def i in 0..8) {
        $tasks[] = spawn {
            def mine as Store init open($dsn);
            def got as int init save($mine, sv("Page {$i}", "x", 0)).changeId;
            close($mine);
            return $got;
        };
    }
    def ids as list of int init lists.sort(task.waitAll($tasks));
    testing.assertEqual($ids, 1..9);
    close($st);
}

func aUser(name as string) as User {
    return User{name: $name, passwordHash: "h1", mustChange: true, email: "", lastSeenAt: ""};
}

func testUsers() {
    if (not haveDb()) {
        return;
    }
    def st as Store init db();
    addUser($st, aUser("bob"));
    addUser($st, aUser("ann"));
    testing.assertThrowsArgs("addUser", [$st, aUser("bob")], "conflict");
    testing.assertEqual(len(users($st)), 2);
    testing.assertEqual(users($st)[0].name, "ann");
    def b as User init user($st, "bob");
    testing.assertEqual($b.passwordHash, "h1");
    testing.assertTrue($b.mustChange);
    testing.assertEqual($b.lastSeenAt, "");
    setPassword($st, "bob", "h2", false);
    signedIn($st, "bob");
    $b = user($st, "bob");
    testing.assertEqual($b.passwordHash, "h2");
    testing.assertFalse($b.mustChange);
    testing.assertNotEqual($b.lastSeenAt, "");
    removeUser($st, "bob");
    testing.assertFalse(hasUser($st, "bob"));
    testing.assertThrowsArgs("removeUser", [$st, "bob"], "notfound");
    testing.assertThrowsArgs("setPassword", [$st, "bob", "h", false], "notfound");
    testing.assertThrowsArgs("user", [$st, "bob"], "notfound");
    close($st);
}

func testHistoryIsNewestFirst() {
    if (not haveDb()) {
        return;
    }
    def st as Store init db();
    save($st, sv("Page", "one", 0));
    def two as Save init sv("Page", "two two", 1);
    $two.comment = "longer";
    save($st, $two);
    def h as list of HistoryLine init history($st, "Page");
    testing.assertEqual(len($h), 2);
    testing.assertEqual($h[0].rev, 2);
    testing.assertEqual($h[0].size, 7);
    testing.assertEqual($h[0].comment, "longer");
    testing.assertEqual($h[1].rev, 1);
    testing.assertEqual($h[1].author, "alice");
    testing.assertEqual(history($st, "Nothing"), []);
    close($st);
}

func act(base as int) as Act {
    return Act{author: "bob", via: "test", comment: "", baseRev: $base};
}

func testDeleteAndBringBack() {
    if (not haveDb()) {
        return;
    }
    def st as Store init db();
    def one as Save init sv("Page", "text", 0);
    $one.links = ["Other"];
    save($st, $one);
    testing.assertThrowsArgs("remove", [$st, "Page", act(0)], "conflict");
    testing.assertEqual(remove($st, "Page", act(1)).rev, 2);
    testing.assertTrue(page($st, "Page").deleted);
    testing.assertEqual(revision($st, "Page", 2).body, "");
    testing.assertEqual(revision($st, "Page", 2).comment, "deleted");
    testing.assertEqual(linkingTo($st, "Other"), []);
    testing.assertThrowsArgs("remove", [$st, "Page", act(2)], "notfound");
    save($st, sv("Page", "back", 2));
    testing.assertFalse(page($st, "Page").deleted);
    close($st);
}

func testMoveLeavesARedirect() {
    if (not haveDb()) {
        return;
    }
    def st as Store init db();
    save($st, sv("Old", "one", 0));
    def two as Save init sv("Old", "two", 1);
    $two.links = ["Elsewhere"];
    save($st, $two);
    def m as Saved init move($st, "Old", "New", act(2));
    testing.assertEqual($m.rev, 3);
    def p as Page init page($st, "New");
    testing.assertEqual($p.rev, 3);
    testing.assertEqual(revision($st, "New", 1).body, "one");
    testing.assertEqual(revision($st, "New", 3).body, "two");
    testing.assertEqual(revision($st, "New", 3).comment, "moved from Old");
    testing.assertEqual(linkingTo($st, "Elsewhere"), ["New"]);
    def old as Page init page($st, "Old");
    testing.assertEqual($old.redirectTo, "New");
    testing.assertEqual($old.rev, 1);
    testing.assertEqual(byKey($st, "old"), "Old");
    # Every change now names the page as it is called.
    def names as list of string;
    for (def c in changesSince($st, 0, 100)) {
        $names[] = $c.page;
    }
    testing.assertEqual($names, ["New", "New", "New", "Old"]);
    # A redirect is not moved, and gives way to a move onto its name.
    testing.assertThrowsArgs("move", [$st, "Old", "Third", act(1)], "value");
    move($st, "New", "Old", act(3));
    testing.assertEqual(page($st, "Old").redirectTo, "");
    testing.assertEqual(page($st, "Old").rev, 4);
    testing.assertEqual(page($st, "New").redirectTo, "Old");
    close($st);
}

func testAMoveOntoAPageIsAConflict() {
    if (not haveDb()) {
        return;
    }
    def st as Store init db();
    save($st, sv("One", "1", 0));
    save($st, sv("Two", "2", 0));
    testing.assertThrowsArgs("move", [$st, "One", "two", act(1)], "conflict");
    testing.assertThrowsArgs("move", [$st, "One", "Three", act(5)], "conflict");
    testing.assertThrowsArgs("move", [$st, "One", "One", act(1)], "value");
    # Only the case differs: no redirect; the old name finds it by its key.
    move($st, "One", "ONE", act(1));
    testing.assertFalse(hasPage($st, "One"));
    testing.assertEqual(byKey($st, "One"), "ONE");
    close($st);
}

func testRecentChanges() {
    if (not haveDb()) {
        return;
    }
    def st as Store init db();
    save($st, sv("A", "a", 0));
    save($st, sv("B", "bb", 0));
    move($st, "A", "C", act(1));
    def r as list of Recent init recent($st, 10);
    testing.assertEqual(len($r), 4);
    testing.assertEqual($r[0].page, "A");
    testing.assertEqual($r[0].comment, "moved to C");
    testing.assertEqual($r[1].page, "C");
    testing.assertEqual($r[3].page, "C");
    testing.assertEqual($r[2].size, 2);
    testing.assertEqual(len(recent($st, 2)), 2);
    close($st);
}

func testPresence() {
    if (not haveDb()) {
        return;
    }
    def st as Store init db();
    editing($st, "Page", "ann", 60);
    editing($st, "Page", "bob", 60);
    editing($st, "Page", "ann", 60);
    def e as list of Editor init editors($st, "Page");
    testing.assertEqual(len($e), 2);
    testing.assertEqual($e[0].user, "ann");
    leftEditing($st, "Page", "ann");
    testing.assertEqual(len(editors($st, "Page")), 1);
    editing($st, "Other", "ann", -5);
    testing.assertEqual(editors($st, "Other"), []);
    close($st);
}

# A new database: the preset groups and their grants, and names that differ
# only in case or accents are two names on every server (exact columns, on a
# MySQL or MariaDB database of the server's case-insensitive default too).
func testFirstMigrationAndExactNames() {
    if (not haveDb()) {
        return;
    }
    def st as Store init open(os.getEnv("LORE_TEST_DATABASE"));
    dropAll($st);
    testing.assertEqual(migrate($st), 1);
    testing.assertEqual(migrate($st), 0);
    testing.assertEqual(len(rules($st).grants), 2);
    testing.assertEqual(len(groups($st)), 2);
    for (def n in ["Ada", "ada", "Zoe", "zoe"]) {
        addUser(
            $st,
            User{name: $n, passwordHash: "x", mustChange: false, email: "", lastSeenAt: ""});
    }
    testing.assertEqual(user($st, "ada").name, "ada");
    testing.assertEqual(user($st, "Ada").name, "Ada");
    addGroup($st, "Crew", "");
    addGroup($st, "crew", "");
    addMember($st, "crew", "ada");
    testing.assertEqual(userGroups($st, "Ada"), []);
    if ($st.dialect == orm.Dialect.Mysql) {
        def rows as sql.Rows init sql.query(
            $st.conn,
            "SELECT CONCAT(TABLE_NAME, '.', COLUMN_NAME, ' ', COLLATION_NAME) AS c " +
                "FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND " +
                "COLLATION_NAME IS NOT NULL AND COLLATION_NAME <> 'utf8mb4_0900_bin' AND " +
                "TABLE_NAME <> 'schema_migrations'");
        def loose as list of string;
        while (sql.next($rows)) {
            $loose[] = sql.asString($rows, "c");
        }
        testing.assertEqual($loose, []);
    }
    close($st);
}

func testGroupsAndMembers() {
    if (not haveDb()) {
        return;
    }
    def st as Store init db();
    testing.assertEqual(len(groups($st)), 2);
    addUser($st, aUser("ann"));
    addUser($st, aUser("bob"));
    addGroup($st, "handbook-team", "the handbook");
    testing.assertThrowsArgs("addGroup", [$st, "handbook-team", ""], "conflict");
    addMember($st, "handbook-team", "ann");
    addMember($st, "handbook-team", "ann");
    addMember($st, "admins", "bob");
    testing.assertThrowsArgs("addMember", [$st, "nogroup", "ann"], "notfound");
    testing.assertThrowsArgs("addMember", [$st, "admins", "nobody"], "notfound");
    testing.assertEqual(userGroups($st, "ann"), ["handbook-team"]);
    def g as list of Group init groups($st);
    testing.assertEqual($g[2].name, "handbook-team");
    testing.assertEqual($g[2].members, ["ann"]);
    # The last admin stays.
    testing.assertThrowsArgs("removeMember", [$st, "admins", "bob"], "value");
    testing.assertThrowsArgs("removeUser", [$st, "bob"], "value");
    testing.assertTrue(hasUser($st, "bob"));
    removeMember($st, "handbook-team", "ann");
    testing.assertThrowsArgs("removeMember", [$st, "handbook-team", "ann"], "notfound");
    testing.assertThrowsArgs("removeGroup", [$st, "admins"], "value");
    removeGroup($st, "handbook-team");
    testing.assertFalse(hasGroup($st, "handbook-team"));
    close($st);
}

func testGrantsAndPolicies() {
    if (not haveDb()) {
        return;
    }
    def st as Store init db();
    addGroup($st, "team", "");
    grant($st, "team", "Handbook/", ["edit", "review"]);
    grant($st, "team", "handbook/", ["edit"]);
    testing.assertThrowsArgs("grant", [$st, "team", "Handbook/", ["admin"]], "value");
    testing.assertThrowsArgs("grant", [$st, "nogroup", "", ["edit"]], "notfound");
    def r as perm.Rules init rules($st);
    testing.assertEqual(len($r.grants), 3);
    testing.assertEqual($r.grants[2].perms, ["edit"]);
    testing.assertEqual(perm.perms($r, ["team"], "Handbook/X"), ["propose", "edit"]);
    revoke($st, "team", "Handbook/");
    testing.assertThrowsArgs("revoke", [$st, "team", "Handbook/"], "notfound");
    testing.assertThrowsArgs("revoke", [$st, "admins", ""], "value");
    setPolicy($st, "Handbook/", "required");
    setPolicy($st, "Handbook/Drafts/", "optional");
    testing.assertEqual(perm.review(rules($st), "handbook/x"), "required");
    testing.assertEqual(len(policies($st)), 2);
    setPolicy($st, "Handbook/", "inherit");
    testing.assertEqual(perm.review(rules($st), "handbook/x"), "optional");
    testing.assertThrowsArgs("setPolicy", [$st, "", "sometimes"], "value");
    close($st);
}

func testPurgeBlanksAnOldRevision() {
    if (not haveDb()) {
        return;
    }
    def st as Store init db();
    save($st, sv("Home", "the password is hunter2\n", 0));
    save($st, sv("Home", "no password here\n", 1));
    testing.assertThrowsArgs("purge", [$st, "Home", 1, "admin", ""], "value");
    testing.assertThrowsArgs("purge", [$st, "Home", 2, "admin", "current"], "value");
    testing.assertThrowsArgs("purge", [$st, "Home", 7, "admin", "none"], "notfound");
    published($st, "site", lastChange($st));
    testing.assertEqual(lastPublished($st, "site"), 2);
    purge($st, "Home", 1, "admin", "a pasted password");
    testing.assertEqual(lastPublished($st, "site"), 0);
    def r as Revision init revision($st, "Home", 1);
    testing.assertTrue($r.purged);
    testing.assertEqual($r.body, "");
    testing.assertEqual(badChecksums($st), []);
    testing.assertTrue(history($st, "Home")[1].purged);
    testing.assertFalse(history($st, "Home")[0].purged);
    testing.assertThrowsArgs("purge", [$st, "Home", 1, "admin", "again"], "value");
    def a as list of Audit init audit($st);
    testing.assertEqual(len($a), 1);
    testing.assertEqual($a[0].action, "purge");
    testing.assertEqual($a[0].user, "alice");
    testing.assertEqual($a[0].by, "admin");
    testing.assertEqual($a[0].reason, "a pasted password");
    close($st);
}

func testAnonymizeReplacesTheName() {
    if (not haveDb()) {
        return;
    }
    def st as Store init db();
    addUser(
        $st,
        User{name: "alice", passwordHash: "x", mustChange: false, email: "", lastSeenAt: ""});
    addUser(
        $st,
        User{name: "bob", passwordHash: "x", mustChange: false, email: "", lastSeenAt: ""});
    addMember($st, perm.EDITORS, "alice");
    addToken(
        $st,
        Token{
            name: "alice-laptop",
            user: "alice",
            scope: "edit",
            prefix: "",
            createdAt: now(),
            expiresAt: "",
            lastUsedAt: ""
        },
        "00");
    def s as Save init sv("Home", "one\n", 0);
    $s.via = "token alice-laptop";
    save($st, $s);
    def b as Save init sv("Home", "two\n", 1);
    $b.author = "bob";
    save($st, $b);
    save($st, sv("Home", "three\n", 2));
    purge($st, "Home", 1, "alice", "spam");
    testing.assertThrowsArgs("anonymize", [$st, "alice", "admin", " "], "value");
    testing.assertThrowsArgs("anonymize", [$st, "nobody", "admin", "asked"], "notfound");
    def placeholder as string init anonymize($st, "alice", "admin", "asked to be forgotten");
    testing.assertEqual($placeholder, "former user 1");
    testing.assertFalse(hasUser($st, "alice"));
    testing.assertEqual(userGroups($st, "alice"), []);
    testing.assertEqual(len(tokens($st)), 0);
    testing.assertEqual(revision($st, "Home", 1).author, "former user 1");
    testing.assertEqual(revision($st, "Home", 1).via, "token");
    testing.assertEqual(revision($st, "Home", 2).author, "bob");
    testing.assertEqual(revision($st, "Home", 3).author, "former user 1");
    def a as list of Audit init audit($st);
    testing.assertEqual($a[0].user, "former user 1");
    testing.assertEqual($a[0].by, "former user 1");
    testing.assertEqual($a[1].action, "anonymize");
    testing.assertEqual($a[1].user, "former user 1");
    # A user removed earlier, without it, can still be anonymized.
    removeUser($st, "bob");
    testing.assertEqual(anonymize($st, "bob", "admin", "asked later"), "former user 2");
    testing.assertEqual(revision($st, "Home", 2).author, "former user 2");
    close($st);
}

func testRowsLoadIntoAnEmptyWiki() {
    if (not haveDb()) {
        return;
    }
    def st as Store init db();
    save($st, sv("Home", "one\n", 0));
    def two as Save init sv("Home", "two [[Other]]\n", 1);
    $two.links = ["Other"];
    save($st, $two);
    addUser(
        $st,
        User{name: "alice", passwordHash: "h", mustChange: true, email: "", lastSeenAt: ""});
    addGroup($st, "team", "the team");
    addMember($st, "team", "alice");
    purge($st, "Home", 1, "admin", "test");
    testing.assertFalse(empty($st));
    def all as map of string to list of map of string to string;
    for (def t in DUMP_TABLES) {
        $all[$t] = rows($st, $t);
    }
    testing.assertEqual($all["revisions"][0]["purged"], "true");
    testing.assertFalse(maps.has($all["users"][0], "email"));
    testing.assertThrowsArgs("load", [$st, $all], "value");
    dropAll($st);
    migrate($st);
    testing.assertTrue(empty($st));
    def n as int;
    for (def t in DUMP_TABLES) {
        $n = $n + len($all[$t]);
    }
    testing.assertEqual(load($st, $all), $n);
    testing.assertEqual(page($st, "Home").rev, 2);
    testing.assertTrue(revision($st, "Home", 1).purged);
    testing.assertEqual(revision($st, "Home", 2).body, "two [[Other]]\n");
    testing.assertEqual(linksFrom($st, "Home"), ["Other"]);
    testing.assertEqual(lastChange($st), 2);
    testing.assertTrue(user($st, "alice").mustChange);
    testing.assertEqual(userGroups($st, "alice"), ["team"]);
    testing.assertEqual(len(groups($st)), 3);
    # New rows after a load take ids after the loaded ones.
    save($st, sv("Home", "three\n", 2));
    testing.assertEqual(lastChange($st), 3);
    testing.assertEqual(len(audit($st)), 1);
    close($st);
}

func testMoveAllIsOneTransaction() {
    if (not haveDb()) {
        return;
    }
    def st as Store init db();
    save($st, sv("P1", "top\n", 0));
    save($st, sv("P1/Schema", "schema\n", 0));
    save($st, sv("P1/Db/Index", "index\n", 0));
    save($st, sv("P2/Schema", "taken\n", 0));
    testing.assertEqual(pagesUnder($st, "p1"), ["P1", "P1/Db/Index", "P1/Schema"]);
    def a as Act init Act{author: "alice", via: "test", comment: "", baseRev: 0};
    # P2/Schema is taken: nothing moves.
    testing.assertThrowsArgs(
        "moveAll",
        [
            $st,
            [
                Move{from: "P1", target: "P2", baseRev: 1},
                Move{from: "P1/Schema", target: "P2/Schema", baseRev: 1}
            ],
            [],
            $a
        ],
        "conflict");
    testing.assertFalse(hasPage($st, "P2"));
    def done as Saved init moveAll(
        $st,
        [
            Move{from: "P1", target: "P3", baseRev: 1},
            Move{
                from: "P1/Schema",
                target: "P3/Schema",
                baseRev: 1,
                rewritten: true,
                body: "new\n",
                links: ["P3"]
            }
        ],
        [sv("P2/Schema", "now links [[P3]]\n", 1)],
        $a);
    testing.assertEqual($done.rev, 2);
    testing.assertEqual(revision($st, "P3/Schema", 2).body, "new\n");
    testing.assertEqual(linksFrom($st, "P3/Schema"), ["P3"]);
    testing.assertEqual(page($st, "P1/Schema").redirectTo, "P3/Schema");
    testing.assertEqual(revision($st, "P2/Schema", 2).body, "now links [[P3]]\n");
    testing.assertEqual($done.changeId, lastChange($st));
    close($st);
}

func testAnonymizeRenamesThePersonalSpace() {
    if (not haveDb()) {
        return;
    }
    def st as Store init db();
    addUser(
        $st,
        User{name: "alice", passwordHash: "x", mustChange: false, email: "", lastSeenAt: ""});
    save($st, sv("User/alice", "me\n", 0));
    save($st, sv("User/alice/Notes", "notes\n", 0));
    def other as Save init sv("Home", "see [[User/alice/Notes]]\n", 0);
    $other.links = ["User/alice/Notes"];
    save($st, $other);
    anonymize($st, "alice", "admin", "asked");
    testing.assertFalse(hasPage($st, "User/alice/Notes"));
    testing.assertEqual(revision($st, "User/former user 1/Notes", 1).body, "notes\n");
    testing.assertEqual(len(history($st, "User/former user 1/Notes")), 1);
    testing.assertTrue(hasPage($st, "User/former user 1"));
    testing.assertEqual(linkingTo($st, "User/former user 1/Notes"), []);
    testing.assertEqual(linkingTo($st, "User/alice/Notes"), ["Home"]);
    close($st);
}

# The DDL each migration renders, fingerprinted: sqlmigrate refuses an applied
# migration whose `up` changed, so an orm that renders one differently would
# stop every database lore has migrated. A change here is never "update the
# fingerprint": freeze the old migrations' DDL as literal strings instead.
def const FROZEN_POSTGRES as list of string init ["a4aa7ce4854d831e"];

def const FROZEN_MYSQL as list of string init ["9e64d945c45f2e76"];

func fingerprints(d as orm.Dialect) as list of string {
    def out as list of string;
    for (def m in migrations($d)) {
        def sum as string init encoding.toText(
            "hex",
            hash.compute("sha256", encoding.encode("utf-8", strings.join($m.up, "\n"))));
        $out[] = $sum[..16];
    }
    return $out;
}

func testMigrationsRenderAsTheyDid() {
    # A new migration appends its fingerprint; the old ones never change.
    testing.assertEqual(fingerprints(orm.Dialect.Postgres), FROZEN_POSTGRES);
    testing.assertEqual(fingerprints(orm.Dialect.Mysql), FROZEN_MYSQL);
}

# Removing a user or a group takes its memberships, grants and proposals
# along (foreign keys); redirects are NULL, not "".
func testCascadesAndNulls() {
    if (not haveDb()) {
        return;
    }
    def st as Store init db();
    addUser(
        $st,
        User{name: "carl", passwordHash: "x", mustChange: false, email: "", lastSeenAt: ""});
    addGroup($st, "crew", "");
    addMember($st, "crew", "carl");
    grant($st, "crew", "Crew/", ["edit"]);
    addProposal(
        $st,
        Proposal{
            id: 0,
            page: "Home",
            owner: "carl",
            baseRev: 0,
            format: "markdown",
            body: "x",
            comment: "",
            state: "draft",
            editors: [],
            createdAt: "",
            updatedAt: ""
        });
    addToken(
        $st,
        Token{
            name: "carl-laptop",
            user: "carl",
            scope: "edit",
            prefix: "",
            createdAt: now(),
            expiresAt: "",
            lastUsedAt: ""
        },
        "c0");
    # removeUser deletes no tokens itself: the foreign key does.
    removeUser($st, "carl");
    testing.assertEqual(len(tokens($st)), 0);
    testing.assertEqual(len(proposals($st, "carl", "")), 0);
    testing.assertEqual(groups($st)[2].members, []);
    removeGroup($st, "crew");
    testing.assertEqual(len(rules($st).grants), 2);
    save($st, sv("Old", "x", 0));
    move($st, "Old", "New", Act{author: "a", via: "t", comment: "", baseRev: 1});
    save($st, sv("Old", "replaced the redirect", 1));
    def raw as map of string to string init orm.first(
        orm.session($st.conn),
        orm.where(orm.from(tables($st.dialect).pages), "name", "=", "Old"));
    testing.assertFalse(maps.has($raw, "redirect_to"));
    close($st);
}
