# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1
# pragma-jennifer-capability: sql
# pragma-jennifer-capability: exec

/**
 * Publishing: an export into a `[[publish]]` target's folder, which never
 * keeps a page that is gone and never shows a half-written site.
 *
 * - A folder lore publishes carries a marker file, `.lore-export`; lore
 *   replaces only a folder that is empty or carries it, so a mistyped `out`
 *   cannot wipe another folder.
 * - An export is written into `OUT.tmp` and swapped in (`OUT` becomes
 *   `OUT.old`, `OUT.tmp` becomes `OUT`, `OUT.old` is removed), so deleted
 *   and moved pages are gone from the new folder.
 * - A git target (`git.commit`) keeps its `.git`: everything else is removed,
 *   the export moved in, and the change committed (`publish: change 812`)
 *   and pushed with `@deckyard/git`; git records a deleted page as deleted,
 *   a moved one as renamed.
 * - A target's `after` command runs in its folder once a publish finished.
 *   A failure there is reported; the next publish runs it again.
 * @module publish
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use fs;
use os;
use path;
use strings;
import "@deckyard/git/git.j" as git;
import "./config.j" as config;
import "./store.j" as store;
import "./export.j" as ex;
import "./htmlsite.j" as htmlsite;

/** The marker file in every folder lore publishes. */
export def const MARKER as string init ".lore-export";

/**
 * What a publish needs besides the target.
 * @field st {store.Store} the store
 * @field parts {htmlsite.Parts} what the HTML export renders with
 * @field front {string} the front page
 * @field dir {string} what a relative `out` is relative to (`lore.toml`'s
 *     folder)
 */
export def struct Publisher {
    st as store.Store,
    parts as htmlsite.Parts,
    front as string,
    dir as string
};

/**
 * What a publish did.
 * @field change {int} the change id it published
 * @field files {int} how many files it wrote
 * @field commit {string} the commit it made, `""` for none
 * @field notes {list of string} what it could not do, or dropped
 */
export def struct Outcome {
    change as int,
    files as int,
    commit as string,
    notes as list of string
};

func fail(message as string) as null {
    throw Error{kind: "publish", message: $message};
}

/**
 * Whether lore may replace a folder: it does not exist, is empty, or
 * carries the marker. For a git target, `.git` does not count: a fresh
 * repository (`git init`, or a clone of an empty one) is empty.
 * @param dir {string} the folder
 * @param inRepo {bool} whether it is a git target's working tree
 * @return {bool} true when it may
 */
export func replaceable(dir as string, inRepo as bool) as bool {
    if (not fs.exists($dir)) {
        return true;
    }
    if (not fs.isDir($dir)) {
        return false;
    }
    def entries as list of string;
    for (def e in fs.list($dir)) {
        if (not ($inRepo and $e == ".git")) {
            $entries[] = $e;
        }
    }
    return len($entries) == 0 or fs.exists(path.join($dir, MARKER));
}

# outOf is a target's folder, a relative one under `dir`.
func outOf(p as Publisher, t as config.Target) as string {
    if (path.isAbs($t.out)) {
        return path.clean($t.out);
    }
    return path.clean(path.join($p.dir, $t.out));
}

# exportInto writes the target's export into `tmp`, a fresh folder.
func exportInto(p as Publisher, t as config.Target, tmp as string, s as ex.Snapshot) as ex.Report {
    if ($t.format == "html") {
        def parts as htmlsite.Parts init $p.parts;
        $parts.authors = $t.authors;
        return htmlsite.writeHtml($s, store.recent($p.st, 100), $tmp, $parts);
    }
    return ex.writeSource(
        $s,
        $tmp,
        $p.front,
        ex.SourceOptions{
            toMarkdown: $t.format == "markdown",
            lossy: false,
            authors: $t.authors,
            bare: false
        });
}

/**
 * Publish one target now: a full export of the wiki as it is.
 * @param p {Publisher} the publisher
 * @param t {config.Target} the target
 * @return {Outcome} what it did
 * @throws {Error} kind "publish" when the folder is not lore's or the export
 *     fails (nothing is replaced then); "git" when committing or pushing does
 */
export func run(p as Publisher, t as config.Target) as Outcome {
    def out as string init outOf($p, $t);
    if (not replaceable($out, $t.gitCommit)) {
        fail(
            $t.name + ": " + $out + " is not lore's to replace: it is not empty and has no " +
                MARKER);
    }
    def s as ex.Snapshot init ex.snapshot($p.st, $t.authors, "");
    def tmp as string init $out + ".tmp";
    if (fs.exists($tmp)) {
        fs.removeAll($tmp);
    }
    def rep as ex.Report init exportInto($p, $t, $tmp, $s);
    if (len($rep.problems) > 0) {
        if (fs.exists($tmp)) {
            fs.removeAll($tmp);
        }
        fail($t.name + ": " + strings.join($rep.problems, "; "));
    }
    fs.writeString(path.join($tmp, MARKER), "Published by lore; lore replaces this folder.\n");
    def o as Outcome init Outcome{
        change: $s.change,
        files: len($rep.files),
        commit: "",
        notes: $rep.notes
    };
    if ($t.gitCommit) {
        $o.commit = intoRepo($tmp, $out, $t, $s.change);
    } else {
        swap($tmp, $out);
    }
    if ($t.after != "") {
        def note as string init after($t.after, $out);
        if ($note != "") {
            $o.notes[] = $note;
        }
    }
    store.published($p.st, $t.name, $s.change);
    return $o;
}

# swap puts the fresh folder in the old one's place.
func swap(tmp as string, out as string) as null {
    def old as string init $out + ".old";
    if (fs.exists($old)) {
        fs.removeAll($old);
    }
    if (fs.exists($out)) {
        fs.rename($out, $old);
    }
    fs.mkdirAll(path.dir($out));
    fs.rename($tmp, $out);
    if (fs.exists($old)) {
        fs.removeAll($old);
    }
}

# intoRepo replaces a git working tree's files (its .git kept) with the fresh
# export, commits the change and pushes it; it returns the commit, `""` when
# nothing changed.
func intoRepo(tmp as string, out as string, t as config.Target, change as int) as string {
    def g as git.Config init git.config();
    # The publish commits as lore, whoever runs it.
    $g.name = "lore";
    $g.email = "lore@localhost";
    if (not git.isRepo($g, $out)) {
        fs.removeAll($tmp);
        fail($t.name + ": git.commit needs " + $out + " to be a git working tree");
    }
    for (def e in fs.list($out)) {
        if ($e != ".git") {
            fs.removeAll(path.join($out, $e));
        }
    }
    for (def e in fs.list($tmp)) {
        fs.rename(path.join($tmp, $e), path.join($out, $e));
    }
    fs.removeAll($tmp);
    def repo as git.Repo init git.open($g, $out);
    git.addAll($repo);
    if (len(git.status($repo).changes) == 0) {
        return "";
    }
    def hash as string init git.commit($repo, "publish: change {$change}");
    if ($t.gitPush != "") {
        git.push($repo, $t.gitPush, "", false);
    }
    return $hash;
}

# after runs a target's command in its folder; it returns what went wrong,
# `""` when nothing did.
func after(command as string, out as string) as string {
    def p as os.Process init os.spawn(["sh", "-c", $command], os.SpawnOptions{dir: $out});
    def r as os.Result init os.wait($p);
    if ($r.exitCode != 0) {
        return "after: \"" + $command + "\" exited {$r.exitCode}: " + strings.trim($r.stderr);
    }
    return "";
}

/**
 * The targets with changes they have not published yet.
 * @param p {Publisher} the publisher
 * @param targets {list of config.Target} the targets
 * @return {list of config.Target} those behind the wiki's last change
 */
export func behind(p as Publisher, targets as list of config.Target) as list of config.Target {
    def last as int init store.lastChange($p.st);
    def out as list of config.Target;
    for (def t in $targets) {
        if (store.lastPublished($p.st, $t.name) < $last) {
            $out[] = $t;
        }
    }
    return $out;
}
