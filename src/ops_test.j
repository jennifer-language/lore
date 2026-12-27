# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1

/**
 * White-box tests for `ops.j`, against the database `LORE_TEST_DATABASE`
 * names (emptied first).
 * @module ops_test
 */
use testing;
use os;

func db() as store.Store {
    def st as store.Store init store.open(os.getEnv("LORE_TEST_DATABASE"));
    store.dropAll($st);
    store.migrate($st);
    # The users the tests act as: a proposal's owner must be one.
    for (def u in ["ann", "boss", "carol", "lead", "rev", "rob"]) {
        store.addUser(
            $st,
            store.User{name: $u, passwordHash: "x", mustChange: false, email: "", lastSeenAt: ""});
    }
    return $st;
}

func by(base as int) as store.Act {
    return store.Act{author: "ann", via: "test", comment: "", baseRev: $base};
}

func editor() as Who {
    return Who{user: "ann", groups: ["editors"], via: "test"};
}

func testSaveTextTakesTitleAndLinks() {
    if (os.getEnv("LORE_TEST_DATABASE") == "") {
        return;
    }
    def st as store.Store init db();
    saveText($st, "Page", "markdown", "# The title\n\nSee [[Other]].\n", by(0));
    testing.assertEqual(store.page($st, "Page").title, "The title");
    testing.assertEqual(store.linkingTo($st, "Other"), ["Page"]);
    store.close($st);
}

func testRestore() {
    if (os.getEnv("LORE_TEST_DATABASE") == "") {
        return;
    }
    def st as store.Store init db();
    saveText($st, "Page", "markdown", "first\n", by(0));
    saveText($st, "Page", "rst", "second\n", by(1));
    def r as store.Saved init restore($st, editor(), "Page", 1, 2);
    testing.assertEqual($r.rev, 3);
    def cur as store.Revision init store.revision($st, "Page", 3);
    testing.assertEqual($cur.body, "first\n");
    testing.assertEqual($cur.format, "markdown");
    testing.assertEqual($cur.comment, "restored revision 1");
    testing.assertThrowsArgs("restore", [$st, editor(), "Page", 1, 3], "value");
    testing.assertThrowsArgs("restore", [$st, editor(), "Page", 2, 1], "conflict");
    testing.assertThrowsArgs("restore", [$st, editor(), "Page", 9, 3], "notfound");
    # A deleted page comes back.
    store.remove($st, "Page", by(3));
    testing.assertThrowsArgs("restore", [$st, editor(), "Page", 4, 4], "value");
    restore($st, editor(), "Page", 3, 4);
    testing.assertFalse(store.page($st, "Page").deleted);
    store.close($st);
}

func testMoveNormalizesTheNewName() {
    if (os.getEnv("LORE_TEST_DATABASE") == "") {
        return;
    }
    def st as store.Store init db();
    saveText($st, "Page", "markdown", "x\n", by(0));
    move($st, editor(), "Page", "new_place", "", 1);
    testing.assertTrue(store.hasPage($st, "New place"));
    testing.assertThrowsArgs("move", [$st, editor(), "New place", "a[b", "", 2], "name");
    store.close($st);
}

func testEveryWriteAsksForPermission() {
    if (os.getEnv("LORE_TEST_DATABASE") == "") {
        return;
    }
    def st as store.Store init db();
    def reader as Who init Who{user: "rob", groups: [], via: "test"};
    testing.assertThrowsArgs("save", [$st, $reader, "Page", "markdown", "x\n", "", 0], "forbidden");
    save($st, editor(), "Page", "markdown", "x\n", "", 0);
    testing.assertThrowsArgs("move", [$st, $reader, "Page", "Other", "", 1], "forbidden");
    testing.assertThrowsArgs("remove", [$st, $reader, "Page", "", 1], "forbidden");
    testing.assertThrowsArgs("restore", [$st, $reader, "Page", 1, 1], "forbidden");
    # Where review is required, an editor neither saves nor moves; a reviewer
    # moves, deletes and restores.
    store.setPolicy($st, "Page", "required");
    testing.assertThrowsArgs(
        "save",
        [$st, editor(), "Page", "markdown", "y\n", "", 1],
        "forbidden");
    testing.assertThrowsArgs("move", [$st, editor(), "Page", "Other", "", 1], "forbidden");
    store.addGroup($st, "reviewers", "");
    store.grant($st, "reviewers", "Page", ["review"]);
    def rev as Who init Who{user: "rev", groups: ["reviewers"], via: "test"};
    remove($st, $rev, "Page", "", 1);
    testing.assertTrue(store.page($st, "Page").deleted);
    # A move needs the permission at the new name too.
    save($st, editor(), "Free", "markdown", "z\n", "", 0);
    testing.assertThrowsArgs("move", [$st, editor(), "Free", "Page", "", 1], "forbidden");
    store.close($st);
}

func testOnlyAdminsChangeGroups() {
    if (os.getEnv("LORE_TEST_DATABASE") == "") {
        return;
    }
    def st as store.Store init db();
    def admin as Who init Who{user: "boss", groups: ["admins"], via: "test"};
    testing.assertThrowsArgs("addGroup", [$st, editor(), "team", ""], "forbidden");
    testing.assertThrowsArgs("addGroup", [$st, $admin, "Team!", ""], "value");
    addGroup($st, $admin, "team", "the handbook");
    grant($st, $admin, "team", "handbook/", ["edit", "manage"]);
    # A manager grants on their prefix what they hold there, nothing more.
    def lead as Who init Who{user: "lead", groups: ["team"], via: "test"};
    addGroup($st, $admin, "helpers", "");
    grant($st, $lead, "helpers", "Handbook/Faq/", ["edit"]);
    testing.assertThrowsArgs(
        "grant",
        [$st, $lead, "helpers", "Handbook/", ["review"]],
        "forbidden");
    testing.assertThrowsArgs("grant", [$st, $lead, "helpers", "", ["edit"]], "forbidden");
    setPolicy($st, $lead, "Handbook/", "required");
    testing.assertThrowsArgs("setPolicy", [$st, $lead, "", "required"], "forbidden");
    revoke($st, $lead, "helpers", "Handbook/Faq/");
    testing.assertThrowsArgs("setMember", [$st, $lead, "team", "boss", true], "forbidden");
    store.close($st);
}

func reviewer() as Who {
    return Who{user: "rev", groups: ["reviewers"], via: "test"};
}

# A page under review, a reviewers' group and a proposal by ann for it.
func underReview(st as store.Store) as int {
    saveText($st, "Guide", "markdown", "one\n", by(0));
    store.setPolicy($st, "Guide", "required");
    store.addGroup($st, "reviewers", "");
    store.grant($st, "reviewers", "Guide", ["review"]);
    return draft($st, editor(), "Guide", "markdown", "two\n", "better", 1);
}

func testADraftIsTheAuthorsOwn() {
    if (os.getEnv("LORE_TEST_DATABASE") == "") {
        return;
    }
    def st as store.Store init db();
    def id as int init underReview($st);
    # One proposal per user and page: a second draft saves the same one.
    testing.assertEqual(draft($st, editor(), "Guide", "markdown", "three\n", "", 7), $id);
    def p as store.Proposal init store.proposal($st, $id);
    testing.assertEqual($p.body, "three\n");
    testing.assertEqual($p.baseRev, 1);
    testing.assertEqual($p.state, "draft");
    # A draft is hidden from the reviewer; its owner cannot publish it here.
    testing.assertThrowsArgs(
        "editProposal",
        [$st, reviewer(), $id, "markdown", "x", ""],
        "notfound");
    testing.assertThrowsArgs("publish", [$st, editor(), $id], "forbidden");
    testing.assertThrowsArgs("setReview", [$st, reviewer(), $id, true], "notfound");
    # Without propose, no draft.
    def rob as Who init Who{user: "rob", groups: [], via: "test"};
    testing.assertThrowsArgs("draft", [$st, $rob, "Guide", "markdown", "x", "", 1], "forbidden");
    store.close($st);
}

func testReviewAndPublish() {
    if (os.getEnv("LORE_TEST_DATABASE") == "") {
        return;
    }
    def st as store.Store init db();
    def id as int init underReview($st);
    setReview($st, editor(), $id, true);
    testing.assertEqual(len(toReview($st, reviewer())), 1);
    testing.assertEqual(toReview($st, editor()), []);
    # The reviewer proofreads, then publishes; the owner is the author.
    editProposal($st, reviewer(), $id, "markdown", "two, proofread\n", "better");
    def carol as Who init Who{user: "carol", groups: ["reviewers"], via: "test"};
    editProposal($st, $carol, $id, "markdown", "two, proofread twice\n", "better");
    def saved as store.Saved init publish($st, reviewer(), $id);
    testing.assertEqual($saved.rev, 2);
    def r as store.Revision init store.revision($st, "Guide", 2);
    testing.assertEqual($r.author, "ann");
    testing.assertEqual($r.body, "two, proofread twice\n");
    testing.assertEqual($r.comment, "better; reviewed by rev; changes by carol");
    testing.assertThrowsArgs("publish", [$st, reviewer(), $id], "notfound");
    store.close($st);
}

# An outdated proposal never overwrites: publishing it is a conflict, until a
# person rebases it.
func testAnOutdatedProposal() {
    if (os.getEnv("LORE_TEST_DATABASE") == "") {
        return;
    }
    def st as store.Store init db();
    saveText($st, "Free", "markdown", "one\n", by(0));
    def id as int init draft($st, editor(), "Free", "markdown", "mine\n", "", 1);
    saveText($st, "Free", "markdown", "someone else's\n", by(1));
    testing.assertThrowsArgs("publish", [$st, editor(), $id], "conflict");
    testing.assertEqual(store.revision($st, "Free", 2).body, "someone else's\n");
    testing.assertEqual(store.proposal($st, $id).baseRev, 1);
    testing.assertEqual(rebase($st, editor(), $id), 2);
    publish($st, editor(), $id);
    testing.assertEqual(store.revision($st, "Free", 3).body, "mine\n");
    store.close($st);
}

func testANewPageWaitsUnseen() {
    if (os.getEnv("LORE_TEST_DATABASE") == "") {
        return;
    }
    def st as store.Store init db();
    def id as int init draft($st, editor(), "Brand new", "markdown", "hello\n", "", 0);
    testing.assertFalse(store.hasPage($st, "Brand new"));
    discard($st, editor(), $id);
    testing.assertThrowsArgs("publish", [$st, editor(), $id], "notfound");
    store.close($st);
}

func body(st as store.Store, name as string) as string {
    def p as store.Page init store.page($st, $name);
    return store.revision($st, $name, $p.rev).body;
}

# A folder moves with its subpages; links among them still mean what they
# meant, links out of it are rewritten from the new names.
func testAFolderMoves() {
    if (os.getEnv("LORE_TEST_DATABASE") == "") {
        return;
    }
    def st as store.Store init db();
    saveText($st, "P1", "markdown", "[[./P1/Schema]] and [[Home]]\n", by(0));
    saveText($st, "P1/Schema", "markdown", "[[./Db/Index]] [[../Home]] [[P1/Db/Index]]\n", by(0));
    saveText($st, "P1/Db/Index", "markdown", "[[../Schema]]\n", by(0));
    saveText($st, "Home", "markdown", "[[P1/Schema]] and [[Elsewhere/X]]\n", by(0));
    def m as Moved init moveWith(
        $st,
        editor(),
        "P1",
        "Archive/P1",
        "tidy",
        1,
        MoveOptions{subpages: true, rewriteLinks: true});
    testing.assertEqual($m.moved, ["P1", "P1/Db/Index", "P1/Schema"]);
    testing.assertEqual($m.rewritten, ["Home"]);
    testing.assertEqual($m.skipped, []);
    # The top page's folder changed: its relative link is written anew.
    testing.assertEqual(body($st, "Archive/P1"), "[[./P1/Schema]] and [[Home]]\n");
    testing.assertEqual(store.linksFrom($st, "Archive/P1"), ["Archive/P1/Schema", "Home"]);
    # Inside the folder relative links stay; ../Home would now mean
    # Archive/Home, so it is written as Home (no folder in common); the
    # absolute link follows the move.
    testing.assertEqual(
        body($st, "Archive/P1/Schema"),
        "[[./Db/Index]] [[Home]] [[Archive/P1/Db/Index]]\n");
    testing.assertEqual(body($st, "Archive/P1/Db/Index"), "[[../Schema]]\n");
    testing.assertEqual(body($st, "Home"), "[[Archive/P1/Schema]] and [[Elsewhere/X]]\n");
    testing.assertEqual(store.page($st, "P1/Schema").redirectTo, "Archive/P1/Schema");
    store.close($st);
}

func testAOnePageMoveKeepsItsRelativeLinks() {
    if (os.getEnv("LORE_TEST_DATABASE") == "") {
        return;
    }
    def st as store.Store init db();
    saveText($st, "A/B/Page", "markdown", "[[./Sibling]] [[../Up]]\n", by(0));
    move($st, editor(), "A/B/Page", "X/Page", "", 1);
    testing.assertEqual(body($st, "X/Page"), "[[A/B/Sibling]] [[A/Up]]\n");
    testing.assertEqual(store.linksFrom($st, "X/Page"), ["A/B/Sibling", "A/Up"]);
    store.close($st);
}

func testAFolderCannotMoveIntoItself() {
    if (os.getEnv("LORE_TEST_DATABASE") == "") {
        return;
    }
    def st as store.Store init db();
    saveText($st, "P1", "markdown", "x\n", by(0));
    testing.assertThrowsArgs(
        "moveWith",
        [$st, editor(), "P1", "P1/Inner", "", 1, MoveOptions{subpages: true}],
        "value");
    def reader as Who init Who{user: "rob", groups: [], via: "test"};
    testing.assertThrowsArgs(
        "moveWith",
        [$st, $reader, "P1", "P2", "", 1, MoveOptions{}],
        "forbidden");
    store.close($st);
}

# Everyone holds edit, review and manage on User/NAME and below.
func testAPersonalSpace() {
    if (os.getEnv("LORE_TEST_DATABASE") == "") {
        return;
    }
    def st as store.Store init db();
    def rob as Who init Who{user: "rob", groups: perm.withSelf([], "rob"), via: "test"};
    saveText($st, "User/rob/Notes", "markdown", "mine\n", by(0));
    testing.assertEqual(whyNotSave(store.rules($st), $rob, "User/rob"), "");
    testing.assertEqual(whyNotSave(store.rules($st), $rob, "User/rob/Notes"), "");
    testing.assertNotEqual(whyNotSave(store.rules($st), $rob, "User/ann/Notes"), "");
    testing.assertNotEqual(whyNotSave(store.rules($st), $rob, "User/robert"), "");
    testing.assertNotEqual(whyNotSave(store.rules($st), $rob, "Home"), "");
    # Others' grants add up: an editor edits there too.
    testing.assertEqual(whyNotSave(store.rules($st), editor(), "User/rob/Notes"), "");
    # A token narrows it as any grant.
    def token as Who init $rob;
    $token.scope = "read";
    testing.assertNotEqual(whyNotSave(store.rules($st), $token, "User/rob/Notes"), "");
    store.close($st);
}
