# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1

/**
 * Who may change what: permissions granted to groups on page prefixes, and
 * the review policy per prefix. Pure: the grants, the policies and a user's
 * groups come in as values, so everything here is tested without a
 * database. Permissions cover writing only; reading is wiki-wide.
 *
 * A prefix is matched on keys (`names.key`, case- and accent-folded): a grant
 * on `Handbook/` covers `handbook/Install`, not the page `Handbook` itself;
 * `""` covers every page. Grants add up; there are no denials.
 * @module perm
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use strings;
use lists;
use maps;
import "./names.j" as names;

/** The permissions, each a word in a grant. */
export def const PERMS as list of string init ["propose", "edit", "review", "manage", "admin"];

/** The review policies. */
export def const POLICIES as list of string init ["optional", "required"];

/** The groups a fresh wiki has: the `edit` and `admin` presets. */
export def const EDITORS as string init "editors";

/** The admins' group. */
export def const ADMINS as string init "admins";

/**
 * One grant: a group's permissions on a prefix.
 * @field group {string} the group
 * @field prefix {string} the prefix as written (`Handbook/`), `""` for all
 * @field perms {list of string} the permissions, from `PERMS`
 */
export def struct Grant {
    group as string,
    prefix as string,
    perms as list of string
};

/**
 * Everything the decisions read.
 * @field grants {list of Grant} every grant
 * @field policies {map of string to string} a prefix's key to its review
 *     policy; a prefix without one inherits the longer-matching one's,
 *     `optional` at the top
 * @field archived {bool} the wiki is archived: nobody holds `propose`, `edit`
 *     or `review`, admins included; `manage` and `admin` stay (users, groups,
 *     tokens, purge)
 */
export def struct Rules {
    grants as list of Grant,
    policies as map of string to string,
    archived as bool init false
};

/** The folder of personal spaces: user NAME's is `User/NAME` and below. */
export def const USER_PAGES as string init "User/";

/** What every user holds on their personal space, without a grant. */
export def const PERSONAL as list of string init ["edit", "review", "manage"];

/**
 * The group that stands for a user's personal space: `~alice`. No real
 * group can be named so (group names start with a letter or a digit), and
 * `withSelf` adds it to a user's groups, so every check sees the space.
 * @param user {string} the user
 * @return {string} the group
 */
export func personalGroup(user as string) as string {
    return "~" + $user;
}

/**
 * A user's groups with their personal group: what every permission check
 * gets.
 * @param groups {list of string} the user's groups
 * @param user {string} the user, `""` for none
 * @return {list of string} the groups
 */
export func withSelf(groups as list of string, user as string) as list of string {
    def out as list of string init $groups;
    if ($user != "" and not lists.contains($out, personalGroup($user))) {
        $out[] = personalGroup($user);
    }
    return $out;
}

/** What an archived wiki takes from everyone: every right to change a page. */
export def const WRITING as list of string init ["propose", "edit", "review"];

/**
 * A prefix written the way grants keep it: `""`, a page name (`Handbook`),
 * or a page name and `/` for its subpages (`Handbook/`), each normalized.
 * @param raw {string} the prefix as typed
 * @return {string} the prefix
 * @throws {Error} kind "name" for a prefix that is no page name
 */
export func prefix(raw as string) as string {
    def p as string init strings.trim($raw);
    if ($p == "") {
        return "";
    }
    if (strings.endsWith($p, "/")) {
        return names.normalize($p[..len($p) - 1]) + "/";
    }
    return names.normalize($p);
}

/**
 * A prefix's key: what grants and policies are matched and stored by.
 * @param p {string} a prefix from `prefix`
 * @return {string} the key
 */
export func prefixKey(p as string) as string {
    if ($p == "") {
        return "";
    }
    if (strings.endsWith($p, "/")) {
        return names.key($p[..len($p) - 1]) + "/";
    }
    return names.key($p);
}

/**
 * Whether a prefix covers a page (or a narrower prefix).
 * @param p {string} a prefix
 * @param name {string} a page name, or a prefix
 * @return {bool} true when it does
 */
export func covers(p as string, name as string) as bool {
    def pk as string init prefixKey($p);
    if ($pk == "") {
        return true;
    }
    def nk as string init prefixKey($name);
    if (strings.endsWith($pk, "/")) {
        return strings.startsWith($nk, $pk);
    }
    # A prefix without `/` is one page.
    return $nk == $pk;
}

/**
 * Check a list of permissions.
 * @param perms {list of string} the permissions
 * @throws {Error} kind "value" for an empty list or an unknown permission
 */
export func checkPerms(perms as list of string) as null {
    if (len($perms) == 0) {
        throw Error{kind: "value", message: "a grant needs at least one permission"};
    }
    for (def p in $perms) {
        if (not lists.contains(PERMS, $p)) {
            throw Error{
                kind: "value",
                message: "\"" + $p + "\" is no permission; use " + strings.join(PERMS, ", ")
            };
        }
    }
}

# implied is a permission with those it includes: admin is everything, edit
# includes propose.
func implied(p as string) as list of string {
    match ($p) {
        when "admin" { return PERMS; }
        when "edit" { return ["edit", "propose"]; }
        else { return [$p]; }
    }
}

/**
 * What a member of `groups` may do on a page (or a prefix).
 * @param r {Rules} the rules
 * @param groups {list of string} the user's groups
 * @param name {string} a page name or a prefix
 * @return {list of string} the permissions, in `PERMS` order
 */
export func perms(r as Rules, groups as list of string, name as string) as list of string {
    def have as map of string to bool;
    # A personal space: `~alice` holds PERSONAL on User/alice and below.
    for (def g in $groups) {
        if (not strings.startsWith($g, "~")) {
            continue;
        }
        def space as string init prefix(USER_PAGES + $g[1..]);
        if (covers($space, $name) or covers($space + "/", $name)) {
            for (def p in PERSONAL) {
                for (def q in implied($p)) {
                    $have[$q] = true;
                }
            }
        }
    }
    for (def g in $r.grants) {
        if (not lists.contains($groups, $g.group) or not covers($g.prefix, $name)) {
            continue;
        }
        # admin counts only wiki-wide.
        if (lists.contains($g.perms, "admin") and $g.prefix != "") {
            continue;
        }
        for (def p in $g.perms) {
            for (def q in implied($p)) {
                $have[$q] = true;
            }
        }
    }
    def out as list of string;
    for (def p in PERMS) {
        if (maps.has($have, $p) and not ($r.archived and lists.contains(WRITING, $p))) {
            $out[] = $p;
        }
    }
    return $out;
}

/**
 * Whether a member of `groups` holds `perm` on a page.
 * @param r {Rules} the rules
 * @param groups {list of string} the user's groups
 * @param perm {string} one of `PERMS`
 * @param name {string} a page name or a prefix
 * @return {bool} true when they do
 */
export func holds(r as Rules, groups as list of string, perm as string, name as string) as bool {
    return lists.contains(perms($r, $groups, $name), $perm);
}

/**
 * The review policy of a page: the one set on the longest prefix covering
 * it, `optional` when none is.
 * @param r {Rules} the rules
 * @param name {string} a page name or a prefix
 * @return {string} `optional` or `required`
 */
export func review(r as Rules, name as string) as string {
    def best as string init "";
    def found as bool init false;
    for (def k in $r.policies) {
        if (covers($k, $name) and (not $found or len($k) > len($best))) {
            $best = $k;
            $found = true;
        }
    }
    if (not $found) {
        return "optional";
    }
    return $r.policies[$best];
}

/**
 * Whether a member of `groups` may save a page directly: `edit`, where review
 * is optional. Where it is required every change is a proposal.
 * @param r {Rules} the rules
 * @param groups {list of string} the user's groups
 * @param name {string} the page
 * @return {bool} true when they may
 */
export func maySave(r as Rules, groups as list of string, name as string) as bool {
    return review($r, $name) == "optional" and holds($r, $groups, "edit", $name);
}

/**
 * Whether a member of `groups` may move, delete or restore a page: `edit`
 * where review is optional, `review` where it is required.
 * @param r {Rules} the rules
 * @param groups {list of string} the user's groups
 * @param name {string} the page
 * @return {bool} true when they may
 */
export func mayChange(r as Rules, groups as list of string, name as string) as bool {
    if (review($r, $name) == "required") {
        return holds($r, $groups, "review", $name);
    }
    return holds($r, $groups, "edit", $name);
}

/**
 * Whether a member of `groups` may grant `perms` on a prefix, or set its
 * policy: an admin always; a manager of a covering prefix for permissions
 * they hold there, `admin` never.
 * @param r {Rules} the rules
 * @param groups {list of string} the user's groups
 * @param p {string} the prefix
 * @param perms {list of string} what would be granted, `[]` for a policy
 * @return {bool} true when they may
 */
export func mayGrant(
    r as Rules,
    groups as list of string,
    p as string,
    perms as list of string) as bool {
    def own as list of string init perms($r, $groups, $p);
    if (lists.contains($own, "admin")) {
        return true;
    }
    if (not lists.contains($own, "manage") or lists.contains($perms, "admin")) {
        return false;
    }
    for (def q in $perms) {
        if (not lists.contains($own, $q)) {
            return false;
        }
    }
    return true;
}

/**
 * The grants of a fresh wiki, and of a wiki migrated from roles: `editors`
 * edit everything, `admins` are admins.
 * @return {list of Grant} the grants
 */
export func presets() as list of Grant {
    return [
        Grant{group: EDITORS, prefix: "", perms: ["edit"]},
        Grant{group: ADMINS, prefix: "", perms: ["admin"]}
    ];
}

/**
 * The groups a preset role puts a user in.
 * @param role {string} `read`, `edit` or `admin`
 * @return {list of string} the groups
 */
export func roleGroups(role as string) as list of string {
    match ($role) {
        when "admin" { return [ADMINS]; }
        when "edit" { return [EDITORS]; }
        else { return []; }
    }
}
