# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0
# pragma-jennifer-capability: sql

/**
 * Every edit, for the browser now and the API later: a save from a text, a
 * restore, a move and a delete, and the changes to groups, grants and review
 * policies. Each asks `perm` whether the user may, then checks the names
 * and the base revision before `store` writes it in one transaction. A
 * refusal is kind "forbidden". The command line and the importer write
 * through `store` directly: whoever runs them owns the database.
 * @module ops
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
import "doctree.j" as doctree;
import "./names.j" as names;
import "./markup.j" as markup;
import "./links.j" as links;
import "./rewrite.j" as rewrite;
import "./files.j" as files;
import "./store.j" as store;
import "./perm.j" as perm;
import "./auth.j" as auth;

use strings;
use lists;
use regex;
use maps;

/**
 * Who acts.
 * @field user {string} the user
 * @field groups {list of string} their groups
 * @field via {string} how: `web`, an API token's name
 * @field scope {string} an API token's scope: it narrows the user's
 *     permissions to `auth.scopePerms`; `""` for the browser (no narrowing)
 * @field prefix {string} an API token's prefix: it writes only pages under
 *     it; `""` for all
 */
export def struct Who {
    user as string,
    groups as list of string,
    via as string,
    scope as string init "",
    prefix as string init ""
};

/**
 * Whether `who` holds `need` on a page: their groups grant it, and an API
 * token's scope lets it through and its prefix covers the page.
 * @param r {perm.Rules} the rules
 * @param who {Who} the user, or a token of theirs
 * @param need {string} a permission
 * @param name {string} a page name or a prefix
 * @return {bool} true when they do
 */
export func held(r as perm.Rules, who as Who, need as string, name as string) as bool {
    if (not perm.holds($r, $who.groups, $need, $name)) {
        return false;
    }
    if ($who.scope != "" and not lists.contains(auth.scopePerms($who.scope), $need)) {
        return false;
    }
    if ($who.prefix != "" and $need != "admin" and not perm.covers($who.prefix, $name)) {
        return false;
    }
    return true;
}

# maySave is perm.maySave, narrowed by a token.
func maySave(r as perm.Rules, who as Who, name as string) as bool {
    return perm.review($r, $name) == "optional" and held($r, $who, "edit", $name);
}

# mayChange is perm.mayChange, narrowed by a token.
func mayChange(r as perm.Rules, who as Who, name as string) as bool {
    if (perm.review($r, $name) == "required") {
        return held($r, $who, "review", $name);
    }
    return held($r, $who, "edit", $name);
}

# mayGrant is perm.mayGrant, for a token only with the admin scope.
func mayGrant(r as perm.Rules, who as Who, p as string, perms as list of string) as bool {
    if ($who.scope != "" and $who.scope != "admin") {
        return false;
    }
    return perm.mayGrant($r, $who.groups, $p, $perms);
}

func forbid(message as string) as null {
    throw Error{kind: "forbidden", message: $message};
}

/**
 * Why a user may not save a page directly, `""` when they may.
 * @param r {perm.Rules} the rules
 * @param who {Who} the user
 * @param name {string} the page
 * @return {string} the reason, one sentence
 */
export func whyNotSave(r as perm.Rules, who as Who, name as string) as string {
    if (maySave($r, $who, $name)) {
        return "";
    }
    if ($r.archived) {
        return ARCHIVED;
    }
    if (perm.review($r, $name) == "required" and held($r, $who, "propose", $name)) {
        return "Changes to " + $name + " need a review: save a draft and ask for one.";
    }
    return "You may not edit " + $name + ".";
}

/**
 * Why a user may not move, delete or restore a page, `""` when they may.
 * @param r {perm.Rules} the rules
 * @param who {Who} the user
 * @param name {string} the page
 * @return {string} the reason, one sentence
 */
export func whyNotChange(r as perm.Rules, who as Who, name as string) as string {
    if (mayChange($r, $who, $name)) {
        return "";
    }
    if ($r.archived) {
        return ARCHIVED;
    }
    if (perm.review($r, $name) == "required") {
        return "Moving, deleting and restoring " + $name + " needs the review permission.";
    }
    return "You may not move, delete or restore " + $name + ".";
}

/** Why nothing can be changed in an archived wiki. */
export def const ARCHIVED as string init "The wiki is archived: it can be read, not changed.";

# frozen refuses any write to a page or a proposal in an archived wiki, with
# the reason readers are shown.
func frozen(st as store.Store) as null {
    if ($st.archived) {
        forbid(ARCHIVED);
    }
}

func act(who as Who, comment as string, base as int) as store.Act {
    return store.Act{author: $who.user, via: $who.via, comment: $comment, baseRev: $base};
}

/**
 * Save a text as a page's new revision, as `who` (who must be allowed to).
 * @param st {store.Store} the store
 * @param who {Who} who saves
 * @param name {string} the page, normalized
 * @param format {string} the text's format
 * @param body {string} the text
 * @param comment {string} the edit comment
 * @param base {int} the revision edited, 0 for a new page
 * @return {store.Saved} the new revision
 * @throws {Error} kind "forbidden" when they may not, "conflict" when
 *     someone saved first
 */
export func save(
    st as store.Store,
    who as Who,
    name as string,
    format as string,
    body as string,
    comment as string,
    base as int) as store.Saved {
    def why as string init whyNotSave(store.rules($st), $who, $name);
    if ($why != "") {
        forbid($why);
    }
    return saveText($st, $name, $format, $body, act($who, $comment, $base));
}

/**
 * Save a text as a page's new revision, unchecked: its title and links come
 * from the parsed text.
 * @param st {store.Store} the store
 * @param name {string} the page, normalized
 * @param format {string} the text's format
 * @param body {string} the text
 * @param a {store.Act} who, how, the comment and the base revision (0 for a
 *     new page)
 * @return {store.Saved} the new revision
 * @throws {Error} kind "conflict" when someone saved first
 */
export func saveText(
    st as store.Store,
    name as string,
    format as string,
    body as string,
    a as store.Act) as store.Saved {
    def tree as doctree.Node init markup.parsePage($format, $body, $name);
    return store.save(
        $st,
        store.Save{
            name: $name,
            format: $format,
            body: $body,
            title: markup.title($tree, $name),
            links: links.targets($tree),
            author: $a.author,
            via: $a.via,
            comment: $a.comment,
            baseRev: $a.baseRev
        });
}

/**
 * Restore an old revision: its text and format saved as a new revision (a
 * deleted page comes back).
 * @param st {store.Store} the store
 * @param who {Who} who restores
 * @param name {string} the page
 * @param rev {int} the revision to restore
 * @param base {int} the current revision, as the user saw it
 * @return {store.Saved} the new revision
 * @throws {Error} kind "forbidden" when they may not, "notfound" for no such
 *     revision, "value" when the revision is the current text already,
 *     "conflict" when someone saved first
 */
export func restore(
    st as store.Store,
    who as Who,
    name as string,
    rev as int,
    base as int) as store.Saved {
    def why as string init whyNotChange(store.rules($st), $who, $name);
    if ($why != "") {
        forbid($why);
    }
    def a as store.Act init act($who, "", $base);
    def old as store.Revision init store.revision($st, $name, $rev);
    def p as store.Page init store.page($st, $name);
    if ($p.redirectTo != "") {
        throw Error{kind: "value", message: $name + " is a redirect; edit it instead"};
    }
    def cur as store.Revision init store.revision($st, $name, $p.rev);
    if (not $p.deleted and $cur.body == $old.body and $cur.format == $old.format) {
        throw Error{kind: "value", message: "revision {$rev} is the current text already"};
    }
    if ($old.purged) {
        throw Error{
            kind: "value",
            message: "revision {$rev} was purged: it has no text to restore"
        };
    }
    if ($old.body == "") {
        throw Error{kind: "value", message: "revision {$rev} has no text to restore"};
    }
    $a.comment = "restored revision {$rev}";
    return saveText($st, $name, $old.format, $old.body, $a);
}

/**
 * Move a page to a new name; the old one becomes a redirect. The user must
 * be allowed to change the page under both names.
 * @param st {store.Store} the store
 * @param who {Who} who moves
 * @param name {string} the page
 * @param raw {string} the new name as typed
 * @param comment {string} why
 * @param base {int} the revision the user saw
 * @return {store.Saved} the moved page's new revision
 * @throws {Error} kind "forbidden" when they may not, "name" for a new name
 *     that is no page name, "value", "notfound" and "conflict" as
 *     `store.move`
 */
export func move(
    st as store.Store,
    who as Who,
    name as string,
    raw as string,
    comment as string,
    base as int) as store.Saved {
    return moveWith($st, $who, $name, $raw, $comment, $base, MoveOptions{}).saved;
}

/**
 * How a move goes.
 * @field subpages {bool} the pages under `NAME/` move with it
 * @field rewriteLinks {bool} the links to the moved pages, on other pages,
 *     are changed to the new names (on the pages the user may save; the rest
 *     keep working through the redirects)
 */
export def struct MoveOptions {
    subpages as bool init false,
    rewriteLinks as bool init false
};

/**
 * What a move did.
 * @field saved {store.Saved} the page's new revision, the last change id
 * @field moved {list of string} the old names, the page first
 * @field rewritten {list of string} the other pages whose links changed
 * @field skipped {list of string} the pages whose links stay as they were:
 *     the user may not save them, or their links could not be rewritten
 *     safely (the redirects keep them working)
 */
export def struct Moved {
    saved as store.Saved,
    moved as list of string,
    rewritten as list of string,
    skipped as list of string
};

/**
 * Move a page, and with `subpages` its folder, in one transaction. The user
 * must be allowed to change every page under both names. A moved page's
 * relative links keep their targets: rewritten from its new name where the
 * target did not move with it. With `rewriteLinks` the links to the moved
 * pages from other pages change too.
 * @param st {store.Store} the store
 * @param who {Who} who moves
 * @param name {string} the page
 * @param raw {string} the new name as typed
 * @param comment {string} why
 * @param base {int} the revision of the page the user saw
 * @param o {MoveOptions} subpages, links
 * @return {Moved} what moved and what was rewritten
 * @throws {Error} kind "forbidden" when they may not, "name" for a new name
 *     that is no page name, "value" for a move into its own folder, and as
 *     `store.moveAll`
 */
export func moveWith(
    st as store.Store,
    who as Who,
    name as string,
    raw as string,
    comment as string,
    base as int,
    o as MoveOptions) as Moved {
    frozen($st);
    if (not names.isValid($raw)) {
        throw Error{kind: "name", message: "\"" + $raw + "\" is no page name"};
    }
    def target as string init names.normalize($raw);
    def nk as string init names.key($name);
    def tk as string init names.key($target);
    if ($o.subpages and $nk != $tk and
        (strings.startsWith($tk, $nk + "/") or strings.startsWith($nk, $tk + "/"))) {
        throw Error{
            kind: "value",
            message: "a folder cannot move into itself, nor out onto its parent"
        };
    }
    # The pages that move, old name to new, the page first.
    def moving as map of string to string init {$name: $target};
    def order as list of string init [$name];
    if ($o.subpages) {
        for (def p in store.pagesUnder($st, $name)) {
            if ($p == $name) {
                continue;
            }
            def pg as store.Page init store.page($st, $p);
            if ($pg.deleted or $pg.redirectTo != "") {
                continue;
            }
            $moving[$p] = $target + $p[len($name)..];
            $order[] = $p;
        }
    }
    def r as perm.Rules init store.rules($st);
    for (def p in $order) {
        for (def n in [$p, $moving[$p]]) {
            def why as string init whyNotChange($r, $who, $n);
            if ($why != "") {
                forbid($why);
            }
        }
    }
    def out as Moved;
    $out.moved = $order;
    def a as store.Act init act($who, $comment, $base);
    def moves as list of store.Move;
    for (def p in $order) {
        def pg as store.Page init store.page($st, $p);
        def baseRev as int init $pg.rev;
        if ($p == $name) {
            $baseRev = $base;
        }
        def m as store.Move init store.Move{from: $p, target: $moving[$p], baseRev: $baseRev};
        def rev as store.Revision init store.revision($st, $p, $pg.rev);
        def rw as rewrite.Rewritten init rewrite.rewrite(
            $rev.format,
            $rev.body,
            movedLink($p, $moving[$p], $moving, $o.rewriteLinks));
        if (not $rw.ok) {
            $out.skipped[] = $p;
        }
        # Its relative links now read from the new name: its link rows are
        # computed again, whether or not its text changed.
        $m.rewritten = true;
        $m.body = $rw.text;
        $m.links = links.targets(markup.parsePage($rev.format, $rw.text, $moving[$p]));
        $moves[] = $m;
    }
    def saves as list of store.Save;
    if ($o.rewriteLinks) {
        def linking as list of string;
        for (def p in $order) {
            for (def l in store.linkingTo($st, $p)) {
                if (not maps.has($moving, $l) and not lists.contains($linking, $l)) {
                    $linking[] = $l;
                }
            }
        }
        for (def l in $linking) {
            def lp as store.Page init store.page($st, $l);
            if (not maySave($r, $who, $l) or $lp.deleted) {
                $out.skipped[] = $l;
                continue;
            }
            def rev as store.Revision init store.revision($st, $l, $lp.rev);
            def rw as rewrite.Rewritten init rewrite.rewrite(
                $rev.format,
                $rev.body,
                movedLink($l, $l, $moving, true));
            if (not $rw.ok) {
                $out.skipped[] = $l;
                continue;
            }
            if ($rw.changed == 0) {
                continue;
            }
            def tree as doctree.Node init markup.parsePage($rev.format, $rw.text, $l);
            $saves[] = store.Save{
                name: $l,
                format: $rev.format,
                body: $rw.text,
                title: markup.title($tree, $l),
                links: links.targets($tree),
                author: $who.user,
                via: $who.via,
                comment: "links to " + $target + " (moved from " + $name + ")",
                baseRev: $lp.rev
            };
            $out.rewritten[] = $l;
        }
    }
    $out.saved = store.moveAll($st, $moves, $saves, $a);
    return $out;
}

# movedLink is the rewriter's function for a link on page `old` (called
# `fresh` after the move): a relative target keeps pointing where it did,
# written from the new name; an absolute one changes only when `absolute`
# asks and its page moves.
func movedLink(
    old as string,
    fresh as string,
    moving as map of string to string,
    absolute as bool) as func(string) as string {
    return func(written as string) as string {
        if (not names.isPageUrl($written)) {
            return $written;
        }
        def t as names.Target init names.target($written);
        def frag as string init "";
        if ($t.fragment != "") {
            $frag = "#" + $t.fragment;
        }
        if (links.isRelative($written)) {
            def was as string init links.resolveName($old, $t.name);
            if ($was == "" or not names.isValid($was)) {
                return $written;
            }
            $was = names.normalize($was);
            def now as string init $was;
            if (maps.has($moving, $was)) {
                $now = $moving[$was];
            }
            def reads as string init links.resolveName($fresh, $t.name);
            if ($reads != "" and names.isValid($reads) and names.normalize($reads) == $now) {
                return $written;
            }
            return links.relativeName($fresh, $now) + $frag;
        }
        if (not $absolute or not names.isValid($t.name)) {
            return $written;
        }
        def n as string init names.normalize($t.name);
        if (not maps.has($moving, $n)) {
            return $written;
        }
        return names.slug($moving[$n]) + $frag;
    };
}

/**
 * Store an uploaded file as a new revision of its file page, the user allowed
 * to save there. The page's name is the file's; its extension gives the
 * type. An image must be what its extension says.
 * @param st {store.Store} the store
 * @param who {Who} who uploads
 * @param name {string} the file page, normalized
 * @param data {bytes} the file
 * @param comment {string} the revision's comment
 * @param base {int} the page's revision the user saw, 0 for a new file
 * @param maxBytes {int} the largest file taken
 * @param strip {bool} whether a JPEG's or PNG's metadata is dropped
 * @return {store.Saved} the new revision
 * @throws {Error} kind "forbidden" when they may not, "value" for a file
 *     `files.check` refuses or a page that is no file page, "conflict" as
 *     `store.save`
 */
export func upload(
    st as store.Store,
    who as Who,
    name as string,
    data as bytes,
    comment as string,
    base as int,
    maxBytes as int,
    strip as bool) as store.Saved {
    frozen($st);
    def why as string init whyNotSave(store.rules($st), $who, $name);
    if ($why != "") {
        forbid($why);
    }
    if ($base > 0 and not store.isFile($st, $name)) {
        throw Error{
            kind: "value",
            message: $name + " is a page, not a file: upload under another name"
        };
    }
    def c as files.Checked init files.check($name, $data, $maxBytes, $strip);
    def note as string init $comment;
    if ($note == "") {
        $note = "uploaded, {len($c.data)} bytes";
    }
    return store.addFile(
        $st,
        store.Upload{
            name: $name,
            contentType: $c.contentType,
            data: $c.data,
            width: $c.width,
            height: $c.height,
            author: $who.user,
            via: $who.via,
            comment: $note,
            baseRev: $base
        });
}

/**
 * Delete a page.
 * @param st {store.Store} the store
 * @param who {Who} who deletes
 * @param name {string} the page
 * @param comment {string} why
 * @param base {int} the revision the user saw
 * @return {store.Saved} the deleting revision
 * @throws {Error} kind "forbidden" when they may not, "notfound" and
 *     "conflict" as `store.remove`
 */
export func remove(
    st as store.Store,
    who as Who,
    name as string,
    comment as string,
    base as int) as store.Saved {
    def why as string init whyNotChange(store.rules($st), $who, $name);
    if ($why != "") {
        forbid($why);
    }
    return store.remove($st, $name, act($who, $comment, $base));
}

# --- groups, grants and policies -------------------------------------------------

func mustAdmin(st as store.Store, who as Who) as null {
    if (not held(store.rules($st), $who, "admin", "")) {
        forbid("Only admins change groups.");
    }
}

/**
 * Add a group (admins only).
 * @param st {store.Store} the store
 * @param who {Who} who acts
 * @param name {string} the group: lower-case letters, digits, `.`, `_`, `-`
 * @param description {string} what it is for
 */
export func addGroup(st as store.Store, who as Who, name as string, description as string) as null {
    mustAdmin($st, $who);
    checkGroupName($name);
    store.addGroup($st, $name, $description);
}

/**
 * Check a new group's name: a user name's shape.
 * @param name {string} the name
 * @throws {Error} kind "value" when it is not one
 */
export func checkGroupName(name as string) as null {
    if (not regex.matches('^[a-z0-9][a-z0-9._-]{0,63}$', $name)) {
        throw Error{
            kind: "value",
            message: "\"" + $name + "\" is not a group name: lower-case letters, digits, " +
                "'.', '_' and '-', 64 at most"
        };
    }
}

/**
 * Remove a group (admins only).
 * @param st {store.Store} the store
 * @param who {Who} who acts
 * @param name {string} the group
 */
export func removeGroup(st as store.Store, who as Who, name as string) as null {
    mustAdmin($st, $who);
    store.removeGroup($st, $name);
}

/**
 * Put a user in a group, or take them out (admins only).
 * @param st {store.Store} the store
 * @param who {Who} who acts
 * @param group {string} the group
 * @param user {string} the user
 * @param member {bool} true to add, false to remove
 */
export func setMember(
    st as store.Store,
    who as Who,
    group as string,
    user as string,
    member as bool) as null {
    mustAdmin($st, $who);
    if ($member) {
        store.addMember($st, $group, $user);
    } else {
        store.removeMember($st, $group, $user);
    }
}

/**
 * Grant a group permissions on a prefix: an admin, or a manager of the
 * prefix granting permissions they hold there.
 * @param st {store.Store} the store
 * @param who {Who} who acts
 * @param group {string} the group
 * @param raw {string} the prefix as typed
 * @param perms {list of string} the permissions
 */
export func grant(
    st as store.Store,
    who as Who,
    group as string,
    raw as string,
    perms as list of string) as null {
    def p as string init perm.prefix($raw);
    perm.checkPerms($perms);
    if (not mayGrant(store.rules($st), $who, $p, $perms)) {
        forbid("You may not grant " + strings.join($perms, ", ") + " on \"" + $p + "\".");
    }
    store.grant($st, $group, $p, $perms);
}

/**
 * Take back a group's grant on a prefix: an admin, or a manager of the
 * prefix holding every permission the grant gives.
 * @param st {store.Store} the store
 * @param who {Who} who acts
 * @param group {string} the group
 * @param raw {string} the prefix as typed
 */
export func revoke(st as store.Store, who as Who, group as string, raw as string) as null {
    def p as string init perm.prefix($raw);
    def r as perm.Rules init store.rules($st);
    def given as list of string;
    for (def g in $r.grants) {
        if ($g.group == $group and perm.prefixKey($g.prefix) == perm.prefixKey($p)) {
            $given = $g.perms;
        }
    }
    if (not mayGrant($r, $who, $p, $given)) {
        forbid("You may not change the grants on \"" + $p + "\".");
    }
    store.revoke($st, $group, $p);
}

/**
 * Set a prefix's review policy: an admin, or a manager of the prefix.
 * @param st {store.Store} the store
 * @param who {Who} who acts
 * @param raw {string} the prefix as typed
 * @param review {string} `optional`, `required` or `inherit`
 */
export func setPolicy(st as store.Store, who as Who, raw as string, review as string) as null {
    def p as string init perm.prefix($raw);
    if (not mayGrant(store.rules($st), $who, $p, [])) {
        forbid("You may not set the review policy of \"" + $p + "\".");
    }
    store.setPolicy($st, $p, $review);
}

# --- proposals -------------------------------------------------------------------

/**
 * Whether a user may see a proposal: its owner; while it is in review, the
 * users with `review` on its page (admins among them). A draft is its
 * owner's alone.
 * @param r {perm.Rules} the rules
 * @param who {Who} the user
 * @param p {store.Proposal} the proposal
 * @return {bool} true when they may
 */
export func maySee(r as perm.Rules, who as Who, p as store.Proposal) as bool {
    if ($who.user == $p.owner) {
        return true;
    }
    return $p.state == "review" and held($r, $who, "review", $p.page);
}

/**
 * Whether a user may change a proposal's text: its owner, or, while it is in
 * review, a reviewer of its page.
 * @param r {perm.Rules} the rules
 * @param who {Who} the user
 * @param p {store.Proposal} the proposal
 * @return {bool} true when they may
 */
export func mayEditProposal(r as perm.Rules, who as Who, p as store.Proposal) as bool {
    if ($who.user == $p.owner) {
        return true;
    }
    return $p.state == "review" and held($r, $who, "review", $p.page);
}

/**
 * Whether a user may publish a proposal: its owner where they could save
 * the page directly; else a reviewer of the page other than the owner, once
 * it is in review.
 * @param r {perm.Rules} the rules
 * @param who {Who} the user
 * @param p {store.Proposal} the proposal
 * @return {bool} true when they may
 */
export func mayPublish(r as perm.Rules, who as Who, p as store.Proposal) as bool {
    if ($who.user == $p.owner) {
        return maySave($r, $who, $p.page);
    }
    return $p.state == "review" and held($r, $who, "review", $p.page);
}

# visible is a proposal the user may see; a hidden one is "notfound", so its
# existence is not given away.
func visible(st as store.Store, who as Who, id as int) as store.Proposal {
    def p as store.Proposal init store.proposal($st, $id);
    if (not maySee(store.rules($st), $who, $p)) {
        throw Error{kind: "notfound", message: "no proposal {$id}"};
    }
    return $p;
}

/**
 * Save a user's draft of a page: their proposal for it, made now from
 * revision `base` if they have none (its base then stays).
 * @param st {store.Store} the store
 * @param who {Who} the user
 * @param name {string} the page
 * @param format {string} the text's format
 * @param body {string} the text
 * @param comment {string} the edit comment
 * @param base {int} the revision the text was edited from, 0 for a new page
 * @return {int} the proposal's id
 * @throws {Error} kind "forbidden" without `propose` on the page
 */
export func draft(
    st as store.Store,
    who as Who,
    name as string,
    format as string,
    body as string,
    comment as string,
    base as int) as int {
    frozen($st);
    if (not held(store.rules($st), $who, "propose", $name)) {
        forbid("You may not propose changes to " + $name + ".");
    }
    def id as int init store.proposalOf($st, $name, $who.user);
    if ($id != 0) {
        store.editProposal($st, $id, $who.user, $format, $body, $comment);
        return $id;
    }
    return store.addProposal(
        $st,
        store.Proposal{
            id: 0,
            page: $name,
            owner: $who.user,
            baseRev: $base,
            format: $format,
            body: $body,
            comment: $comment,
            state: "draft",
            editors: [],
            createdAt: "",
            updatedAt: ""
        });
}

/**
 * Save a proposal's text: its owner's work, or a reviewer's proofreading.
 * @param st {store.Store} the store
 * @param who {Who} the user
 * @param id {int} the proposal
 * @param format {string} the text's format
 * @param body {string} the text
 * @param comment {string} the edit comment
 * @throws {Error} kind "notfound" for a proposal they may not see,
 *     "forbidden" for one they may not change
 */
export func editProposal(
    st as store.Store,
    who as Who,
    id as int,
    format as string,
    body as string,
    comment as string) as null {
    frozen($st);
    def p as store.Proposal init visible($st, $who, $id);
    if (not mayEditProposal(store.rules($st), $who, $p)) {
        forbid("You may not change this proposal.");
    }
    store.editProposal($st, $id, $who.user, $format, $body, $comment);
}

/**
 * Ask for a draft's review, or withdraw it from review: its owner only.
 * @param st {store.Store} the store
 * @param who {Who} the user
 * @param id {int} the proposal
 * @param review {bool} true to ask for review, false to withdraw
 */
export func setReview(st as store.Store, who as Who, id as int, review as bool) as null {
    frozen($st);
    def p as store.Proposal init visible($st, $who, $id);
    if ($p.owner != $who.user) {
        forbid("Only its author asks for a proposal's review or withdraws it.");
    }
    def state as string init "draft";
    if ($review) {
        $state = "review";
    }
    store.setProposalState($st, $id, $state);
}

/**
 * Take the page's current revision as a proposal's base, keeping its text:
 * what its owner or a reviewer does after comparing the two.
 * @param st {store.Store} the store
 * @param who {Who} the user
 * @param id {int} the proposal
 * @return {int} the new base
 */
export func rebase(st as store.Store, who as Who, id as int) as int {
    frozen($st);
    def p as store.Proposal init visible($st, $who, $id);
    if (not mayEditProposal(store.rules($st), $who, $p)) {
        forbid("You may not change this proposal.");
    }
    def base as int init 0;
    if (store.hasPage($st, $p.page)) {
        $base = store.page($st, $p.page).rev;
    }
    store.rebaseProposal($st, $id, $base);
    return $base;
}

/**
 * The comment of the revision a proposal becomes: its own, then the
 * reviewer and the others who changed it.
 * @param p {store.Proposal} the proposal
 * @param publisher {string} who publishes it
 * @return {string} the comment
 */
export func publishedComment(p as store.Proposal, publisher as string) as string {
    def parts as list of string;
    if ($p.comment != "") {
        $parts[] = $p.comment;
    }
    if ($publisher != $p.owner) {
        $parts[] = "reviewed by " + $publisher;
    }
    def others as list of string;
    for (def e in $p.editors) {
        if ($e != $publisher) {
            $others[] = $e;
        }
    }
    if (len($others) > 0) {
        $parts[] = "changes by " + strings.join($others, ", ");
    }
    return strings.join($parts, "; ");
}

/**
 * Publish a proposal: its text saved as a revision by its owner, through the
 * same compare-and-set as every save, from the proposal's base; then the
 * proposal is gone.
 * @param st {store.Store} the store
 * @param who {Who} who publishes (see `mayPublish`)
 * @param id {int} the proposal
 * @return {store.Saved} the new revision
 * @throws {Error} kind "forbidden" when they may not, "conflict" when the
 *     page changed since the proposal's base (nothing is saved, the proposal
 *     stays), "value" for an empty text
 */
export func publish(st as store.Store, who as Who, id as int) as store.Saved {
    frozen($st);
    def p as store.Proposal init visible($st, $who, $id);
    if (not mayPublish(store.rules($st), $who, $p)) {
        if ($p.owner == $who.user) {
            forbid("Changes to " + $p.page + " need a review: ask for one.");
        }
        forbid("You may not publish this proposal.");
    }
    if (strings.trim($p.body) == "") {
        throw Error{kind: "value", message: "the proposal has no text"};
    }
    def saved as store.Saved init saveText(
        $st,
        $p.page,
        $p.format,
        $p.body,
        store.Act{
            author: $p.owner,
            via: $who.via,
            comment: publishedComment($p, $who.user),
            baseRev: $p.baseRev
        });
    store.removeProposal($st, $id);
    return $saved;
}

/**
 * Give a proposal up: its owner, or an admin (once it is in review, the only
 * state an admin sees).
 * @param st {store.Store} the store
 * @param who {Who} the user
 * @param id {int} the proposal
 */
export func discard(st as store.Store, who as Who, id as int) as null {
    def p as store.Proposal init visible($st, $who, $id);
    if ($p.owner != $who.user and not held(store.rules($st), $who, "admin", "")) {
        forbid("Only its author discards a proposal.");
    }
    store.removeProposal($st, $id);
}

/**
 * The proposals waiting for a user's review: in review, on pages they
 * review, by others.
 * @param st {store.Store} the store
 * @param who {Who} the user
 * @return {list of store.Proposal} the proposals
 */
export func toReview(st as store.Store, who as Who) as list of store.Proposal {
    def r as perm.Rules init store.rules($st);
    def out as list of store.Proposal;
    for (def p in store.proposals($st, "", "")) {
        if ($p.owner != $who.user and held($r, $who, "review", $p.page)) {
            $out[] = $p;
        }
    }
    return $out;
}

/**
 * A proposal the user may see.
 * @param st {store.Store} the store
 * @param who {Who} the user
 * @param id {int} the proposal
 * @return {store.Proposal} the proposal
 * @throws {Error} kind "notfound" for none, or one they may not see
 */
export func see(st as store.Store, who as Who, id as int) as store.Proposal {
    return visible($st, $who, $id);
}
