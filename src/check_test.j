# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

/**
 * White-box tests for `check.j`; the database parts against the database
 * `LORE_TEST_DATABASE` names (emptied first).
 * @module check_test
 */
use testing;
use os;
import "orm.j" as orm;

func whats(found as list of Finding) as list of string {
    def out as list of string;
    for (def f in $found) {
        $out[] = $f.level + ": " + $f.what;
    }
    return $out;
}

func put(st as store.Store, name as string, body as string, base as int) as null {
    def tree as doctree.Node init markup.parse("markdown", $body);
    store.save(
        $st,
        store.Save{
            name: $name,
            format: "markdown",
            body: $body,
            title: $name,
            links: links.targets($tree),
            author: "a",
            via: "test",
            comment: "",
            baseRev: $base
        });
}

func testAHealthyWikiHasNothingToReport() {
    if (os.getEnv("LORE_TEST_DATABASE") == "") {
        return;
    }
    def st as store.Store init store.open(os.getEnv("LORE_TEST_DATABASE"));
    store.dropAll($st);
    testing.assertEqual(len(schema($st)), 1);
    store.migrate($st);
    put($st, "Home", "See [[Guide]].\n", 0);
    put($st, "Guide", "Back [[Home]].\n", 0);
    testing.assertEqual(schema($st), []);
    testing.assertEqual(checksums($st), []);
    testing.assertEqual(pages($st), []);
    store.close($st);
}

func testDamageIsFound() {
    if (os.getEnv("LORE_TEST_DATABASE") == "") {
        return;
    }
    def st as store.Store init store.open(os.getEnv("LORE_TEST_DATABASE"));
    store.dropAll($st);
    store.migrate($st);
    put($st, "Home", "See [[Nowhere]], [[Other]] and [[a<b]].\n", 0);
    put($st, "Home", "See [[Nowhere]], [[Other]] and [[a<b]]!\n", 1);
    # Someone edits a revision in the database, and a page row by hand.
    def t as store.Tables init store.tables($st.dialect);
    def s as orm.Session init orm.session($st.conn);
    def q as orm.Query init orm.where(orm.from($t.revisions), "page", "=", "Home");
    orm.updateWhere($s, $t.revisions, {"body": "tampered"}, orm.where($q, "rev", "=", "1"));
    put($st, "Old", "x\n", 0);
    orm.updateWhere($s, $t.pages, {"rev": "5"}, orm.where(orm.from($t.pages), "name", "=", "Old"));
    testing.assertEqual(
        whats(checksums($st)),
        ["error: Home revision 1 does not match its checksum: its text was changed outside lore"]);
    def found as list of string init whats(pages($st));
    testing.assertContains(
        strings.join($found, "\n"),
        "error: Old is at revision 5, but its newest revision is 1");
    testing.assertContains(
        strings.join($found, "\n"),
        "warning: Home links to \"a<b\", which is no page name");
    testing.assertContains(strings.join($found, "\n"), "note: 2 pages are linked to but missing");
    store.close($st);
}

func testTemplatesOfASite() {
    testing.assertEqual(templates("templates", ""), []);
    def dir as string init fs.makeTempDir(os.tempDir(), "lore-check-");
    fs.writeString(
        path.join($dir, "missing.tmpl"),
        '{{ define "content" }}<p>{{ .name }}</p>{{ end }}');
    fs.writeString(path.join($dir, "extra.tmpl"), "");
    def found as list of string init whats(templates("templates", $dir));
    testing.assertEqual(
        $found,
        [
            "warning: templates_dir has extra.tmpl, which lore does not use",
            'error: missing.tmpl prints {{ .name }} without | html'
        ]);
    fs.writeString(path.join($dir, "missing.tmpl"), '{{ define "content" }}{{ if }}{{ end }}');
    testing.assertContains(
        strings.join(whats(templates("templates", $dir)), "\n"),
        "does not load");
    fs.removeAll($dir);
    testing.assertEqual(len(templates("templates", "/no/such/dir")), 1);
}

func testSettingsHideSecrets() {
    def i as config.Inputs;
    $i.toml = 'theme = "nordic"' + "\n" + 'base_url = "https://ann:pw@wiki.example/"';
    $i.env = {"LORE_DATABASE": "postgres://lore:secret@db/lore"};
    $i.dir = ".";
    def lines as string init strings.join(settings(config.resolve($i)), "\n");
    testing.assertContains($lines, "LORE_DATABASE = (set, not shown)  (env LORE_DATABASE)");
    testing.assertContains($lines, "theme = nordic  (lore.toml)");
    testing.assertContains($lines, "base_url = https://ann:***@wiki.example/  (lore.toml)");
    testing.assertContains($lines, "front_page = Home  (default)");
    testing.assertFalse(strings.contains($lines, "secret"));
}

func testCount() {
    testing.assertEqual(count(1, "error", "errors"), "1 error");
    testing.assertEqual(count(0, "error", "errors"), "0 errors");
}
