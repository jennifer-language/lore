# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

/**
 * White-box tests for `perm.j`.
 * @module perm_test
 */
use testing;

func rules() as Rules {
    def r as Rules;
    $r.grants = presets();
    $r.grants[] = Grant{
        group: "handbook-team",
        prefix: "Handbook/",
        perms: ["edit", "review", "manage"]
    };
    $r.grants[] = Grant{group: "interns", prefix: "", perms: ["propose"]};
    $r.grants[] = Grant{group: "sneaky", prefix: "Handbook/", perms: ["admin"]};
    $r.policies = {"handbook/": "required", "handbook/drafts/": "optional"};
    return $r;
}

func testPrefixes() {
    testing.assertEqual(prefix(""), "");
    testing.assertEqual(prefix(" handbook_guide/ "), "Handbook guide/");
    testing.assertEqual(prefix("handbook"), "Handbook");
    testing.assertThrowsArgs("prefix", ["a[b/"], "name");
    testing.assertEqual(prefixKey("Café/"), "cafe/");
}

func testCovers() {
    testing.assertTrue(covers("", "Anything"));
    testing.assertTrue(covers("Handbook/", "handbook/Install"));
    testing.assertTrue(covers("Handbook/", "Handbook/Drafts/"));
    testing.assertFalse(covers("Handbook/", "Handbook"));
    testing.assertFalse(covers("Handbook/", "Handbooks/X"));
    testing.assertTrue(covers("Handbook", "handbook"));
    testing.assertFalse(covers("Handbook", "Handbook/Install"));
}

func testGrantsAddUp() {
    def r as Rules init rules();
    testing.assertEqual(perms($r, [], "Home"), []);
    testing.assertEqual(perms($r, ["editors"], "Home"), ["propose", "edit"]);
    testing.assertEqual(perms($r, ["admins"], "Home"), PERMS);
    testing.assertEqual(perms($r, ["handbook-team"], "Home"), []);
    testing.assertEqual(
        perms($r, ["handbook-team", "interns"], "Handbook/X"),
        ["propose", "edit", "review", "manage"]);
    # admin counts only when granted wiki-wide.
    testing.assertEqual(perms($r, ["sneaky"], "Handbook/X"), []);
}

func testTheReviewPolicy() {
    def r as Rules init rules();
    testing.assertEqual(review($r, "Home"), "optional");
    testing.assertEqual(review($r, "Handbook/Install"), "required");
    testing.assertEqual(review($r, "Handbook/Drafts/One"), "optional");
    testing.assertTrue(maySave($r, ["editors"], "Home"));
    testing.assertFalse(maySave($r, ["editors"], "Handbook/Install"));
    testing.assertFalse(maySave($r, ["handbook-team"], "Handbook/Install"));
    testing.assertTrue(maySave($r, ["handbook-team"], "Handbook/Drafts/One"));
    testing.assertFalse(mayChange($r, ["editors"], "Handbook/Install"));
    testing.assertTrue(mayChange($r, ["handbook-team"], "Handbook/Install"));
    testing.assertTrue(mayChange($r, ["editors"], "Home"));
    testing.assertFalse(mayChange($r, ["interns"], "Home"));
}

func testWhoMayGrant() {
    def r as Rules init rules();
    testing.assertTrue(mayGrant($r, ["admins"], "", ["admin"]));
    testing.assertTrue(mayGrant($r, ["handbook-team"], "Handbook/Team/", ["edit", "review"]));
    testing.assertTrue(mayGrant($r, ["handbook-team"], "Handbook/", []));
    testing.assertFalse(mayGrant($r, ["handbook-team"], "Handbook/", ["admin"]));
    testing.assertFalse(mayGrant($r, ["handbook-team"], "", ["edit"]));
    testing.assertFalse(mayGrant($r, ["editors"], "", ["edit"]));
}

func testCheckPerms() {
    checkPerms(["edit", "review"]);
    testing.assertThrowsArgs("checkPerms", [[]], "value");
    testing.assertThrowsArgs("checkPerms", [["write"]], "value");
}

func testRolePresets() {
    testing.assertEqual(roleGroups("read"), []);
    testing.assertEqual(roleGroups("edit"), ["editors"]);
    testing.assertEqual(roleGroups("admin"), ["admins"]);
}

# An archived wiki: nobody changes a page, admins included; what is not about
# pages stays.
func testAnArchivedWikiTakesEveryWritingRight() {
    def r as Rules init rules();
    $r.archived = true;
    testing.assertEqual(perms($r, [ADMINS], "Home"), ["manage", "admin"]);
    testing.assertEqual(perms($r, [EDITORS], "Home"), []);
    testing.assertFalse(maySave($r, [ADMINS], "Home"));
    testing.assertFalse(mayChange($r, [ADMINS], "Home"));
    testing.assertFalse(holds($r, [EDITORS], "propose", "Home"));
    testing.assertTrue(holds($r, [ADMINS], "admin", ""));
    testing.assertTrue(mayGrant($r, [ADMINS], "", ["edit"]));
}
