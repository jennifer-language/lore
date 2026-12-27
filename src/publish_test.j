# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1
# pragma-jennifer-capability: exec

/**
 * White-box tests for `publish.j`, against the database
 * `LORE_TEST_DATABASE` names (emptied first), in temporary folders.
 * @module publish_test
 */
use testing;
use os;
import "@jennifer/themes/themefile.j" as themefile;
import "./theme.j" as theme;
import "./view.j" as view;
import "./markup.j" as markup;
import "./links.j" as links;
import "doctree.j" as doctree;
import "@deckyard/git/git.j" as git;

func publisher(st as store.Store, dir as string) as Publisher {
    def l as themefile.Loaded init theme.resolve("nordic");
    return Publisher{
        st: $st,
        parts: htmlsite.Parts{
            view: view.load("templates", ""),
            site: view.Site{root: "", mode: "", frontPage: "Home", version: "test"},
            staticDir: "static",
            themeCss: theme.stylesheet($l),
            themeDir: $l.dir,
            themeFiles: $l.files,
            baseUrl: "",
            authors: false,
            strict: false
        },
        front: "Home",
        dir: $dir
    };
}

func target(name as string, format as string, out as string) as config.Target {
    return config.Target{
        name: $name,
        format: $format,
        out: $out,
        authors: false,
        after: "",
        gitCommit: false,
        gitPush: ""
    };
}

func save(st as store.Store, name as string, body as string) as null {
    def tree as doctree.Node init markup.parse("markdown", $body);
    store.save(
        $st,
        store.Save{
            name: $name,
            format: "markdown",
            body: $body,
            title: $name,
            links: links.targets($tree),
            author: "alice",
            via: "test",
            comment: "",
            baseRev: 0
        });
}

func wiki() as store.Store {
    def st as store.Store init store.open(os.getEnv("LORE_TEST_DATABASE"));
    store.dropAll($st);
    store.migrate($st);
    save($st, "Home", "# Home\n\nSee [[Gone soon]].\n");
    save($st, "Gone soon", "Not for long.\n");
    return $st;
}

# A deleted page is gone from the next publish: the folder is replaced.
func testAnHtmlTargetIsReplaced() {
    if (os.getEnv("LORE_TEST_DATABASE") == "") {
        return;
    }
    def st as store.Store init wiki();
    def dir as string init fs.makeTempDir(os.tempDir(), "lore-publish-");
    def p as Publisher init publisher($st, $dir);
    def t as config.Target init target("site", "html", "site");
    testing.assertEqual(len(behind($p, [$t])), 1);
    def o as Outcome init run($p, $t);
    testing.assertTrue(fs.isFile(path.join($dir, "site/wiki/Gone_soon.html")));
    testing.assertTrue(fs.isFile(path.join($dir, "site", MARKER)));
    testing.assertEqual(store.lastPublished($st, "site"), $o.change);
    testing.assertEqual(behind($p, [$t]), []);
    store.remove($st, "Gone soon", store.Act{author: "a", via: "t", comment: "", baseRev: 1});
    testing.assertEqual(len(behind($p, [$t])), 1);
    run($p, $t);
    testing.assertFalse(fs.exists(path.join($dir, "site/wiki/Gone_soon.html")));
    testing.assertTrue(fs.isFile(path.join($dir, "site/index.html")));
    testing.assertFalse(fs.exists(path.join($dir, "site.tmp")));
    testing.assertFalse(fs.exists(path.join($dir, "site.old")));
    fs.removeAll($dir);
    store.close($st);
}

# A folder that is not lore's is never replaced.
func testAFolderThatIsNotLoresIsRefused() {
    if (os.getEnv("LORE_TEST_DATABASE") == "") {
        return;
    }
    def st as store.Store init wiki();
    def dir as string init fs.makeTempDir(os.tempDir(), "lore-publish-");
    fs.mkdirAll(path.join($dir, "mine"));
    fs.writeString(path.join($dir, "mine/precious.txt"), "keep me");
    testing.assertThrowsArgs(
        "run",
        [publisher($st, $dir), target("x", "source", "mine")],
        "publish");
    testing.assertEqual(fs.readString(path.join($dir, "mine/precious.txt")), "keep me");
    fs.removeAll($dir);
    store.close($st);
}

# A git target keeps its .git, commits each publish and records a deleted page
# as deleted.
func testAGitTarget() {
    if (os.getEnv("LORE_TEST_DATABASE") == "") {
        return;
    }
    def st as store.Store init wiki();
    def dir as string init fs.makeTempDir(os.tempDir(), "lore-publish-");
    def g as git.Config init git.config();
    $g.name = "test";
    $g.email = "test@localhost";
    def repo as git.Repo init git.create($g, path.join($dir, "repo"), false);
    def t as config.Target init target("repo", "markdown", "repo");
    $t.gitCommit = true;
    $t.after = "touch after-ran";
    def first as Outcome init run(publisher($st, $dir), $t);
    testing.assertNotEqual($first.commit, "");
    testing.assertTrue(fs.isFile(path.join($dir, "repo/Gone_soon.md")));
    testing.assertTrue(fs.isDir(path.join($dir, "repo/.git")));
    testing.assertTrue(fs.isFile(path.join($dir, "repo/after-ran")));
    store.remove($st, "Gone soon", store.Act{author: "a", via: "t", comment: "", baseRev: 1});
    def second as Outcome init run(publisher($st, $dir), $t);
    testing.assertFalse(fs.exists(path.join($dir, "repo/Gone_soon.md")));
    def commits as list of git.Commit init git.log($repo, "", "", 5);
    testing.assertEqual(len($commits), 2);
    testing.assertEqual($commits[0].subject, "publish: change {$second.change}");
    # Nothing changed: no commit.
    testing.assertEqual(run(publisher($st, $dir), $t).commit, "");
    fs.removeAll($dir);
    store.close($st);
}

func testWhatLoreMayReplace() {
    def dir as string init fs.makeTempDir(os.tempDir(), "lore-replace-");
    testing.assertTrue(replaceable(path.join($dir, "new"), false));
    fs.mkdirAll(path.join($dir, "repo/.git"));
    testing.assertFalse(replaceable(path.join($dir, "repo"), false));
    testing.assertTrue(replaceable(path.join($dir, "repo"), true));
    fs.writeString(path.join($dir, "repo/README.md"), "theirs\n");
    testing.assertFalse(replaceable(path.join($dir, "repo"), true));
    fs.writeString(path.join($dir, "repo", MARKER), "");
    testing.assertTrue(replaceable(path.join($dir, "repo"), true));
    fs.removeAll($dir);
}
