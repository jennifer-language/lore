# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

/**
 * White-box tests for `dump.j`: a dump written, checked and loaded again,
 * against the database `LORE_TEST_DATABASE` names (emptied first); what needs
 * no database runs without it.
 * @module dump_test
 */
use testing;
use os;
use path;

func scratch() as string {
    def dir as string init fs.makeTempDir(os.tempDir(), "lore-dump-");
    return $dir;
}

func db() as store.Store {
    def st as store.Store init store.open(os.getEnv("LORE_TEST_DATABASE"));
    store.dropAll($st);
    store.migrate($st);
    return $st;
}

func haveDb() as bool {
    return os.getEnv("LORE_TEST_DATABASE") != "";
}

func save(st as store.Store, name as string, body as string, base as int) as null {
    store.save(
        $st,
        store.Save{
            name: $name,
            format: "markdown",
            body: $body,
            title: $name,
            links: [],
            author: "alice",
            via: "test",
            comment: "",
            baseRev: $base
        });
}

# lines writes a dump file by hand.
func lines(dir as string, name as string, xs as list of string) as string {
    def file as string init path.join($dir, $name);
    fs.writeString($file, strings.join($xs, "\n") + "\n");
    return $file;
}

def const HEAD as string init '{"lore":"dump","format":1,"schema":"0010"}';

func testReadRefusesWhatIsNoGoodDump() {
    def dir as string init scratch();
    def row as string init '{"table":"users","row":{"name":"a","created_at":"x","must_change":"false"}}';
    testing.assertThrowsArgs("read", [lines($dir, "a", ['{"x":1}']), "0010"], "dump");
    testing.assertThrowsArgs("read", [lines($dir, "b", [HEAD, $row]), "0010"], "dump");
    testing.assertThrowsArgs(
        "read",
        [lines($dir, "c", [HEAD, $row, '{"end":true,"rows":2}']), "0010"],
        "dump");
    testing.assertThrowsArgs(
        "read",
        [lines($dir, "d", [HEAD, '{"table":"secrets","row":{}}', '{"end":true,"rows":1}']), "0010"],
        "dump");
    testing.assertThrowsArgs(
        "read",
        [lines($dir, "e", [HEAD, '{"end":true,"rows":0}']), "0009"],
        "dump");
    testing.assertThrowsArgs(
        "read",
        [
            lines(
                $dir,
                "f",
                ['{"lore":"dump","format":2,"schema":"0010"}', '{"end":true,"rows":0}']),
            "0010"
        ],
        "dump");
    def damaged as string init '{"table":"revisions","row":{"page":"Home","rev":"1",' +
        '"body":"changed","sha256":"00","purged":"false"}}';
    testing.assertThrowsArgs(
        "read",
        [lines($dir, "g", [HEAD, $damaged, '{"end":true,"rows":1}']), "0010"],
        "dump");
    def d as Dump init read(lines($dir, "h", [HEAD, $row, '{"end":true,"rows":1}']), "0010");
    testing.assertEqual($d.rows, 1);
    testing.assertEqual($d.tables["users"][0]["name"], "a");
    fs.removeAll($dir);
}

func testADumpLoadsBack() {
    if (not haveDb()) {
        return;
    }
    def dir as string init scratch();
    def file as string init path.join($dir, "wiki.jsonl");
    def st as store.Store init db();
    save($st, "Home", "# Home\n\nÜber [[Other]]\n", 0);
    save($st, "Home", "# Home\n\nsecond\n", 1);
    save($st, "Other", "other\n", 0);
    store.addUser(
        $st,
        store.User{
            name: "alice",
            passwordHash: "$argon2id$x",
            mustChange: false,
            email: "a@example.org",
            lastSeenAt: ""
        });
    store.purge($st, "Home", 1, "admin", "test");
    def rep as Report init write($st, $file, "0.0.0");
    testing.assertEqual($rep.revisions, 3);
    testing.assertEqual(fs.stat($file).mode & 0o777, 0o600);
    testing.assertThrowsArgs("write", [$st, $file, "0.0.0"], "dump");
    testing.assertThrowsArgs("load", [$st, $file], "value");

    store.dropAll($st);
    def back as Report init load($st, $file);
    testing.assertEqual($back.rows, $rep.rows);
    testing.assertEqual($back.schema, "0001");
    testing.assertEqual(store.revision($st, "Home", 2).body, "# Home\n\nsecond\n");
    testing.assertTrue(store.revision($st, "Home", 1).purged);
    testing.assertEqual(store.user($st, "alice").passwordHash, "$argon2id$x");
    testing.assertEqual(store.user($st, "alice").email, "a@example.org");
    testing.assertEqual(store.lastChange($st), 3);
    testing.assertEqual(store.badChecksums($st), []);
    # The same again, written from the loaded wiki: nothing lost on the way.
    def again as string init path.join($dir, "again.jsonl");
    testing.assertEqual(write($st, $again, "0.0.0").rows, $rep.rows);
    store.close($st);
    fs.removeAll($dir);
}
