# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1

/**
 * Who a reader is, in `static` mode: user names and roles, passwords (the
 * rules from `password`, the hashes from `crypto`), sessions (`session` over
 * a `kvstore`) and the sign-in lock-out (`ratelimit`).
 *
 * A session holds the signed-in user's name and the secret its CSRF tokens
 * are signed with; who the user is and what they may do is read from the
 * database on every request, so removing a user or changing a role takes
 * effect at once. Sessions and the lock-out are per process.
 * @module auth
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use strings;
use lists;
use regex;
use crypto;
use encoding;
use json;
use uuid;
import "password.j" as password;
import "session.j" as session;
import "kvstore.j" as kvstore;
import "ratelimit.j" as ratelimit;

/** The preset roles of `lore user add --role`: no group, `editors` or `admins`. */
export def const ROLES as list of string init ["read", "edit", "admin"];

/** What a user name may be: lower-case letters, digits, `.`, `_`, `-`. */
export def const NAME_PATTERN as string init '^[a-z0-9][a-z0-9._-]{0,63}$';

/** How long an idle session lasts, in seconds (a week). */
export def const SESSION_TTL as int init 604800;

/**
 * The start of a hash made with today's parameters: a hash that starts
 * otherwise is made again at the next sign-in.
 */
export def const HASH_PREFIX as string init '$argon2id$v=19$m=65536,t=3,p=4$';

/** Failed sign-ins allowed per user, and per address, in `LOCK_WINDOW`. */
export def const LOCK_PER_USER as int init 5;

/** Failed sign-ins allowed per address in `LOCK_WINDOW`. */
export def const LOCK_PER_ADDRESS as int init 30;

/** The lock-out's window, in seconds. */
export def const LOCK_WINDOW as int init 900;

/** Password-strength requests allowed per address and minute. */
export def const STRENGTH_PER_MINUTE as int init 60;

/** Searches allowed per reader (a user, or an address) and minute. */
export def const SEARCH_PER_MINUTE as int init 60;

/** PDF, DOCX and ODT downloads allowed per reader and minute. */
export def const DOCUMENTS_PER_MINUTE as int init 10;

/**
 * The sessions and the limits of one lore process.
 * @field sessions {kvstore.Store} the sessions
 * @field perUser {ratelimit.Limiter} failed sign-ins per user
 * @field perAddress {ratelimit.Limiter} failed sign-ins per address
 * @field strength {ratelimit.Limiter} password-strength requests per address
 * @field searches {ratelimit.Limiter} searches per reader
 * @field documents {ratelimit.Limiter} document downloads per reader
 * @field dummyHash {string} a hash checked when the user does not exist, so a
 *     wrong name takes as long as a wrong password
 * @field limits {Limits} the rate limits in force, every field set
 */
export def struct Auth {
    sessions as kvstore.Store,
    perUser as ratelimit.Limiter,
    perAddress as ratelimit.Limiter,
    strength as ratelimit.Limiter,
    searches as ratelimit.Limiter,
    documents as ratelimit.Limiter,
    dummyHash as string,
    limits as Limits
};

/**
 * A browser's session.
 * @field id {string} the session id, `""` for none
 * @field user {string} the signed-in user, `""` for none
 * @field csrf {string} the secret its CSRF tokens are signed with
 * @field token {string} the CSRF token its pages carry, `""` before the
 *     first: one per session, so a form in one tab stays valid while another
 *     tab loads pages
 */
export def struct Visit {
    id as string,
    user as string,
    csrf as string,
    token as string
};

/** API reads (pages, lists, history) allowed per token, or address, and minute. */
export def const API_READS_PER_MINUTE as int init 300;

/** API writes allowed per token and minute. */
export def const API_WRITES_PER_MINUTE as int init 60;

/** Expensive API requests (search, render, convert, export) per token and minute. */
export def const API_HEAVY_PER_MINUTE as int init 20;

/**
 * The rate limits, `[limits]` in `lore.toml`; 0 is the default (the
 * constants above).
 * @field signInsPerUser {int} failed sign-ins per user name in `signInWindow`
 * @field signInsPerAddress {int} failed sign-ins per address in `signInWindow`
 * @field signInWindow {int} the lock-out's window, in seconds
 * @field searchesPerMinute {int} browser searches per reader
 * @field documentsPerMinute {int} PDF, DOCX and ODT downloads per reader
 * @field apiReads {int} API reads per token (or address) and minute
 * @field apiWrites {int} API writes per token and minute
 * @field apiHeavy {int} expensive API requests per token and minute
 */
export def struct Limits {
    signInsPerUser as int init 0,
    signInsPerAddress as int init 0,
    signInWindow as int init 0,
    searchesPerMinute as int init 0,
    documentsPerMinute as int init 0,
    apiReads as int init 0,
    apiWrites as int init 0,
    apiHeavy as int init 0
};

func orDefault(v as int, fallback as int) as int {
    if ($v == 0) {
        return $fallback;
    }
    return $v;
}

/**
 * The limits with every 0 replaced by its default.
 * @param l {Limits} the limits
 * @return {Limits} every field set
 * @throws {Error} kind "config" for a negative limit
 */
export func resolveLimits(l as Limits) as Limits {
    for (def v in [
        $l.signInsPerUser,
        $l.signInsPerAddress,
        $l.signInWindow,
        $l.searchesPerMinute,
        $l.documentsPerMinute,
        $l.apiReads,
        $l.apiWrites,
        $l.apiHeavy
    ]) {
        if ($v < 0) {
            throw Error{kind: "config", message: "a rate limit cannot be negative"};
        }
    }
    return Limits{
        signInsPerUser: orDefault($l.signInsPerUser, LOCK_PER_USER),
        signInsPerAddress: orDefault($l.signInsPerAddress, LOCK_PER_ADDRESS),
        signInWindow: orDefault($l.signInWindow, LOCK_WINDOW),
        searchesPerMinute: orDefault($l.searchesPerMinute, SEARCH_PER_MINUTE),
        documentsPerMinute: orDefault($l.documentsPerMinute, DOCUMENTS_PER_MINUTE),
        apiReads: orDefault($l.apiReads, API_READS_PER_MINUTE),
        apiWrites: orDefault($l.apiWrites, API_WRITES_PER_MINUTE),
        apiHeavy: orDefault($l.apiHeavy, API_HEAVY_PER_MINUTE)
    };
}

/**
 * Open the sessions and limits.
 * @param sessionsPath {string} `LORE_SESSIONS_PATH`: a file that keeps the
 *     sessions across restarts, `""` to keep them in memory
 * @param given {Limits} the rate limits; left out, the defaults
 * @return {Auth} the state
 */
export func open(sessionsPath as string, given? as Limits) as Auth {
    def l as Limits init resolveLimits($given);
    def sessions as kvstore.Store init kvstore.inProcessStore();
    if ($sessionsPath != "") {
        $sessions = kvstore.fileStore($sessionsPath);
    }
    def limits as kvstore.Store init kvstore.inProcessStore();
    return Auth{
        sessions: $sessions,
        perUser: ratelimit.fixedWindow($limits, $l.signInsPerUser, $l.signInWindow),
        perAddress: ratelimit.fixedWindow($limits, $l.signInsPerAddress, $l.signInWindow),
        strength: ratelimit.fixedWindow($limits, STRENGTH_PER_MINUTE, 60),
        searches: ratelimit.slidingWindow($limits, $l.searchesPerMinute, 60),
        documents: ratelimit.slidingWindow($limits, $l.documentsPerMinute, 60),
        dummyHash: hash(uuid.v4()),
        limits: $l
    };
}

/**
 * Whether `role` is one of `ROLES`.
 * @param role {string} a role
 * @return {bool} true when it is
 */
export func isRole(role as string) as bool {
    return lists.contains(ROLES, $role);
}

/**
 * Check a new user's name.
 * @param name {string} the name
 * @throws {Error} kind "value" when it does not match `NAME_PATTERN`
 */
export func checkName(name as string) as null {
    if (not regex.matches(NAME_PATTERN, $name)) {
        throw Error{
            kind: "value",
            message: "\"" + $name + "\" is not a user name: lower-case letters, digits, " +
                "'.', '_' and '-', 64 at most"
        };
    }
}

/**
 * The password rules from `[password]`.
 * @param minLength {int} `password.min_length`
 * @param classes {list of string} `password.classes`: `lower`, `upper`,
 *     `digit`, `symbol`
 * @return {password.Schema} the rules
 */
export func rules(minLength as int, classes as list of string) as password.Schema {
    def s as password.Schema;
    $s.minLength = $minLength;
    $s.maxLength = 1024;
    $s.lower = lists.contains($classes, "lower");
    $s.upper = lists.contains($classes, "upper");
    $s.digits = lists.contains($classes, "digit");
    $s.symbols = lists.contains($classes, "symbol");
    return $s;
}

/**
 * What a password lacks under `rules`.
 * @param r {password.Schema} the rules
 * @param pw {string} the password
 * @return {list of string} the reasons, empty when it passes
 */
export func problems(r as password.Schema, pw as string) as list of string {
    if (strings.trim($pw) != $pw) {
        return ["starts or ends with a space"];
    }
    return password.validate($r, $pw).reasons;
}

/**
 * A first password: 20 characters of all four classes, without the
 * characters that look alike.
 * @return {string} the password
 */
export func generate() as string {
    def s as password.Schema;
    $s.minLength = 20;
    $s.maxLength = 20;
    $s.excludeAmbiguous = true;
    return password.generate($s);
}

/**
 * A password's hash, argon2id with today's parameters.
 * @param pw {string} the password
 * @return {string} the hash
 */
export func hash(pw as string) as string {
    return crypto.hashPassword("argon2id", encoding.encode("utf-8", $pw));
}

/**
 * Whether a password matches a hash. No hash matches nothing.
 * @param pw {string} the password
 * @param h {string} the hash, `""` for none
 * @return {bool} true when it matches
 */
export func verify(pw as string, h as string) as bool {
    if ($h == "") {
        return false;
    }
    return crypto.verifyPassword(encoding.encode("utf-8", $pw), $h);
}

/**
 * Whether a hash was made with older parameters.
 * @param h {string} the hash
 * @return {bool} true when it should be made again
 */
export func needsRehash(h as string) as bool {
    return not strings.startsWith($h, HASH_PREFIX);
}

# --- sessions -----------------------------------------------------------------

func newSecret() as string {
    return encoding.toText("hex", crypto.randBytes(32));
}

func save(a as Auth, v as Visit) as null {
    session.save(
        $a.sessions,
        $v.id,
        json.map({"user": $v.user, "csrf": $v.csrf, "token": $v.token}),
        SESSION_TTL);
}

/**
 * The session a cookie names, its idle time renewed.
 * @param a {Auth} the state
 * @param id {string} the cookie's value, `""` for none
 * @return {Visit} the session; an empty `Visit` when there is none
 */
export func visit(a as Auth, id as string) as Visit {
    def v as Visit;
    if (not regex.matches('^[0-9a-f-]{36}$', $id) or
        not session.touch($a.sessions, $id, SESSION_TTL)) {
        return $v;
    }
    def data as json.Value init session.load($a.sessions, $id);
    if (not json.has($data, "/csrf")) {
        return $v;
    }
    $v.id = $id;
    $v.csrf = json.asString($data, "/csrf");
    if (json.has($data, "/user")) {
        $v.user = json.asString($data, "/user");
    }
    if (json.has($data, "/token")) {
        $v.token = json.asString($data, "/token");
    }
    return $v;
}

/**
 * A new session without a user: what a form needs for its CSRF token.
 * @param a {Auth} the state
 * @return {Visit} the session
 */
export func begin(a as Auth) as Visit {
    def v as Visit init Visit{
        id: session.create($a.sessions, SESSION_TTL),
        user: "",
        csrf: newSecret(),
        token: ""
    };
    save($a, $v);
    return $v;
}

/**
 * Keep the CSRF token a session's pages carry.
 * @param a {Auth} the state
 * @param v {Visit} the session
 * @param token {string} the token
 * @return {Visit} the session with it
 */
export func keepToken(a as Auth, v as Visit, token as string) as Visit {
    def out as Visit init $v;
    $out.token = $token;
    save($a, $out);
    return $out;
}

/**
 * Sign a user in: the session gets a new id (so an id fixed before the
 * sign-in is worth nothing) and keeps its CSRF secret, so forms open in other
 * tabs stay valid.
 * @param a {Auth} the state
 * @param v {Visit} the session, `id` `""` for none
 * @param user {string} the user
 * @return {Visit} the new session
 */
export func signIn(a as Auth, v as Visit, user as string) as Visit {
    def out as Visit init $v;
    if ($v.id == "") {
        $out = begin($a);
    }
    $out.id = session.rotate($a.sessions, $out.id, SESSION_TTL);
    $out.user = $user;
    save($a, $out);
    return $out;
}

/**
 * End a session.
 * @param a {Auth} the state
 * @param v {Visit} the session
 */
export func signOut(a as Auth, v as Visit) as null {
    if ($v.id != "") {
        session.destroy($a.sessions, $v.id);
    }
}

# --- the lock-out -------------------------------------------------------------

/**
 * How long a sign-in must wait: the user's or the address's failures
 * reached their limit.
 * @param a {Auth} the state
 * @param user {string} the name tried
 * @param address {string} the client's address
 * @return {int} seconds to wait, 0 to go ahead
 */
export func lockedFor(a as Auth, user as string, address as string) as int {
    def u as ratelimit.Result init ratelimit.peek($a.perUser, "user:" + $user);
    def h as ratelimit.Result init ratelimit.peek($a.perAddress, "addr:" + $address);
    def wait as int init 0;
    if (not $u.allowed) {
        $wait = $u.resetSec;
    }
    if (not $h.allowed and $h.resetSec > $wait) {
        $wait = $h.resetSec;
    }
    return $wait;
}

/**
 * Count a failed sign-in against the user and the address.
 * @param a {Auth} the state
 * @param user {string} the name tried
 * @param address {string} the client's address
 */
export func failed(a as Auth, user as string, address as string) as null {
    ratelimit.check($a.perUser, "user:" + $user);
    ratelimit.check($a.perAddress, "addr:" + $address);
}

/**
 * Count a password-strength request.
 * @param a {Auth} the state
 * @param address {string} the client's address
 * @return {bool} true when it is within the limit
 */
export func strengthAllowed(a as Auth, address as string) as bool {
    return ratelimit.check($a.strength, "strength:" + $address).allowed;
}

/**
 * Count a search.
 * @param a {Auth} the state
 * @param reader {string} `user:NAME`, or `addr:ADDRESS` for a reader not
 *     signed in
 * @return {int} 0 when it is within the limit, else seconds to wait
 */
export func searchWait(a as Auth, reader as string) as int {
    def r as ratelimit.Result init ratelimit.check($a.searches, "search:" + $reader);
    if ($r.allowed) {
        return 0;
    }
    return $r.retryAfterSec;
}

/**
 * Count a live preview of the edit form (one every second or so while a
 * writer types): it shares the searches' window, under its own key.
 * @param a {Auth} the state
 * @param reader {string} `user:NAME`
 * @return {int} 0 when it is within the limit, else seconds to wait
 */
export func previewWait(a as Auth, reader as string) as int {
    def r as ratelimit.Result init ratelimit.check($a.searches, "preview:" + $reader);
    if ($r.allowed) {
        return 0;
    }
    return $r.retryAfterSec;
}

/**
 * Count a document download (PDF, DOCX, ODT): the most expensive request.
 * @param a {Auth} the state
 * @param reader {string} `user:NAME`, or `addr:ADDRESS`
 * @return {int} 0 when it is within the limit, else seconds to wait
 */
export func documentWait(a as Auth, reader as string) as int {
    def r as ratelimit.Result init ratelimit.check($a.documents, "doc:" + $reader);
    if ($r.allowed) {
        return 0;
    }
    return $r.retryAfterSec;
}

# --- API tokens ------------------------------------------------------------------

/** A token's scopes: what it may do, within its user's permissions. */
export def const TOKEN_SCOPES as list of string init ["read", "propose", "edit", "review", "admin"];

/** What every token starts with, so a leaked one is recognised by scanners. */
export def const TOKEN_PREFIX as string init "lore_";

/**
 * A new token: `lore_` and 32 random bytes in URL-safe base64. Shown once;
 * lore keeps only its SHA-256.
 * @return {string} the token
 */
export func newToken() as string {
    return TOKEN_PREFIX +
        regex.replace('=+$', encoding.toText("base64-url", crypto.randBytes(32)), "");
}

/**
 * The permissions a token's scope lets through.
 * @param scope {string} one of `TOKEN_SCOPES`
 * @return {list of string} the permissions (`read` lets none through)
 */
export func scopePerms(scope as string) as list of string {
    match ($scope) {
        when "admin" { return ["propose", "edit", "review", "manage", "admin"]; }
        when "edit" { return ["propose", "edit"]; }
        when "review" { return ["review"]; }
        when "propose" { return ["propose"]; }
        else { return []; }
    }
}
