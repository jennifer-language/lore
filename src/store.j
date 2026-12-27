# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0
# pragma-jennifer-capability: sql

/**
 * The database, the only storage: `orm` schemas for both dialects,
 * `sqlmigrate` migrations rendered from frozen copies of them, and every
 * query and transaction lore runs. lore writes no SQL text of its own.
 *
 * Records are `map of string to string` in `orm`; they become typed structs
 * here, at the store's edge.
 * @module store
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use sql;
use strings;
use convert;
use maps;
use lists;
use time;
use regex;
use hash;
use encoding;
import "orm.j" as orm;
import "uri.j" as uri;
import "sqlmigrate.j" as sqlmigrate;
import "./names.j" as names;
import "./perm.j" as perm;

/**
 * An open database.
 * @field conn {sql.Connection} the connection
 * @field dialect {orm.Dialect} its SQL dialect
 * @field archived {bool} the wiki is archived (`archived` in `lore.toml`):
 *     `rules` hands it to every permission check
 */
export def struct Store {
    conn as sql.Connection,
    dialect as orm.Dialect,
    archived as bool init false
};

/**
 * A page's current state.
 * @field name {string} the page name
 * @field rev {int} its current revision
 * @field title {string} its title, from the current revision
 * @field deleted {bool} whether the current revision deleted it
 * @field redirectTo {string} the page a move sent it to, `""` for none
 * @field updatedAt {string} when the current revision was saved, ISO 8601 UTC
 */
export def struct Page {
    name as string,
    rev as int,
    title as string,
    deleted as bool,
    redirectTo as string,
    updatedAt as string
};

/**
 * One revision of a page: a whole text, never rewritten.
 * @field page {string} the page name
 * @field rev {int} the revision number, from 1
 * @field format {string} the text's format
 * @field body {string} the text
 * @field author {string} who saved it
 * @field via {string} how: `web`, `import`, `init`, an API token's name
 * @field createdAt {string} when, ISO 8601 UTC
 * @field comment {string} the edit comment
 * @field baseRev {int} the revision the editor started from
 * @field sha256 {string} the body's SHA-256, hex (of the text it had before a
 *     purge)
 * @field purged {bool} whether its text was purged (`body` is `""` then)
 */
export def struct Revision {
    page as string,
    rev as int,
    format as string,
    body as string,
    author as string,
    via as string,
    createdAt as string,
    comment as string,
    baseRev as int,
    sha256 as string,
    purged as bool init false
};

/**
 * A user of a `static` wiki.
 * @field name {string} the user name (`names` of users are lower case)
 * @field passwordHash {string} the password's hash, `""` for none
 * @field mustChange {bool} whether the password must be changed at the next
 *     sign-in (a generated first password)
 * @field email {string} an address, `""` for none
 * @field lastSeenAt {string} the last sign-in, ISO 8601 UTC, `""` for never
 */
export def struct User {
    name as string,
    passwordHash as string,
    mustChange as bool,
    email as string,
    lastSeenAt as string
};

/**
 * One saved change, in commit order.
 * @field id {int} the change id
 * @field page {string} the page
 * @field rev {int} the revision it made
 */
export def struct Change {
    id as int,
    page as string,
    rev as int
};

/**
 * A save: the new text of a page.
 * @field name {string} the page name, normalized
 * @field format {string} its format
 * @field body {string} its text
 * @field title {string} its title, from the parsed text
 * @field links {list of string} the pages it links to
 * @field author {string} who saves
 * @field via {string} how
 * @field comment {string} the edit comment
 * @field baseRev {int} the revision the text was edited from; 0 creates the page
 */
export def struct Save {
    name as string,
    format as string,
    body as string,
    title as string,
    links as list of string,
    author as string,
    via as string,
    comment as string,
    baseRev as int
};

/**
 * What a save made.
 * @field rev {int} the new revision
 * @field changeId {int} its change id
 */
export def struct Saved {
    rev as int,
    changeId as int
};

# fail throws a store error of `kind`.
func fail(kind as string, message as string) as null {
    throw Error{kind: $kind, message: $message};
}

/**
 * The tables, for one dialect. Each migration freezes its own copy, so a later
 * change to a table never alters an old migration.
 * @field pages {orm.Schema} name, key, current revision
 * @field revisions {orm.Schema} every revision
 * @field links {orm.Schema} which page links to which
 * @field counters {orm.Schema} the next change id
 * @field changes {orm.Schema} every save, in commit order
 * @field users {orm.Schema} the users of a `static` wiki
 * @field presence {orm.Schema} who has a page's edit form open
 * @field groups {orm.Schema} the groups grants name
 * @field members {orm.Schema} who is in which group (`static` mode)
 * @field grants {orm.Schema} a group's permissions on a prefix
 * @field policies {orm.Schema} the review policy of a prefix
 * @field proposals {orm.Schema} unpublished texts: drafts and reviews
 * @field publishes {orm.Schema} the last change each publish target has
 * @field tokens {orm.Schema} API tokens: only their SHA-256
 * @field audit {orm.Schema} purges and anonymizations: who, what, why
 * @field attachments {orm.Schema} the files of file pages, one per upload
 * @field migrations {orm.Schema} sqlmigrate's own table, read to find versions
 *     a newer lore applied
 */
export def struct Tables {
    pages as orm.Schema,
    revisions as orm.Schema,
    links as orm.Schema,
    counters as orm.Schema,
    changes as orm.Schema,
    users as orm.Schema,
    presence as orm.Schema,
    groups as orm.Schema,
    members as orm.Schema,
    grants as orm.Schema,
    policies as orm.Schema,
    proposals as orm.Schema,
    publishes as orm.Schema,
    tokens as orm.Schema,
    audit as orm.Schema,
    attachments as orm.Schema,
    migrations as orm.Schema
};

/** The longest page name (or name key, or prefix) a column holds, in characters. */
export def const NAME_LEN as int init 255;

/** The longest user, group, token or target name a column holds. */
export def const SHORT_LEN as int init 64;

# The column kinds lore uses: every string a key or an index reads is bounded
# (MySQL indexes no unbounded text), every other string is unbounded. Every
# string is exact (`orm.ColumnOptions.exact`): compared and sorted by code
# point on either server, whatever the database's collation, so `Foo` and
# `foo` are two names on MySQL and MariaDB too.
func col(s as orm.Schema, name as string, kind as orm.ColumnKind) as orm.Schema {
    return orm.column(
        $s,
        $name,
        $kind,
        orm.ColumnOptions{notNull: true, exact: $kind == orm.ColumnKind.String});
}

func bounded(s as orm.Schema, name as string, n as int) as orm.Schema {
    return orm.column(
        $s,
        $name,
        orm.ColumnKind.String,
        orm.ColumnOptions{notNull: true, maxLength: $n, exact: true});
}

func uniqueKey(s as orm.Schema, name as string, n as int) as orm.Schema {
    return orm.column(
        $s,
        $name,
        orm.ColumnKind.String,
        orm.ColumnOptions{notNull: true, unique: true, maxLength: $n, exact: true});
}

func nullable(s as orm.Schema, name as string) as orm.Schema {
    return orm.column($s, $name, orm.ColumnKind.String, orm.ColumnOptions{exact: true});
}

func serial(s as orm.Schema, name as string) as orm.Schema {
    return orm.column($s, $name, orm.ColumnKind.Int, orm.ColumnOptions{autoIncrement: true});
}

func flag(s as orm.Schema, name as string) as orm.Schema {
    return orm.column(
        $s,
        $name,
        orm.ColumnKind.Bool,
        orm.ColumnOptions{notNull: true, hasDefault: true, default: "false"});
}

/**
 * The tables as they are now.
 * @param d {orm.Dialect} the dialect
 * @return {Tables} the schemas
 */
export func tables(d as orm.Dialect) as Tables {
    def t as Tables;
    def p as orm.Schema init orm.schema("pages", "name", $d);
    $p = bounded($p, "name", NAME_LEN);
    $p = uniqueKey($p, "name_key", NAME_LEN);
    $p = col($p, "rev", orm.ColumnKind.Int);
    $p = col($p, "title", orm.ColumnKind.String);
    $p = flag($p, "deleted");
    $p = nullable($p, "redirect_to");
    $p = col($p, "updated_at", orm.ColumnKind.String);
    $t.pages = $p;

    def r as orm.Schema init orm.schema("revisions", "id", $d);
    $r = serial($r, "id");
    $r = bounded($r, "page", NAME_LEN);
    $r = col($r, "rev", orm.ColumnKind.Int);
    $r = col($r, "format", orm.ColumnKind.String);
    $r = col($r, "body", orm.ColumnKind.String);
    $r = col($r, "author", orm.ColumnKind.String);
    $r = col($r, "via", orm.ColumnKind.String);
    $r = col($r, "created_at", orm.ColumnKind.String);
    $r = col($r, "comment", orm.ColumnKind.String);
    $r = col($r, "base_rev", orm.ColumnKind.Int);
    $r = col($r, "sha256", orm.ColumnKind.String);
    $r = flag($r, "purged");
    $t.revisions = $r;

    def l as orm.Schema init orm.schema("links", "id", $d);
    $l = serial($l, "id");
    $l = bounded($l, "from_page", NAME_LEN);
    $l = bounded($l, "to_page", NAME_LEN);
    $t.links = $l;

    def c as orm.Schema init orm.schema("counters", "name", $d);
    $c = bounded($c, "name", SHORT_LEN);
    $c = col($c, "value", orm.ColumnKind.Int);
    $t.counters = $c;

    def ch as orm.Schema init orm.schema("changes", "id", $d);
    $ch = col($ch, "id", orm.ColumnKind.Int);
    $ch = col($ch, "page", orm.ColumnKind.String);
    $ch = col($ch, "rev", orm.ColumnKind.Int);
    $ch = col($ch, "created_at", orm.ColumnKind.String);
    $t.changes = $ch;

    def u as orm.Schema init orm.schema("users", "name", $d);
    $u = bounded($u, "name", SHORT_LEN);
    $u = nullable($u, "password_hash");
    $u = flag($u, "must_change");
    $u = nullable($u, "email");
    $u = nullable($u, "last_seen_at");
    $u = col($u, "created_at", orm.ColumnKind.String);
    $u = nullable($u, "sso_groups");
    $t.users = $u;

    def pr as orm.Schema init orm.schema("presence", "id", $d);
    $pr = serial($pr, "id");
    $pr = bounded($pr, "page", NAME_LEN);
    $pr = bounded($pr, "user_name", SHORT_LEN);
    $pr = col($pr, "since", orm.ColumnKind.String);
    $pr = col($pr, "expires_at", orm.ColumnKind.String);
    $t.presence = $pr;

    $t = accessTables($t, $d);

    def pp as orm.Schema init orm.schema("proposals", "id", $d);
    $pp = serial($pp, "id");
    $pp = bounded($pp, "page", NAME_LEN);
    $pp = bounded($pp, "owner", SHORT_LEN);
    $pp = col($pp, "base_rev", orm.ColumnKind.Int);
    $pp = col($pp, "format", orm.ColumnKind.String);
    $pp = col($pp, "body", orm.ColumnKind.String);
    $pp = col($pp, "comment", orm.ColumnKind.String);
    $pp = bounded($pp, "state", 16);
    $pp = col($pp, "editors", orm.ColumnKind.String);
    $pp = col($pp, "created_at", orm.ColumnKind.String);
    $pp = col($pp, "updated_at", orm.ColumnKind.String);
    $t.proposals = $pp;

    def pb as orm.Schema init orm.schema("publishes", "target", $d);
    $pb = bounded($pb, "target", NAME_LEN);
    $pb = col($pb, "last_change_id", orm.ColumnKind.Int);
    $pb = col($pb, "finished_at", orm.ColumnKind.String);
    $t.publishes = $pb;

    def tk as orm.Schema init orm.schema("tokens", "name", $d);
    $tk = bounded($tk, "name", NAME_LEN);
    $tk = bounded($tk, "user_name", SHORT_LEN);
    $tk = col($tk, "scope", orm.ColumnKind.String);
    $tk = col($tk, "prefix", orm.ColumnKind.String);
    $tk = uniqueKey($tk, "sha256", 64);
    $tk = col($tk, "created_at", orm.ColumnKind.String);
    $tk = col($tk, "expires_at", orm.ColumnKind.String);
    $tk = nullable($tk, "last_used_at");
    $t.tokens = $tk;

    def au as orm.Schema init orm.schema("audit", "id", $d);
    $au = serial($au, "id");
    $au = col($au, "action", orm.ColumnKind.String);
    $au = col($au, "page", orm.ColumnKind.String);
    $au = col($au, "rev", orm.ColumnKind.Int);
    $au = col($au, "user_name", orm.ColumnKind.String);
    $au = col($au, "done_by", orm.ColumnKind.String);
    $au = col($au, "reason", orm.ColumnKind.String);
    $au = col($au, "created_at", orm.ColumnKind.String);
    $t.audit = $au;

    def at as orm.Schema init orm.schema("attachments", "id", $d);
    $at = serial($at, "id");
    $at = bounded($at, "page", NAME_LEN);
    $at = col($at, "rev", orm.ColumnKind.Int);
    $at = col($at, "content_type", orm.ColumnKind.String);
    $at = col($at, "size", orm.ColumnKind.Int);
    $at = col($at, "sha256", orm.ColumnKind.String);
    $at = col($at, "width", orm.ColumnKind.Int);
    $at = col($at, "height", orm.ColumnKind.Int);
    $at = col($at, "data", orm.ColumnKind.Bytes);
    $t.attachments = $at;

    def m as orm.Schema init orm.schema("schema_migrations", "version", $d);
    $t.migrations = bounded($m, "version", NAME_LEN);
    return $t;
}

# accessTables adds the tables of who may change what.
func accessTables(tables as Tables, d as orm.Dialect) as Tables {
    def t as Tables init $tables;
    def g as orm.Schema init orm.schema("groups", "name", $d);
    $g = bounded($g, "name", SHORT_LEN);
    $g = col($g, "description", orm.ColumnKind.String);
    $g = col($g, "created_at", orm.ColumnKind.String);
    $t.groups = $g;

    def mb as orm.Schema init orm.schema("members", "id", $d);
    $mb = serial($mb, "id");
    $mb = bounded($mb, "group_name", SHORT_LEN);
    $mb = bounded($mb, "user_name", SHORT_LEN);
    $t.members = $mb;

    def gr as orm.Schema init orm.schema("grants", "id", $d);
    $gr = serial($gr, "id");
    $gr = bounded($gr, "group_name", SHORT_LEN);
    $gr = col($gr, "prefix", orm.ColumnKind.String);
    $gr = bounded($gr, "prefix_key", NAME_LEN);
    $gr = col($gr, "perms", orm.ColumnKind.String);
    $t.grants = $gr;

    def po as orm.Schema init orm.schema("policies", "prefix_key", $d);
    $po = bounded($po, "prefix_key", NAME_LEN);
    $po = col($po, "prefix", orm.ColumnKind.String);
    $po = col($po, "review", orm.ColumnKind.String);
    $t.policies = $po;
    return $t;
}

/**
 * Every migration, oldest first.
 * @param d {orm.Dialect} the dialect
 * @return {list of sqlmigrate.Migration} the migrations
 */
export func migrations(d as orm.Dialect) as list of sqlmigrate.Migration {
    # An applied migration never changes (sqlmigrate keeps its checksum): a
    # later change to a table is a new migration, and the tables as this one
    # made them are frozen in a copy first.
    def t as Tables init tables($d);
    def cascade as orm.ForeignKeyOptions init orm.ForeignKeyOptions{onDelete: "cascade"};
    return [
        sqlmigrate.Migration{
            version: "0001",
            description: "the wiki: pages, users, groups, proposals, tokens, files",
            up: [
                orm.createTable($t.pages),
                orm.createTable($t.revisions),
                orm.createIndex($t.revisions, "revisions_page_rev", ["page", "rev"], true),
                orm.createTable($t.links),
                orm.createIndex($t.links, "links_from", ["from_page"], false),
                orm.createIndex($t.links, "links_to", ["to_page"], false),
                orm.createTable($t.counters),
                orm.createTable($t.changes),
                orm.createTable($t.users),
                orm.createTable($t.presence),
                orm.createIndex($t.presence, "presence_page_user", ["page", "user_name"], true),
                orm.createTable($t.groups),
                orm.createTable($t.members),
                orm.createIndex(
                    $t.members,
                    "members_group_user",
                    ["group_name", "user_name"],
                    true),
                orm.createIndex($t.members, "members_user", ["user_name"], false),
                orm.createTable($t.grants),
                orm.createIndex(
                    $t.grants,
                    "grants_group_prefix",
                    ["group_name", "prefix_key"],
                    true),
                orm.createTable($t.policies),
                orm.createTable($t.proposals),
                orm.createIndex($t.proposals, "proposals_page_owner", ["page", "owner"], true),
                orm.createIndex($t.proposals, "proposals_state", ["state"], false),
                orm.createTable($t.publishes),
                orm.createTable($t.tokens),
                orm.createTable($t.audit),
                orm.createTable($t.attachments),
                orm.createIndex($t.attachments, "attachments_page_rev", ["page", "rev"], true),
                # Removing a user or a group takes what is theirs.
                orm.addForeignKey(
                    "members",
                    "members_user_fk",
                    "user_name",
                    "users",
                    "name",
                    $d,
                    $cascade),
                orm.addForeignKey(
                    "members",
                    "members_group_fk",
                    "group_name",
                    "groups",
                    "name",
                    $d,
                    $cascade),
                orm.addForeignKey(
                    "grants",
                    "grants_group_fk",
                    "group_name",
                    "groups",
                    "name",
                    $d,
                    $cascade),
                orm.addForeignKey(
                    "proposals",
                    "proposals_owner_fk",
                    "owner",
                    "users",
                    "name",
                    $d,
                    $cascade),
                orm.addForeignKey(
                    "tokens",
                    "tokens_user_fk",
                    "user_name",
                    "users",
                    "name",
                    $d,
                    $cascade)
            ],
            # The change counter's row, once (saves only ever update it, so
            # two first saves cannot both insert it), and the preset groups.
            run: func(tx as sql.Tx) {
                def s as orm.Session init orm.transaction($tx);
                orm.insert($s, $t.counters, {"name": "change", "value": "0"});
                presetGroups($s, $t);
            },
            down: [
                orm.dropTable("attachments", $d),
                orm.dropTable("audit", $d),
                orm.dropTable("tokens", $d),
                orm.dropTable("publishes", $d),
                orm.dropTable("proposals", $d),
                orm.dropTable("policies", $d),
                orm.dropTable("grants", $d),
                orm.dropTable("members", $d),
                orm.dropTable("groups", $d),
                orm.dropTable("presence", $d),
                orm.dropTable("users", $d),
                orm.dropTable("changes", $d),
                orm.dropTable("counters", $d),
                orm.dropTable("links", $d),
                orm.dropTable("revisions", $d),
                orm.dropTable("pages", $d)
            ]
        }
    ];
}

/**
 * Open the database a connection string names: PostgreSQL's
 * (`postgres://user:pw@host/db` or `host=... dbname=...`) or MySQL's and
 * MariaDB's (`mysql://user:pw@host:3306/db`, `?socket=/run/mysqld/mysqld.sock`
 * for a Unix socket). Another host needs verified TLS; a Unix socket or
 * loopback is used as written.
 * @param dsn {string} the connection string
 * @return {Store} the open store
 * @throws {Error} kind "config" for an empty or unknown string; "sql" / "net"
 *     when the database cannot be reached
 */
export func open(dsn as string) as Store {
    if ($dsn == "") {
        fail("config", "no database: set LORE_DATABASE (or LORE_DATABASE_FILE)");
    }
    if (strings.startsWith($dsn, "mysql://") or strings.startsWith($dsn, "mariadb://")) {
        return Store{conn: sql.open("mysql", mysqlDsn($dsn)), dialect: orm.Dialect.Mysql};
    }
    if (not (strings.startsWith($dsn, "postgres://") or strings.startsWith($dsn, "postgresql://") or
        strings.contains($dsn, "host="))) {
        fail(
            "config",
            "LORE_DATABASE is no PostgreSQL (postgres://...) or MySQL (mysql://...) connection string");
    }
    return Store{conn: sql.open("postgres", $dsn), dialect: orm.Dialect.Postgres};
}

/**
 * A `mysql://` URL as the MySQL driver writes a DSN:
 * `user:pw@tcp(host:3306)/db?params`, or `@unix(/path)` with `?socket=`.
 * @param url {string} `mysql://user:pw@host:port/db?params`
 * @return {string} the driver's DSN
 * @throws {Error} kind "config" without a database name
 */
export func mysqlDsn(url as string) as string {
    def u as uri.Uri init uri.parse(regex.replace('^mariadb://', $url, "mysql://"));
    def db as string init strings.trimLeftSet($u.path, "/");
    if ($db == "") {
        fail(
            "config",
            "LORE_DATABASE: a mysql:// URL names the database: mysql://user:pw@host/lore");
    }
    def who as string init "";
    if ($u.user != "") {
        def colon as int init strings.indexOf($u.user, ":");
        if ($colon < 0) {
            $who = uri.decode($u.user) + "@";
        } else {
            $who = uri.decode($u.user[..$colon]) + ":" + uri.decode($u.user[$colon + 1..]) + "@";
        }
    }
    def params as map of string to string init uri.parseQuery($u.query);
    def at as string init "";
    if (maps.has($params, "socket")) {
        $at = "unix(" + $params["socket"] + ")";
        $params = maps.delete($params, "socket");
    } else {
        def port as string init $u.port;
        if ($port == "") {
            $port = "3306";
        }
        $at = "tcp(" + $u.host + ":" + $port + ")";
    }
    # The change counter's compare-and-set needs each statement to see what
    # has committed (PostgreSQL's default); MySQL's REPEATABLE READ would keep
    # a transaction's first view.
    if (not maps.has($params, "transaction_isolation")) {
        $params["transaction_isolation"] = "'READ-COMMITTED'";
    }
    # An update's affected rows are the rows it matched, as on PostgreSQL:
    # every "someone saved first" and "no such row" check counts on that.
    $params["clientFoundRows"] = "true";
    def out as string init $who + $at + "/" + $db;
    if (len($params) > 0) {
        $out = $out + "?" + uri.buildQuery($params);
    }
    return $out;
}

/**
 * Close the database.
 * @param st {Store} the store
 */
export func close(st as Store) as null {
    sql.close($st.conn);
}

/**
 * The migrations not applied yet, and the applied versions this lore does not
 * know (a newer lore migrated the database).
 * @field pending {list of string} versions to apply
 * @field unknown {list of string} versions applied by a newer lore
 */
export def struct Status {
    pending as list of string,
    unknown as list of string
};

/**
 * The schema's state.
 * @param st {Store} the store
 * @return {Status} pending and unknown versions
 */
export func status(st as Store) as Status {
    def out as Status;
    def ms as list of sqlmigrate.Migration init migrations($st.dialect);
    def known as map of string to bool;
    for (def s in sqlmigrate.migrationStatus($st.conn, $ms)) {
        $known[$s.version] = true;
        if (not $s.applied) {
            $out.pending[] = $s.version;
        }
    }
    def t as Tables init tables($st.dialect);
    for (def v in orm.pluck(orm.session($st.conn), orm.from($t.migrations), "version")) {
        if (not maps.has($known, $v)) {
            $out.unknown[] = $v;
        }
    }
    return $out;
}

/**
 * Apply the pending migrations, each in its own transaction.
 * @param st {Store} the store
 * @return {int} how many were applied
 * @throws {Error} kind "store" when a newer lore migrated the database
 */
export func migrate(st as Store) as int {
    def s as Status init status($st);
    if (len($s.unknown) > 0) {
        fail(
            "store",
            "the database was migrated by a newer lore (version " +
                strings.join($s.unknown, ", ") + "); upgrade lore");
    }
    return sqlmigrate.migrate($st.conn, migrations($st.dialect));
}

# presetGroups is the first migration's data step: the preset groups and
# their grants.
func presetGroups(s as orm.Session, t as Tables) as null {
    def at as string init now();
    orm.insert(
        $s,
        $t.groups,
        {"name": perm.EDITORS, "description": "may edit every page", "created_at": $at});
    orm.insert(
        $s,
        $t.groups,
        {"name": perm.ADMINS, "description": "may do everything", "created_at": $at});
    for (def g in perm.presets()) {
        orm.insert(
            $s,
            $t.grants,
            {
                "group_name": $g.group,
                "prefix": $g.prefix,
                "prefix_key": perm.prefixKey($g.prefix),
                "perms": strings.join($g.perms, ",")
            });
    }
}

/**
 * The time now, ISO 8601 in UTC to the second: what every `*_at` column holds,
 * so they sort as text.
 * @return {string} e.g. `2026-12-17T10:00:00Z`
 */
export func now() as string {
    return regex.replace('\.[0-9]+Z$', time.iso(time.utc()), "Z");
}

func toPage(r as map of string to string) as Page {
    def p as Page;
    $p.name = $r["name"];
    $p.rev = convert.toInt($r["rev"]);
    $p.title = $r["title"];
    $p.deleted = isTrue($r["deleted"]);
    if (maps.has($r, "redirect_to")) {
        $p.redirectTo = $r["redirect_to"];
    }
    $p.updatedAt = $r["updated_at"];
    return $p;
}

func isTrue(v as string) as bool {
    return $v == "true" or $v == "t" or $v == "1";
}

func toRevision(r as map of string to string) as Revision {
    return Revision{
        page: $r["page"],
        rev: convert.toInt($r["rev"]),
        format: $r["format"],
        body: $r["body"],
        author: $r["author"],
        via: $r["via"],
        createdAt: $r["created_at"],
        comment: $r["comment"],
        baseRev: convert.toInt($r["base_rev"]),
        sha256: $r["sha256"],
        purged: isTrue($r["purged"])
    };
}

/**
 * Whether a page of that name exists (deleted or not).
 * @param st {Store} the store
 * @param name {string} a normalized name
 * @return {bool} true when it has a row
 */
export func hasPage(st as Store, name as string) as bool {
    def t as Tables init tables($st.dialect);
    return orm.exists(orm.session($st.conn), orm.where(orm.from($t.pages), "name", "=", $name));
}

/**
 * A page's current state.
 * @param st {Store} the store
 * @param name {string} a normalized name
 * @return {Page} the page
 * @throws {Error} kind "notfound" when there is no such page
 */
export func page(st as Store, name as string) as Page {
    def t as Tables init tables($st.dialect);
    def r as map of string to string init orm.first(
        orm.session($st.conn),
        orm.where(orm.from($t.pages), "name", "=", $name));
    if (len($r) == 0) {
        fail("notfound", "no page " + $name);
    }
    return toPage($r);
}

/**
 * One revision of a page.
 * @param st {Store} the store
 * @param name {string} a normalized name
 * @param rev {int} the revision
 * @return {Revision} the revision
 * @throws {Error} kind "notfound" when there is no such revision
 */
export func revision(st as Store, name as string, rev as int) as Revision {
    def t as Tables init tables($st.dialect);
    def q as orm.Query init orm.where(orm.from($t.revisions), "page", "=", $name);
    $q = orm.where($q, "rev", "=", "{$rev}");
    def r as map of string to string init orm.first(orm.session($st.conn), $q);
    if (len($r) == 0) {
        fail("notfound", "no revision {$rev} of {$name}");
    }
    return toRevision($r);
}

/**
 * Every page, by name.
 * @param st {Store} the store
 * @return {list of Page} the pages, deleted ones included
 */
export func pages(st as Store) as list of Page {
    def t as Tables init tables($st.dialect);
    def out as list of Page;
    for (def r in orm.all(orm.session($st.conn), orm.orderBy(orm.from($t.pages), "name", "asc"))) {
        $out[] = toPage($r);
    }
    return $out;
}

/**
 * Every link row: which page links to which.
 * @param st {Store} the store
 * @return {map of string to list of string} each linking page's targets
 */
export func links(st as Store) as map of string to list of string {
    def t as Tables init tables($st.dialect);
    def out as map of string to list of string;
    def q as orm.Query init orm.orderBy(orm.from($t.links), "id", "asc");
    for (def r in orm.all(orm.session($st.conn), $q)) {
        if (not maps.has($out, $r["from_page"])) {
            $out[$r["from_page"]] = [];
        }
        $out[$r["from_page"]][] = $r["to_page"];
    }
    return $out;
}

/**
 * The pages a page links to.
 * @param st {Store} the store
 * @param name {string} a normalized name
 * @return {list of string} the targets, each once, by name
 */
export func linksFrom(st as Store, name as string) as list of string {
    def t as Tables init tables($st.dialect);
    def q as orm.Query init orm.where(orm.from($t.links), "from_page", "=", $name);
    return lists.sort(lists.unique(orm.pluck(orm.session($st.conn), $q, "to_page")));
}

/**
 * The revisions whose text no longer matches its SHA-256, a purged one
 * aside: what `lore check` reports as damaged.
 * @param st {Store} the store
 * @return {list of string} each as `NAME revision N`
 */
export func badChecksums(st as Store) as list of string {
    def t as Tables init tables($st.dialect);
    def out as list of string;
    def q as orm.Query init orm.orderBy(
        orm.orderBy(orm.from($t.revisions), "page", "asc"),
        "rev",
        "asc");
    for (def r in orm.all(orm.session($st.conn), $q)) {
        if (not isTrue($r["purged"]) and sha256Hex($r["body"]) != $r["sha256"]) {
            $out[] = $r["page"] + " revision " + $r["rev"];
        }
    }
    return $out;
}

/**
 * The newest revision of a page, 0 for none.
 * @param st {Store} the store
 * @param name {string} the page
 * @return {int} the revision
 */
export func newestRevision(st as Store, name as string) as int {
    def t as Tables init tables($st.dialect);
    def q as orm.Query init orm.where(orm.from($t.revisions), "page", "=", $name);
    def r as map of string to string init orm.first(
        orm.session($st.conn),
        orm.limit(orm.orderBy($q, "rev", "desc"), 1));
    if (len($r) == 0) {
        return 0;
    }
    return convert.toInt($r["rev"]);
}

/**
 * The pages that link to a page.
 * @param st {Store} the store
 * @param name {string} a normalized name
 * @return {list of string} the linking pages, each once, by name
 */
export func linkingTo(st as Store, name as string) as list of string {
    def t as Tables init tables($st.dialect);
    def q as orm.Query init orm.where(orm.from($t.links), "to_page", "=", $name);
    return lists.sort(lists.unique(orm.pluck(orm.session($st.conn), $q, "from_page")));
}

/**
 * The changes after `since`, in id order (which is commit order).
 * @param st {Store} the store
 * @param since {int} the last change id seen, 0 for all
 * @param max {int} at most this many
 * @return {list of Change} the changes
 */
export func changesSince(st as Store, since as int, max as int) as list of Change {
    def t as Tables init tables($st.dialect);
    def q as orm.Query init orm.where(orm.from($t.changes), "id", ">", "{$since}");
    $q = orm.limit(orm.orderBy($q, "id", "asc"), $max);
    def out as list of Change;
    for (def r in orm.all(orm.session($st.conn), $q)) {
        $out[] = Change{
            id: convert.toInt($r["id"]),
            page: $r["page"],
            rev: convert.toInt($r["rev"])
        };
    }
    return $out;
}

/**
 * The newest change id, 0 for none.
 * @param st {Store} the store
 * @return {int} the id
 */
export func lastChange(st as Store) as int {
    def t as Tables init tables($st.dialect);
    def r as map of string to string init orm.first(
        orm.session($st.conn),
        orm.where(orm.from($t.counters), "name", "=", "change"));
    if (len($r) == 0) {
        return 0;
    }
    return convert.toInt($r["value"]);
}

# nextChangeId takes the next change id by compare-and-set on the counter row,
# inside the save's transaction: the update holds the row lock until commit,
# so a concurrent save's update waits, then matches no row and retries with the
# committed value. Ids therefore commit in id order.
func nextChangeId(s as orm.Session, t as Tables) as int {
    def counter as orm.Query init orm.where(orm.from($t.counters), "name", "=", "change");
    for (def attempt in 0..1000) {
        def r as map of string to string init orm.first($s, $counter);
        if (len($r) == 0) {
            fail("store", "the change counter is missing; run lore serve --migrate");
        }
        def v as int init convert.toInt($r["value"]);
        def q as orm.Query init orm.where($counter, "value", "=", "{$v}");
        if (orm.updateWhere($s, $t.counters, {"value": "{$v + 1}"}, $q).affected == 1) {
            return $v + 1;
        }
    }
    fail("store", "could not take a change id");
    return 0;
}

func sha256Hex(body as string) as string {
    return encoding.toText("hex", hash.compute("sha256", encoding.encode("utf-8", $body)));
}

# Within a save, move or delete: the helpers below run on its transaction's
# session.

# bumpPage moves a page's row from revision `base` to `base + 1`, setting
# `set` too, and its redirect to none (NULL); zero rows changed means someone
# saved first.
func bumpPage(
    s as orm.Session,
    t as Tables,
    name as string,
    base as int,
    set as map of string to string) as int {
    def q as orm.Query init orm.where(orm.from($t.pages), "name", "=", $name);
    $q = orm.where($q, "rev", "=", "{$base}");
    def values as map of string to string init $set;
    $values["rev"] = "{$base + 1}";
    def none as orm.UpdateWhereOptions init orm.UpdateWhereOptions{nulls: ["redirect_to"]};
    if (orm.updateWhere($s, $t.pages, $values, $q, $none).affected != 1) {
        fail("conflict", $name + " was saved since revision {$base}");
    }
    return $base + 1;
}

func addRevision(s as orm.Session, t as Tables, r as Revision) as null {
    orm.insert(
        $s,
        $t.revisions,
        {
            "page": $r.page,
            "rev": "{$r.rev}",
            "format": $r.format,
            "body": $r.body,
            "author": $r.author,
            "via": $r.via,
            "created_at": $r.createdAt,
            "comment": $r.comment,
            "base_rev": "{$r.baseRev}",
            "sha256": sha256Hex($r.body),
            "purged": "false"
        });
}

func setLinks(s as orm.Session, t as Tables, page as string, targets as list of string) as null {
    orm.deleteWhere($s, $t.links, orm.where(orm.from($t.links), "from_page", "=", $page));
    def rows as list of map of string to string;
    for (def target in lists.unique($targets)) {
        $rows[] = {"from_page": $page, "to_page": $target};
    }
    if (len($rows) > 0) {
        orm.insertMany($s, $t.links, $rows);
    }
}

func addChange(s as orm.Session, t as Tables, page as string, rev as int, at as string) as int {
    def id as int init nextChangeId($s, $t);
    orm.insert($s, $t.changes, {"id": "{$id}", "page": $page, "rev": "{$rev}", "created_at": $at});
    return $id;
}

# keyTaken reports whether a page other than `except` has `name`'s key.
func keyTaken(s as orm.Session, t as Tables, name as string, except as string) as bool {
    def q as orm.Query init orm.where(orm.from($t.pages), "name_key", "=", names.key($name));
    $q = orm.where($q, "name", "!=", $except);
    return orm.exists($s, $q);
}

func pageIn(s as orm.Session, t as Tables, name as string) as map of string to string {
    return orm.first($s, orm.where(orm.from($t.pages), "name", "=", $name));
}

func revisionIn(s as orm.Session, t as Tables, name as string, rev as int) as Revision {
    def q as orm.Query init orm.where(orm.from($t.revisions), "page", "=", $name);
    def r as map of string to string init orm.first($s, orm.where($q, "rev", "=", "{$rev}"));
    if (len($r) == 0) {
        fail("notfound", "no revision {$rev} of {$name}");
    }
    return toRevision($r);
}

/**
 * Save a new revision of a page in one transaction: the page row, the
 * revision, its link rows and its change id. A save on a base that is no
 * longer the current revision changes nothing. A save of a deleted page
 * brings it back; a save of a redirect page replaces the redirect.
 * @param st {Store} the store
 * @param sv {Save} the save
 * @return {Saved} the new revision and its change id
 * @throws {Error} kind "conflict" when someone saved first (or, for a new page,
 *     a page with the same key exists); "value" for an empty format or name
 */
export func save(st as Store, sv as Save) as Saved {
    if ($sv.name == "" or $sv.format == "") {
        fail("value", "a save needs a name and a format");
    }
    def t as Tables init tables($st.dialect);
    def tx as sql.Tx init sql.begin($st.conn);
    defer sql.rollback($tx);
    def s as orm.Session init orm.transaction($tx);
    def out as Saved init saveIn($s, $t, $sv, now());
    sql.commit($tx);
    return $out;
}

# saveIn is a save inside a caller's transaction.
func saveIn(s as orm.Session, t as Tables, sv as Save, at as string) as Saved {
    def rev as int init 1;
    if ($sv.baseRev == 0) {
        if (keyTaken($s, $t, $sv.name, "")) {
            fail("conflict", "a page named like " + $sv.name + " exists");
        }
        orm.insert(
            $s,
            $t.pages,
            {
                "name": $sv.name,
                "name_key": names.key($sv.name),
                "rev": "1",
                "title": $sv.title,
                "deleted": "false",
                "updated_at": $at
            });
    } else {
        $rev = bumpPage(
            $s,
            $t,
            $sv.name,
            $sv.baseRev,
            {"title": $sv.title, "deleted": "false", "updated_at": $at});
    }
    addRevision(
        $s,
        $t,
        Revision{
            page: $sv.name,
            rev: $rev,
            format: $sv.format,
            body: $sv.body,
            author: $sv.author,
            via: $sv.via,
            createdAt: $at,
            comment: $sv.comment,
            baseRev: $sv.baseRev,
            sha256: ""
        });
    setLinks($s, $t, $sv.name, $sv.links);
    def id as int init addChange($s, $t, $sv.name, $rev, $at);
    return Saved{rev: $rev, changeId: $id};
}

/**
 * Who does an edit other than a save, and from which revision.
 * @field author {string} who
 * @field via {string} how
 * @field comment {string} the edit comment, `""` for lore's own
 * @field baseRev {int} the revision the editor saw
 */
export def struct Act {
    author as string,
    via as string,
    comment as string,
    baseRev as int
};

# withComment is the comment of an act: the editor's after lore's own.
func withComment(own as string, a as Act) as string {
    if ($a.comment == "") {
        return $own;
    }
    return $own + ": " + $a.comment;
}

/**
 * Delete a page: a revision with no text, the page marked deleted, its links
 * gone. The revisions stay; a save (or a restore) brings it back.
 * @param st {Store} the store
 * @param name {string} the page
 * @param a {Act} who, and from which revision
 * @return {Saved} the deleting revision and its change id
 * @throws {Error} kind "notfound" for no such (live) page, "conflict" when
 *     someone saved first
 */
export func remove(st as Store, name as string, a as Act) as Saved {
    def t as Tables init tables($st.dialect);
    def at as string init now();
    def tx as sql.Tx init sql.begin($st.conn);
    defer sql.rollback($tx);
    def s as orm.Session init orm.transaction($tx);
    def row as map of string to string init pageIn($s, $t, $name);
    if (len($row) == 0 or isTrue($row["deleted"])) {
        fail("notfound", "no page " + $name);
    }
    def cur as Revision init revisionIn($s, $t, $name, convert.toInt($row["rev"]));
    def rev as int init bumpPage($s, $t, $name, $a.baseRev, {"deleted": "true", "updated_at": $at});
    addRevision(
        $s,
        $t,
        Revision{
            page: $name,
            rev: $rev,
            format: $cur.format,
            body: "",
            author: $a.author,
            via: $a.via,
            createdAt: $at,
            comment: withComment("deleted", $a),
            baseRev: $a.baseRev,
            sha256: ""
        });
    setLinks($s, $t, $name, []);
    def id as int init addChange($s, $t, $name, $rev, $at);
    sql.commit($tx);
    return Saved{rev: $rev, changeId: $id};
}

/**
 * Move (rename) a page, in one transaction: its history goes with it, as do
 * its links and past changes, and it gets a revision recording the move. The
 * old name becomes a redirect page (one revision, `redirectTo` the new
 * name), unless the two names share a key (only the case differs), where
 * the old name finds the page by its key. A redirect page under the new name
 * is replaced; any other page there is a conflict.
 * @param st {Store} the store
 * @param from {string} the page
 * @param target {string} its new name, normalized
 * @param a {Act} who, and from which revision
 * @return {Saved} the moved page's new revision and the move's last change id
 * @throws {Error} kind "notfound" for no such live page, "conflict" when
 *     someone saved first or the new name is taken, "value" for a redirect
 *     page or the same name
 */
export func move(st as Store, from as string, target as string, a as Act) as Saved {
    def t as Tables init tables($st.dialect);
    def tx as sql.Tx init sql.begin($st.conn);
    defer sql.rollback($tx);
    def s as orm.Session init orm.transaction($tx);
    def m as Move init Move{from: $from, target: $target, baseRev: $a.baseRev};
    def out as Saved init moveIn($s, $t, $m, $a, now());
    sql.commit($tx);
    return $out;
}

/**
 * One page of a move: from where, to where, and (for `moveAll`) its text
 * when the move rewrote its links.
 * @field from {string} the page
 * @field target {string} its new name, normalized
 * @field baseRev {int} the revision the user saw
 * @field rewritten {bool} whether `body` and `links` replace its text
 * @field body {string} its new text, when `rewritten`
 * @field links {list of string} the pages the new text links to
 * @field redirect {bool} whether the old name becomes a redirect (an
 *     anonymization's move leaves none)
 */
export def struct Move {
    from as string,
    target as string,
    baseRev as int,
    rewritten as bool init false,
    body as string init "",
    links as list of string init [],
    redirect as bool init true
};

/**
 * Move several pages and save the pages whose links were rewritten, in one
 * transaction: a folder with its subpages, every link to them changed at
 * once, or nothing.
 * @param st {Store} the store
 * @param moves {list of Move} the pages to move, the folder's page first
 * @param saves {list of Save} the other pages' new texts
 * @param a {Act} who (its `baseRev` is ignored: each Move and Save has its own)
 * @return {Saved} the first page's new revision and the last change id
 * @throws {Error} as `move` and `save`, for any of them; nothing is changed
 */
export func moveAll(st as Store, moves as list of Move, saves as list of Save, a as Act) as Saved {
    if (len($moves) == 0) {
        fail("value", "nothing to move");
    }
    def t as Tables init tables($st.dialect);
    def at as string init now();
    def tx as sql.Tx init sql.begin($st.conn);
    defer sql.rollback($tx);
    def s as orm.Session init orm.transaction($tx);
    def first as Saved;
    def last as int init 0;
    for (def m in $moves) {
        def done as Saved init moveIn($s, $t, $m, $a, $at);
        if ($m.from == $moves[0].from) {
            $first = $done;
        }
        $last = $done.changeId;
    }
    for (def sv in $saves) {
        $last = saveIn($s, $t, $sv, $at).changeId;
    }
    sql.commit($tx);
    $first.changeId = $last;
    return $first;
}

# moveIn is one page's move inside a caller's transaction.
func moveIn(s as orm.Session, t as Tables, m as Move, a as Act, at as string) as Saved {
    def from as string init $m.from;
    def target as string init $m.target;
    if ($from == $target) {
        fail("value", $from + " is already called that");
    }
    def row as map of string to string init pageIn($s, $t, $from);
    if (len($row) == 0 or isTrue($row["deleted"])) {
        fail("notfound", "no page " + $from);
    }
    if (maps.has($row, "redirect_to") and $row["redirect_to"] != "") {
        fail("value", $from + " is a redirect; edit it, or move " + $row["redirect_to"]);
    }
    def base as int init $m.baseRev;
    if (convert.toInt($row["rev"]) != $base) {
        fail("conflict", $from + " was saved since revision {$base}");
    }
    # A redirect under the new name gives way; another page does not.
    def q as orm.Query init orm.where(orm.from($t.pages), "name_key", "=", names.key($target));
    def taken as map of string to string init orm.first($s, orm.where($q, "name", "!=", $from));
    if (len($taken) > 0) {
        if (not maps.has($taken, "redirect_to") or $taken["redirect_to"] == "") {
            fail("conflict", "a page named like " + $target + " exists");
        }
        def gone as string init $taken["name"];
        orm.deleteWhere($s, $t.revisions, orm.where(orm.from($t.revisions), "page", "=", $gone));
        orm.deleteWhere($s, $t.links, orm.where(orm.from($t.links), "from_page", "=", $gone));
        orm.deleteWhere($s, $t.pages, orm.where(orm.from($t.pages), "name", "=", $gone));
    }
    def cur as Revision init revisionIn($s, $t, $from, $base);
    if ($m.rewritten) {
        $cur.body = $m.body;
    }
    orm.updateWhere(
        $s,
        $t.revisions,
        {"page": $target},
        orm.where(orm.from($t.revisions), "page", "=", $from));
    orm.updateWhere(
        $s,
        $t.links,
        {"from_page": $target},
        orm.where(orm.from($t.links), "from_page", "=", $from));
    orm.updateWhere(
        $s,
        $t.changes,
        {"page": $target},
        orm.where(orm.from($t.changes), "page", "=", $from));
    orm.updateWhere(
        $s,
        $t.proposals,
        {"page": $target},
        orm.where(orm.from($t.proposals), "page", "=", $from));
    orm.updateWhere(
        $s,
        $t.attachments,
        {"page": $target},
        orm.where(orm.from($t.attachments), "page", "=", $from));
    def rev as int init $base + 1;
    def pq as orm.Query init orm.where(orm.from($t.pages), "name", "=", $from);
    orm.updateWhere(
        $s,
        $t.pages,
        {"name": $target, "name_key": names.key($target), "rev": "{$rev}", "updated_at": $at},
        orm.where($pq, "rev", "=", "{$base}"));
    if ($m.rewritten) {
        setLinks($s, $t, $target, $m.links);
    }
    addRevision(
        $s,
        $t,
        Revision{
            page: $target,
            rev: $rev,
            format: $cur.format,
            body: $cur.body,
            author: $a.author,
            via: $a.via,
            createdAt: $at,
            comment: withComment("moved from " + $from, $a),
            baseRev: $base,
            sha256: ""
        });
    def id as int init addChange($s, $t, $target, $rev, $at);
    if ($m.redirect and names.key($from) != names.key($target)) {
        orm.insert(
            $s,
            $t.pages,
            {
                "name": $from,
                "name_key": names.key($from),
                "rev": "1",
                "title": $from,
                "deleted": "false",
                "redirect_to": $target,
                "updated_at": $at
            });
        addRevision(
            $s,
            $t,
            Revision{
                page: $from,
                rev: 1,
                format: $cur.format,
                body: "",
                author: $a.author,
                via: $a.via,
                createdAt: $at,
                comment: "moved to " + $target,
                baseRev: 0,
                sha256: ""
            });
        $id = addChange($s, $t, $from, 1, $at);
    } else {
        # No row under the old name: revision 0 tells the caches it is gone.
        $id = addChange($s, $t, $from, 0, $at);
    }
    return Saved{rev: $rev, changeId: $id};
}

/**
 * The page whose name has `name`'s key: how a name that differs only in
 * case finds its page.
 * @param st {Store} the store
 * @param name {string} a normalized name
 * @return {string} the page's name, `""` for none
 */
export func byKey(st as Store, name as string) as string {
    def t as Tables init tables($st.dialect);
    def q as orm.Query init orm.where(orm.from($t.pages), "name_key", "=", names.key($name));
    def r as map of string to string init orm.first(orm.session($st.conn), $q);
    if (len($r) == 0) {
        return "";
    }
    return $r["name"];
}

/**
 * One line of the recent changes.
 * @field id {int} the change id
 * @field page {string} the page, under its current name
 * @field rev {int} the revision
 * @field createdAt {string} when, ISO 8601 UTC
 * @field author {string} who
 * @field via {string} how
 * @field comment {string} the edit comment
 * @field size {int} the text's length in bytes
 */
export def struct Recent {
    id as int,
    page as string,
    rev as int,
    createdAt as string,
    author as string,
    via as string,
    comment as string,
    size as int
};

/**
 * The latest changes, newest first: every save, move and delete.
 * @param st {Store} the store
 * @param max {int} at most this many
 * @return {list of Recent} the changes
 */
export func recent(st as Store, max as int) as list of Recent {
    def t as Tables init tables($st.dialect);
    def s as orm.Session init orm.session($st.conn);
    def q as orm.Query init orm.where(orm.from($t.changes), "rev", ">", "0");
    def out as list of Recent;
    for (def c in orm.all($s, orm.limit(orm.orderBy($q, "id", "desc"), $max))) {
        def rq as orm.Query init orm.where(orm.from($t.revisions), "page", "=", $c["page"]);
        def r as map of string to string init orm.first($s, orm.where($rq, "rev", "=", $c["rev"]));
        if (len($r) == 0) {
            # A redirect replaced by a later move: its revision is gone.
            continue;
        }
        $out[] = Recent{
            id: convert.toInt($c["id"]),
            page: $c["page"],
            rev: convert.toInt($c["rev"]),
            createdAt: $r["created_at"],
            author: $r["author"],
            via: $r["via"],
            comment: $r["comment"],
            size: len(encoding.encode("utf-8", $r["body"]))
        };
    }
    return $out;
}

/**
 * One line of a page's history: a revision without its text.
 * @field rev {int} the revision
 * @field format {string} its format
 * @field size {int} its text's length in bytes
 * @field author {string} who saved it
 * @field via {string} how
 * @field createdAt {string} when, ISO 8601 UTC
 * @field comment {string} the edit comment
 * @field purged {bool} whether its text was purged
 */
export def struct HistoryLine {
    rev as int,
    format as string,
    size as int,
    author as string,
    via as string,
    createdAt as string,
    comment as string,
    purged as bool init false
};

/**
 * A page's revisions, newest first.
 * @param st {Store} the store
 * @param name {string} a normalized name
 * @return {list of HistoryLine} the revisions
 */
export func history(st as Store, name as string) as list of HistoryLine {
    def t as Tables init tables($st.dialect);
    # The texts' sizes from the database: a long history is not read whole.
    def q as orm.Query init orm.select(
        orm.from($t.revisions),
        ["rev", "format", "author", "via", "created_at", "comment", "purged"]);
    $q = orm.selectLength(orm.where($q, "page", "=", $name), "body", "size");
    def out as list of HistoryLine;
    for (def r in orm.all(orm.session($st.conn), orm.orderBy($q, "rev", "desc"))) {
        $out[] = HistoryLine{
            rev: convert.toInt($r["rev"]),
            format: $r["format"],
            size: convert.toInt($r["size"]),
            author: $r["author"],
            via: $r["via"],
            createdAt: $r["created_at"],
            comment: $r["comment"],
            purged: isTrue($r["purged"])
        };
    }
    return $out;
}

func toUser(r as map of string to string) as User {
    def u as User;
    $u.name = $r["name"];
    $u.mustChange = isTrue($r["must_change"]);
    for (def f in ["password_hash", "email", "last_seen_at"]) {
        if (not maps.has($r, $f)) {
            $r[$f] = "";
        }
    }
    $u.passwordHash = $r["password_hash"];
    $u.email = $r["email"];
    $u.lastSeenAt = $r["last_seen_at"];
    return $u;
}

/**
 * Whether a user of that name exists.
 * @param st {Store} the store
 * @param name {string} the user name
 * @return {bool} true when it does
 */
export func hasUser(st as Store, name as string) as bool {
    def t as Tables init tables($st.dialect);
    return orm.exists(orm.session($st.conn), orm.where(orm.from($t.users), "name", "=", $name));
}

/**
 * A user.
 * @param st {Store} the store
 * @param name {string} the user name
 * @return {User} the user
 * @throws {Error} kind "notfound" when there is no such user
 */
export func user(st as Store, name as string) as User {
    def t as Tables init tables($st.dialect);
    def r as map of string to string init orm.first(
        orm.session($st.conn),
        orm.where(orm.from($t.users), "name", "=", $name));
    if (len($r) == 0) {
        fail("notfound", "no user " + $name);
    }
    return toUser($r);
}

/**
 * Every user, by name.
 * @param st {Store} the store
 * @return {list of User} the users
 */
export func users(st as Store) as list of User {
    def t as Tables init tables($st.dialect);
    def out as list of User;
    for (def r in orm.all(orm.session($st.conn), orm.orderBy(orm.from($t.users), "name", "asc"))) {
        $out[] = toUser($r);
    }
    return $out;
}

/**
 * Add a user.
 * @param st {Store} the store
 * @param u {User} the user, its password already hashed
 * @throws {Error} kind "conflict" when the name is taken
 */
export func addUser(st as Store, u as User) as null {
    def t as Tables init tables($st.dialect);
    if (hasUser($st, $u.name)) {
        fail("conflict", "there is a user " + $u.name + " already");
    }
    def row as map of string to string init {
        "name": $u.name,
        "must_change": convert.toString($u.mustChange),
        "created_at": now()
    };
    if ($u.passwordHash != "") {
        $row["password_hash"] = $u.passwordHash;
    }
    if ($u.email != "") {
        $row["email"] = $u.email;
    }
    orm.insert(orm.session($st.conn), $t.users, $row);
}

# updateUser sets columns of one user, refusing a user that does not exist.
func updateUser(st as Store, name as string, set as map of string to string) as null {
    def t as Tables init tables($st.dialect);
    def q as orm.Query init orm.where(orm.from($t.users), "name", "=", $name);
    if (orm.updateWhere(orm.session($st.conn), $t.users, $set, $q).affected != 1) {
        fail("notfound", "no user " + $name);
    }
}

/**
 * Set a user's password hash.
 * @param st {Store} the store
 * @param name {string} the user
 * @param passwordHash {string} the new hash
 * @param mustChange {bool} whether it must be changed at the next sign-in
 * @throws {Error} kind "notfound" when there is no such user
 */
export func setPassword(
    st as Store,
    name as string,
    passwordHash as string,
    mustChange as bool) as null {
    updateUser(
        $st,
        $name,
        {"password_hash": $passwordHash, "must_change": convert.toString($mustChange)});
}

/**
 * Record a sign-in.
 * @param st {Store} the store
 * @param name {string} the user
 */
export func signedIn(st as Store, name as string) as null {
    updateUser($st, $name, {"last_seen_at": now()});
}

/**
 * Remove a user. Their revisions keep their name.
 * @param st {Store} the store
 * @param name {string} the user
 * @throws {Error} kind "notfound" when there is no such user
 */
export func removeUser(st as Store, name as string) as null {
    def t as Tables init tables($st.dialect);
    def tx as sql.Tx init sql.begin($st.conn);
    defer sql.rollback($tx);
    def s as orm.Session init orm.transaction($tx);
    if (not dropUser($s, $t, $name)) {
        fail("notfound", "no user " + $name);
    }
    sql.commit($tx);
}

# dropUser removes a user's row, memberships, proposals, tokens and presence;
# false when there was no such user.
func dropUser(s as orm.Session, t as Tables, name as string) as bool {
    # Read before the delete: the memberships go with the user.
    def mq as orm.Query init orm.where(orm.from($t.members), "user_name", "=", $name);
    def wasAdmin as bool init lists.contains(orm.pluck($s, $mq, "group_name"), perm.ADMINS);
    def q as orm.Query init orm.where(orm.from($t.users), "name", "=", $name);
    if (orm.deleteWhere($s, $t.users, $q).affected != 1) {
        return false;
    }
    # Their memberships, proposals and tokens go with them (foreign keys);
    # presence is removed here.
    orm.deleteWhere($s, $t.presence, orm.where(orm.from($t.presence), "user_name", "=", $name));
    if ($wasAdmin) {
        lastAdminCheck($s, $t);
    }
    return true;
}

/** The folder of personal spaces: `User/alice` and `User/alice/...`. */
export def const USER_PAGES as string init "User/";

/**
 * The names of a page and its subpages (deleted pages and redirects too),
 * by key: `Project1` and `project1/...`.
 * @param st {Store} the store
 * @param name {string} a normalized name
 * @return {list of string} the names, the page itself first when it exists
 */
export func pagesUnder(st as Store, name as string) as list of string {
    return under(orm.session($st.conn), tables($st.dialect), $name);
}

func under(s as orm.Session, t as Tables, name as string) as list of string {
    def k as string init names.key($name);
    def own as list of string;
    def subs as list of string;
    for (def r in orm.all($s, orm.orderBy(orm.from($t.pages), "name", "asc"))) {
        if ($r["name_key"] == $k) {
            $own[] = $r["name"];
        } elseif (strings.startsWith($r["name_key"], $k + "/")) {
            $subs[] = $r["name"];
        }
    }
    for (def x in $subs) {
        $own[] = $x;
    }
    return $own;
}

# renameIn gives a page a new name everywhere lore keeps it, with no
# revision and no redirect (an anonymization must not leave the old name),
# and a change for each name, so the caches drop the old and read the new.
func renameIn(
    s as orm.Session,
    t as Tables,
    from as string,
    target as string,
    at as string) as null {
    def row as map of string to string init pageIn($s, $t, $from);
    if (len($row) == 0) {
        return;
    }
    if (keyTaken($s, $t, $target, $from)) {
        fail("conflict", "a page named like " + $target + " exists");
    }
    orm.updateWhere(
        $s,
        $t.revisions,
        {"page": $target},
        orm.where(orm.from($t.revisions), "page", "=", $from));
    orm.updateWhere(
        $s,
        $t.links,
        {"from_page": $target},
        orm.where(orm.from($t.links), "from_page", "=", $from));
    # Links to it from other pages keep the old name, as their texts do: they
    # are missing links now.
    orm.updateWhere(
        $s,
        $t.changes,
        {"page": $target},
        orm.where(orm.from($t.changes), "page", "=", $from));
    orm.updateWhere(
        $s,
        $t.proposals,
        {"page": $target},
        orm.where(orm.from($t.proposals), "page", "=", $from));
    orm.updateWhere(
        $s,
        $t.attachments,
        {"page": $target},
        orm.where(orm.from($t.attachments), "page", "=", $from));
    orm.updateWhere(
        $s,
        $t.pages,
        {"redirect_to": $target},
        orm.where(orm.from($t.pages), "redirect_to", "=", $from));
    orm.updateWhere(
        $s,
        $t.pages,
        {"name": $target, "name_key": names.key($target)},
        orm.where(orm.from($t.pages), "name", "=", $from));
    addChange($s, $t, $from, 0, $at);
    addChange($s, $t, $target, convert.toInt($row["rev"]), $at);
}

/** What `anonymize` writes instead of a name: `former user 7`. */
export def const FORMER_USER as string init "former user ";

/**
 * Remove a user, if there still is one, and replace their name everywhere
 * lore keeps it: as the author of every revision, among a proposal's editors,
 * in the audit's earlier lines; a revision saved with one of their tokens
 * says `via: token` without its name. The placeholder (`former user 7`) is
 * no user name, so it cannot be taken by a new user. Recorded in the audit.
 * Works also for a user removed earlier without it.
 * @param st {Store} the store
 * @param name {string} the user name
 * @param by {string} who asks (an admin, or `console`)
 * @param reason {string} why, for the audit
 * @return {string} the placeholder
 * @throws {Error} kind "notfound" when there is no such user and no revision
 *     of theirs; "value" for an empty reason
 */
export func anonymize(st as Store, name as string, by as string, reason as string) as string {
    if (strings.trim($reason) == "") {
        fail("value", "anonymizing needs a reason, for the audit");
    }
    def t as Tables init tables($st.dialect);
    def tx as sql.Tx init sql.begin($st.conn);
    defer sql.rollback($tx);
    def s as orm.Session init orm.transaction($tx);
    def tokens as list of string init orm.pluck(
        $s,
        orm.where(orm.from($t.tokens), "user_name", "=", $name),
        "name");
    def wasUser as bool init dropUser($s, $t, $name);
    def authored as orm.Query init orm.where(orm.from($t.revisions), "author", "=", $name);
    if (not $wasUser and not orm.exists($s, $authored)) {
        fail("notfound", "no user " + $name + " and no revision of theirs");
    }
    def done as orm.Query init orm.where(orm.from($t.audit), "action", "=", "anonymize");
    def former as int init orm.countRows($s, $done) + 1;
    def placeholder as string init FORMER_USER + "{$former}";
    orm.updateWhere($s, $t.revisions, {"author": $placeholder}, $authored);
    # Their personal space, renamed without a trace of the name.
    def at as string init now();
    def space as string init USER_PAGES + $name;
    for (def p in under($s, $t, $space)) {
        renameIn($s, $t, $p, USER_PAGES + $placeholder + $p[len($space)..], $at);
    }
    for (def tk in $tokens) {
        orm.updateWhere(
            $s,
            $t.revisions,
            {"via": "token"},
            orm.where(orm.from($t.revisions), "via", "=", "token " + $tk));
    }
    for (def r in orm.all($s, orm.from($t.proposals))) {
        def editors as list of string;
        def changed as bool;
        for (def e in strings.split($r["editors"], ",")) {
            if ($e == $name) {
                $editors[] = $placeholder;
                $changed = true;
            } else {
                $editors[] = $e;
            }
        }
        if ($changed) {
            orm.updateWhere(
                $s,
                $t.proposals,
                {"editors": strings.join($editors, ",")},
                orm.where(orm.from($t.proposals), "id", "=", $r["id"]));
        }
    }
    orm.updateWhere(
        $s,
        $t.audit,
        {"user_name": $placeholder},
        orm.where(orm.from($t.audit), "user_name", "=", $name));
    orm.updateWhere(
        $s,
        $t.audit,
        {"done_by": $placeholder},
        orm.where(orm.from($t.audit), "done_by", "=", $name));
    addAudit($s, $t, "anonymize", "", 0, $placeholder, $by, $reason);
    republish($s, $t);
    sql.commit($tx);
    return $placeholder;
}

# republish marks every publish target behind, so a purge or an
# anonymization reaches the published copies at the next publish (`serve
# --publish` does it at once): neither makes a change id.
func republish(s as orm.Session, t as Tables) as null {
    orm.updateWhere(
        $s,
        $t.publishes,
        {"last_change_id": "0"},
        orm.from($t.publishes),
        orm.UpdateWhereOptions{allRows: true});
}

func addAudit(
    s as orm.Session,
    t as Tables,
    action as string,
    page as string,
    rev as int,
    user as string,
    by as string,
    reason as string) as null {
    orm.insert(
        $s,
        $t.audit,
        {
            "action": $action,
            "page": $page,
            "rev": "{$rev}",
            "user_name": $user,
            "done_by": $by,
            "reason": $reason,
            "created_at": now()
        });
}

/**
 * Purge one revision: its text becomes `""` and it is marked purged, for a
 * pasted secret, spam or a removal the law requires. It stays in the history;
 * its checksum stays that of the old text. The current revision cannot be
 * purged: save a new one (or delete the page) first. Recorded in the audit.
 * @param st {Store} the store
 * @param name {string} the page
 * @param rev {int} the revision
 * @param by {string} who purges (an admin, or `console`)
 * @param reason {string} why, for the audit
 * @throws {Error} kind "notfound" for no such revision; "value" for the
 *     current revision, one purged already, or an empty reason
 */
export func purge(st as Store, name as string, rev as int, by as string, reason as string) as null {
    if (strings.trim($reason) == "") {
        fail("value", "a purge needs a reason, for the audit");
    }
    def t as Tables init tables($st.dialect);
    def tx as sql.Tx init sql.begin($st.conn);
    defer sql.rollback($tx);
    def s as orm.Session init orm.transaction($tx);
    def r as Revision init revisionIn($s, $t, $name, $rev);
    if ($r.purged) {
        fail("value", "revision {$rev} of " + $name + " is purged already");
    }
    def p as map of string to string init pageIn($s, $t, $name);
    if (convert.toInt($p["rev"]) == $rev) {
        fail(
            "value",
            "revision {$rev} is the current text of " + $name +
                ": save a new revision (or delete the page) first, then purge this one");
    }
    def q as orm.Query init orm.where(orm.from($t.revisions), "page", "=", $name);
    orm.updateWhere(
        $s,
        $t.revisions,
        {"body": "", "purged": "true"},
        orm.where($q, "rev", "=", "{$rev}"));
    # A file's bytes of that revision go too.
    orm.deleteWhere(
        $s,
        $t.attachments,
        orm.where(orm.where(orm.from($t.attachments), "page", "=", $name), "rev", "=", "{$rev}"));
    addAudit($s, $t, "purge", $name, $rev, $r.author, $by, $reason);
    republish($s, $t);
    sql.commit($tx);
}

/**
 * One line of the audit.
 * @field action {string} `purge` or `anonymize`
 * @field page {string} the page, `""` for an anonymization
 * @field rev {int} the revision, 0 for an anonymization
 * @field user {string} whose text or name it was (a placeholder once
 *     anonymized)
 * @field by {string} who did it
 * @field reason {string} why
 * @field createdAt {string} when, ISO 8601 UTC
 */
export def struct Audit {
    action as string,
    page as string,
    rev as int,
    user as string,
    by as string,
    reason as string,
    createdAt as string
};

/**
 * The audit, oldest first.
 * @param st {Store} the store
 * @return {list of Audit} every purge and anonymization
 */
export func audit(st as Store) as list of Audit {
    def t as Tables init tables($st.dialect);
    def out as list of Audit;
    for (def r in orm.all(orm.session($st.conn), orm.orderBy(orm.from($t.audit), "id", "asc"))) {
        $out[] = Audit{
            action: $r["action"],
            page: $r["page"],
            rev: convert.toInt($r["rev"]),
            user: $r["user_name"],
            by: $r["done_by"],
            reason: $r["reason"],
            createdAt: $r["created_at"]
        };
    }
    return $out;
}

/**
 * How much the wiki holds, for the metrics: counted in the database, so the
 * same in every process.
 * @field pages {int} pages that are neither deleted nor redirects
 * @field deleted {int} deleted pages
 * @field redirects {int} redirect pages (left by moves)
 * @field revisions {int} every revision
 * @field purged {int} of them, purged
 * @field users {int} users (in `sso` mode, those seen)
 * @field groups {int} groups
 * @field tokens {int} API tokens
 * @field drafts {int} proposals in draft
 * @field reviews {int} proposals waiting for review
 * @field editing {int} edit forms open now (presence not expired)
 * @field lastChange {int} the newest change id: every save, ever
 */
export def struct Counts {
    pages as int,
    deleted as int,
    redirects as int,
    revisions as int,
    purged as int,
    users as int,
    groups as int,
    tokens as int,
    drafts as int,
    reviews as int,
    editing as int,
    lastChange as int
};

/**
 * Count what the wiki holds.
 * @param st {Store} the store
 * @return {Counts} the counts
 */
export func counts(st as Store) as Counts {
    def t as Tables init tables($st.dialect);
    def s as orm.Session init orm.session($st.conn);
    def c as Counts;
    def all as int init orm.countRows($s, orm.from($t.pages));
    $c.deleted = orm.countRows($s, orm.where(orm.from($t.pages), "deleted", "=", "true"));
    $c.redirects = orm.countRows($s, orm.where(orm.from($t.pages), "redirect_to", "!=", ""));
    $c.pages = $all - $c.deleted - $c.redirects;
    $c.revisions = orm.countRows($s, orm.from($t.revisions));
    $c.purged = orm.countRows($s, orm.where(orm.from($t.revisions), "purged", "=", "true"));
    $c.users = orm.countRows($s, orm.from($t.users));
    $c.groups = orm.countRows($s, orm.from($t.groups));
    $c.tokens = orm.countRows($s, orm.from($t.tokens));
    $c.drafts = orm.countRows($s, orm.where(orm.from($t.proposals), "state", "=", "draft"));
    $c.reviews = orm.countRows($s, orm.where(orm.from($t.proposals), "state", "=", "review"));
    $c.editing = orm.countRows($s, orm.where(orm.from($t.presence), "expires_at", ">", now()));
    $c.lastChange = lastChange($st);
    return $c;
}

/**
 * A file page's file: what an upload stored.
 * @field page {string} the file page
 * @field rev {int} the revision that uploaded it
 * @field contentType {string} its media type
 * @field size {int} its length in bytes
 * @field sha256 {string} its SHA-256, hex
 * @field width {int} an image's width in pixels, 0 for another file
 * @field height {int} an image's height, 0 for another file
 * @field data {bytes} the file
 */
export def struct File {
    page as string,
    rev as int,
    contentType as string,
    size as int,
    sha256 as string,
    width as int,
    height as int,
    data as bytes
};

/**
 * An upload: a file for a file page.
 * @field name {string} the page, normalized (its name is the file's:
 *     `Project1/schema.png`)
 * @field contentType {string} the file's media type
 * @field data {bytes} the file
 * @field width {int} an image's width, 0 for another file
 * @field height {int} an image's height, 0 for another file
 * @field author {string} who uploads
 * @field via {string} how
 * @field comment {string} the revision's comment
 * @field baseRev {int} the page's revision the uploader saw, 0 for a new page
 */
export def struct Upload {
    name as string,
    contentType as string,
    data as bytes,
    width as int init 0,
    height as int init 0,
    author as string,
    via as string,
    comment as string,
    baseRev as int
};

/**
 * Store an upload as a new revision of its file page, in one transaction:
 * the page's text (its description) stays as it is, the file is the new
 * one. A new page starts with no description.
 * @param st {Store} the store
 * @param u {Upload} the upload
 * @return {Saved} the new revision and its change id
 * @throws {Error} kind "conflict" as `save`
 */
export func addFile(st as Store, u as Upload) as Saved {
    def t as Tables init tables($st.dialect);
    def at as string init now();
    def tx as sql.Tx init sql.begin($st.conn);
    defer sql.rollback($tx);
    def s as orm.Session init orm.transaction($tx);
    def body as string init "";
    def format as string init "markdown";
    def title as string init $u.name;
    def links as list of string;
    if ($u.baseRev > 0) {
        def cur as Revision init revisionIn($s, $t, $u.name, $u.baseRev);
        $body = $cur.body;
        $format = $cur.format;
        $links = orm.pluck($s, orm.where(orm.from($t.links), "from_page", "=", $u.name), "to_page");
        $title = pageIn($s, $t, $u.name)["title"];
    }
    def saved as Saved init saveIn(
        $s,
        $t,
        Save{
            name: $u.name,
            format: $format,
            body: $body,
            title: $title,
            links: $links,
            author: $u.author,
            via: $u.via,
            comment: $u.comment,
            baseRev: $u.baseRev
        },
        $at);
    orm.insert(
        $s,
        $t.attachments,
        {
            "page": $u.name,
            "rev": "{$saved.rev}",
            "content_type": $u.contentType,
            "size": "{len($u.data)}",
            "sha256": encoding.toText("hex", hash.compute("sha256", $u.data)),
            "width": "{$u.width}",
            "height": "{$u.height}",
            "data": encoding.toText("base64", $u.data)
        });
    sql.commit($tx);
    return $saved;
}

func toFile(r as map of string to string) as File {
    return File{
        page: $r["page"],
        rev: convert.toInt($r["rev"]),
        contentType: $r["content_type"],
        size: convert.toInt($r["size"]),
        sha256: $r["sha256"],
        width: convert.toInt($r["width"]),
        height: convert.toInt($r["height"]),
        data: encoding.fromText("base64", $r["data"])
    };
}

/**
 * A file page's file as of a revision: the newest upload at or before it.
 * @param st {Store} the store
 * @param name {string} the page
 * @param rev {int} the revision, 0 for the newest
 * @return {File} the file; `rev` 0 when the page has none
 */
export func file(st as Store, name as string, rev as int) as File {
    def t as Tables init tables($st.dialect);
    def q as orm.Query init orm.where(orm.from($t.attachments), "page", "=", $name);
    if ($rev > 0) {
        $q = orm.where($q, "rev", "<=", "{$rev}");
    }
    def r as map of string to string init orm.first(
        orm.session($st.conn),
        orm.limit(orm.orderBy($q, "rev", "desc"), 1));
    if (len($r) == 0) {
        def none as File;
        return $none;
    }
    return toFile($r);
}

/**
 * Whether a page is a file page: it has an upload.
 * @param st {Store} the store
 * @param name {string} the page
 * @return {bool} true when it has
 */
export func isFile(st as Store, name as string) as bool {
    def t as Tables init tables($st.dialect);
    return orm.exists(
        orm.session($st.conn),
        orm.where(orm.from($t.attachments), "page", "=", $name));
}

/**
 * The file pages, by name: what the caches keep to know a file from a page.
 * @param st {Store} the store
 * @return {list of string} the names
 */
export func filePages(st as Store) as list of string {
    def t as Tables init tables($st.dialect);
    def q as orm.Query init orm.distinct(orm.select(orm.from($t.attachments), ["page"]));
    return lists.sort(orm.pluck(orm.session($st.conn), $q, "page"));
}

/**
 * The tables a dump holds, in the order `load` writes them. Presence (who has
 * an edit form open) is left out: it is gone in a minute anyway.
 */
export def const DUMP_TABLES as list of string init [
    "pages",
    "revisions",
    "links",
    "counters",
    "changes",
    "users",
    "groups",
    "members",
    "grants",
    "policies",
    "proposals",
    "publishes",
    "tokens",
    "audit",
    "attachments"
];

/**
 * One of the tables a dump holds, by name.
 * @param t {Tables} the tables
 * @param name {string} one of `DUMP_TABLES`
 * @return {orm.Schema} its schema
 * @throws {Error} kind "value" for another name
 */
export func dumpTable(t as Tables, name as string) as orm.Schema {
    match ($name) {
        when "pages" { return $t.pages; }
        when "revisions" { return $t.revisions; }
        when "links" { return $t.links; }
        when "counters" { return $t.counters; }
        when "changes" { return $t.changes; }
        when "users" { return $t.users; }
        when "groups" { return $t.groups; }
        when "members" { return $t.members; }
        when "grants" { return $t.grants; }
        when "policies" { return $t.policies; }
        when "proposals" { return $t.proposals; }
        when "publishes" { return $t.publishes; }
        when "tokens" { return $t.tokens; }
        when "audit" { return $t.audit; }
        when "attachments" { return $t.attachments; }
        else { fail("value", "no table " + $name + " in a dump"); }
    }
    return $t.pages;
}

# portable writes a row as any dialect reads it back: booleans as `true` /
# `false` (PostgreSQL may give `t`, MySQL `1`); a NULL stays a missing key.
func portable(schema as orm.Schema, r as map of string to string) as map of string to string {
    def out as map of string to string init $r;
    for (def c in $schema.columns) {
        if ($c.kind == orm.ColumnKind.Bool and maps.has($out, $c.name)) {
            $out[$c.name] = convert.toString(isTrue($out[$c.name]));
        }
    }
    return $out;
}

/**
 * Every row of one table, by its primary key, with booleans written
 * `true` / `false`: what `lore dump` writes.
 * @param st {Store} the store
 * @param table {string} one of `DUMP_TABLES`
 * @return {list of map of string to string} the rows; a NULL column is missing
 */
export func rows(st as Store, table as string) as list of map of string to string {
    def schema as orm.Schema init dumpTable(tables($st.dialect), $table);
    def out as list of map of string to string;
    def q as orm.Query init orm.orderBy(orm.from($schema), $schema.primaryKey, "asc");
    for (def r in orm.all(orm.session($st.conn), $q)) {
        $out[] = portable($schema, $r);
    }
    return $out;
}

/**
 * Whether the wiki holds nothing yet: no page, revision, user or token (the
 * preset groups `migrate` makes do not count).
 * @param st {Store} the store
 * @return {bool} true when it is empty
 */
export func empty(st as Store) as bool {
    def t as Tables init tables($st.dialect);
    def s as orm.Session init orm.session($st.conn);
    for (def schema in [$t.pages, $t.revisions, $t.users, $t.tokens, $t.proposals]) {
        if (orm.exists($s, orm.from($schema))) {
            return false;
        }
    }
    return true;
}

/**
 * Write a dump's rows into an empty, migrated wiki, in one transaction: the
 * preset groups, their grants and the change counter `migrate` made are
 * replaced by the dump's. A surrogate `id` (an auto-increment column) is
 * left to the database, rows going in in their old order; so a proposal gets
 * a new id when the old ones had gaps.
 * @param st {Store} the store
 * @param byTable {map of string to list of map of string to string} each
 *     table's rows
 * @return {int} how many rows were written
 * @throws {Error} kind "value" when the wiki is not empty or a table is no
 *     dump table
 */
export func load(st as Store, byTable as map of string to list of map of string to string) as int {
    if (not empty($st)) {
        fail("value", "the database holds a wiki already: lore load needs an empty one");
    }
    def t as Tables init tables($st.dialect);
    for (def name in maps.keys($byTable)) {
        dumpTable($t, $name);
    }
    def tx as sql.Tx init sql.begin($st.conn);
    defer sql.rollback($tx);
    def s as orm.Session init orm.transaction($tx);
    for (def schema in [
        $t.groups,
        $t.members,
        $t.grants,
        $t.policies,
        $t.counters,
        $t.publishes,
        $t.audit
    ]) {
        orm.deleteWhere($s, $schema, orm.from($schema), orm.WhereOptions{allRows: true});
    }
    def n as int;
    for (def name in DUMP_TABLES) {
        if (not maps.has($byTable, $name)) {
            continue;
        }
        def schema as orm.Schema init dumpTable($t, $name);
        def surrogate as string init "";
        for (def c in $schema.columns) {
            if ($c.autoIncrement) {
                $surrogate = $c.name;
            }
        }
        for (def r in $byTable[$name]) {
            def row as map of string to string init $r;
            if ($surrogate != "" and maps.has($row, $surrogate)) {
                $row = maps.delete($row, $surrogate);
            }
            orm.insert($s, $schema, $row);
            $n = $n + 1;
        }
    }
    sql.commit($tx);
    return $n;
}

/**
 * Drop every table lore made and sqlmigrate's own: for the store tests'
 * scratch database only.
 * @param st {Store} the store
 */
export func dropAll(st as Store) as null {
    for (def table in [
        "attachments",
        "audit",
        "tokens",
        "publishes",
        "proposals",
        "policies",
        "grants",
        "members",
        "groups",
        "presence",
        "users",
        "changes",
        "counters",
        "links",
        "revisions",
        "pages",
        "schema_migrations"
    ]) {
        sql.exec($st.conn, orm.dropTable($table, $st.dialect, orm.DropOptions{ifExists: true}));
    }
}

/**
 * Someone with a page's edit form open.
 * @field user {string} who
 * @field since {string} since when, ISO 8601 UTC
 */
export def struct Editor {
    user as string,
    since as string
};

# later is the time `seconds` from now, as `now` writes it.
func later(seconds as int) as string {
    def t as time.Time init time.add(time.utc(), time.fromSeconds($seconds));
    return regex.replace('\.[0-9]+Z$', time.iso($t), "Z");
}

/**
 * Record that `user` has `page`'s edit form open, for `seconds` more; a
 * record from before keeps its start. Expired records are dropped on the
 * way.
 * @param st {Store} the store
 * @param page {string} the page
 * @param user {string} who
 * @param seconds {int} how long the record lasts without a renewal
 */
export func editing(st as Store, page as string, user as string, seconds as int) as null {
    def t as Tables init tables($st.dialect);
    def s as orm.Session init orm.session($st.conn);
    def at as string init now();
    orm.deleteWhere($s, $t.presence, orm.where(orm.from($t.presence), "expires_at", "<", $at));
    # A heartbeat renews the row; `since` stays the first one's.
    orm.upsert(
        $s,
        $t.presence,
        {"page": $page, "user_name": $user, "since": $at, "expires_at": later($seconds)},
        ["page", "user_name"],
        orm.UpsertOptions{keep: ["since"]});
}

/**
 * Forget that `user` has `page`'s edit form open.
 * @param st {Store} the store
 * @param page {string} the page
 * @param user {string} who
 */
export func leftEditing(st as Store, page as string, user as string) as null {
    def t as Tables init tables($st.dialect);
    def q as orm.Query init orm.where(orm.from($t.presence), "page", "=", $page);
    orm.deleteWhere(orm.session($st.conn), $t.presence, orm.where($q, "user_name", "=", $user));
}

/**
 * Who has `page`'s edit form open now, longest first.
 * @param st {Store} the store
 * @param page {string} the page
 * @return {list of Editor} the editors
 */
export func editors(st as Store, page as string) as list of Editor {
    def t as Tables init tables($st.dialect);
    def q as orm.Query init orm.where(orm.from($t.presence), "page", "=", $page);
    $q = orm.where($q, "expires_at", ">=", now());
    def out as list of Editor;
    for (def r in orm.all(orm.session($st.conn), orm.orderBy($q, "since", "asc"))) {
        $out[] = Editor{user: $r["user_name"], since: $r["since"]};
    }
    return $out;
}

# --- groups, grants and policies -------------------------------------------------

/**
 * A group and its members.
 * @field name {string} the group
 * @field description {string} what it is for
 * @field members {list of string} its users, by name (`static` mode)
 */
export def struct Group {
    name as string,
    description as string,
    members as list of string
};

/**
 * A prefix's review policy.
 * @field prefix {string} the prefix, `""` for all
 * @field review {string} `optional` or `required`
 */
export def struct Policy {
    prefix as string,
    review as string
};

# lastAdminCheck refuses a change that leaves the admins' group empty.
func lastAdminCheck(s as orm.Session, t as Tables) as null {
    def q as orm.Query init orm.where(orm.from($t.members), "group_name", "=", perm.ADMINS);
    if (not orm.exists($s, $q)) {
        fail("value", "the wiki would have no admin left");
    }
}

/**
 * Every group with its members, by name.
 * @param st {Store} the store
 * @return {list of Group} the groups
 */
export func groups(st as Store) as list of Group {
    def t as Tables init tables($st.dialect);
    def s as orm.Session init orm.session($st.conn);
    def members as map of string to list of string;
    for (def m in orm.all($s, orm.orderBy(orm.from($t.members), "user_name", "asc"))) {
        if (not maps.has($members, $m["group_name"])) {
            $members[$m["group_name"]] = [];
        }
        $members[$m["group_name"]][] = $m["user_name"];
    }
    def out as list of Group;
    for (def r in orm.all($s, orm.orderBy(orm.from($t.groups), "name", "asc"))) {
        def g as Group init Group{name: $r["name"], description: $r["description"], members: []};
        if (maps.has($members, $g.name)) {
            $g.members = $members[$g.name];
        }
        $out[] = $g;
    }
    return $out;
}

/**
 * Whether a group exists.
 * @param st {Store} the store
 * @param name {string} the group
 * @return {bool} true when it does
 */
export func hasGroup(st as Store, name as string) as bool {
    def t as Tables init tables($st.dialect);
    return orm.exists(orm.session($st.conn), orm.where(orm.from($t.groups), "name", "=", $name));
}

/**
 * Add a group.
 * @param st {Store} the store
 * @param name {string} the group, a user name's shape
 * @param description {string} what it is for
 * @throws {Error} kind "conflict" when it exists
 */
export func addGroup(st as Store, name as string, description as string) as null {
    def t as Tables init tables($st.dialect);
    if (hasGroup($st, $name)) {
        fail("conflict", "there is a group " + $name + " already");
    }
    orm.insert(
        orm.session($st.conn),
        $t.groups,
        {"name": $name, "description": $description, "created_at": now()});
}

/**
 * Remove a group, its members and its grants.
 * @param st {Store} the store
 * @param name {string} the group
 * @throws {Error} kind "notfound" for no such group, "value" for the admins
 */
export func removeGroup(st as Store, name as string) as null {
    if ($name == perm.ADMINS) {
        fail("value", "the admins' group cannot be removed");
    }
    def t as Tables init tables($st.dialect);
    def tx as sql.Tx init sql.begin($st.conn);
    defer sql.rollback($tx);
    def s as orm.Session init orm.transaction($tx);
    def q as orm.Query init orm.where(orm.from($t.groups), "name", "=", $name);
    if (orm.deleteWhere($s, $t.groups, $q).affected != 1) {
        fail("notfound", "no group " + $name);
    }
    # Its members and grants go with it (foreign keys).
    sql.commit($tx);
}

/**
 * Put a user in a group (no change when they are in it).
 * @param st {Store} the store
 * @param group {string} the group
 * @param user {string} the user
 * @throws {Error} kind "notfound" for no such group or user
 */
export func addMember(st as Store, group as string, user as string) as null {
    if (not hasGroup($st, $group)) {
        fail("notfound", "no group " + $group);
    }
    if (not hasUser($st, $user)) {
        fail("notfound", "no user " + $user);
    }
    if (lists.contains(userGroups($st, $user), $group)) {
        return;
    }
    def t as Tables init tables($st.dialect);
    orm.insert(orm.session($st.conn), $t.members, {"group_name": $group, "user_name": $user});
}

/**
 * Take a user out of a group.
 * @param st {Store} the store
 * @param group {string} the group
 * @param user {string} the user
 * @throws {Error} kind "notfound" when they are not in it, "value" when the
 *     admins' group would be left empty
 */
export func removeMember(st as Store, group as string, user as string) as null {
    def t as Tables init tables($st.dialect);
    def tx as sql.Tx init sql.begin($st.conn);
    defer sql.rollback($tx);
    def s as orm.Session init orm.transaction($tx);
    def q as orm.Query init orm.where(orm.from($t.members), "group_name", "=", $group);
    if (orm.deleteWhere($s, $t.members, orm.where($q, "user_name", "=", $user)).affected != 1) {
        fail("notfound", $user + " is not in " + $group);
    }
    if ($group == perm.ADMINS) {
        lastAdminCheck($s, $t);
    }
    sql.commit($tx);
}

/**
 * The groups a user is in (`static` mode).
 * @param st {Store} the store
 * @param user {string} the user
 * @return {list of string} the groups, by name
 */
export func userGroups(st as Store, user as string) as list of string {
    def t as Tables init tables($st.dialect);
    def q as orm.Query init orm.where(orm.from($t.members), "user_name", "=", $user);
    return lists.sort(orm.pluck(orm.session($st.conn), $q, "group_name"));
}

/**
 * Every grant and policy: what `perm` decides with.
 * @param st {Store} the store
 * @return {perm.Rules} the rules
 */
export func rules(st as Store) as perm.Rules {
    def t as Tables init tables($st.dialect);
    def s as orm.Session init orm.session($st.conn);
    def r as perm.Rules;
    $r.archived = $st.archived;
    for (def g in orm.all($s, orm.orderBy(orm.from($t.grants), "id", "asc"))) {
        $r.grants[] = perm.Grant{
            group: $g["group_name"],
            prefix: $g["prefix"],
            perms: strings.split($g["perms"], ",")
        };
    }
    for (def p in orm.all($s, orm.from($t.policies))) {
        $r.policies[$p["prefix_key"]] = $p["review"];
    }
    return $r;
}

/**
 * Grant a group permissions on a prefix, replacing what it had there.
 * @param st {Store} the store
 * @param group {string} the group
 * @param prefix {string} a prefix from `perm.prefix`
 * @param perms {list of string} the permissions
 * @throws {Error} kind "notfound" for no such group, "value" for a bad
 *     permission or `admin` below `""`
 */
export func grant(st as Store, group as string, prefix as string, perms as list of string) as null {
    perm.checkPerms($perms);
    if (lists.contains($perms, "admin") and $prefix != "") {
        fail("value", "admin is granted on the whole wiki only");
    }
    if (not hasGroup($st, $group)) {
        fail("notfound", "no group " + $group);
    }
    def t as Tables init tables($st.dialect);
    def tx as sql.Tx init sql.begin($st.conn);
    defer sql.rollback($tx);
    def s as orm.Session init orm.transaction($tx);
    def q as orm.Query init orm.where(orm.from($t.grants), "group_name", "=", $group);
    orm.deleteWhere($s, $t.grants, orm.where($q, "prefix_key", "=", perm.prefixKey($prefix)));
    orm.insert(
        $s,
        $t.grants,
        {
            "group_name": $group,
            "prefix": $prefix,
            "prefix_key": perm.prefixKey($prefix),
            "perms": strings.join(lists.unique($perms), ",")
        });
    sql.commit($tx);
}

/**
 * Take back a group's grant on a prefix.
 * @param st {Store} the store
 * @param group {string} the group
 * @param prefix {string} a prefix from `perm.prefix`
 * @throws {Error} kind "notfound" when there is no such grant, "value" when
 *     it is the admins' wiki-wide grant
 */
export func revoke(st as Store, group as string, prefix as string) as null {
    if ($group == perm.ADMINS and $prefix == "") {
        fail("value", "the admins' grant on the whole wiki cannot be taken back");
    }
    def t as Tables init tables($st.dialect);
    def q as orm.Query init orm.where(orm.from($t.grants), "group_name", "=", $group);
    $q = orm.where($q, "prefix_key", "=", perm.prefixKey($prefix));
    if (orm.deleteWhere(orm.session($st.conn), $t.grants, $q).affected != 1) {
        fail("notfound", $group + " has no grant on \"" + $prefix + "\"");
    }
}

/**
 * Every review policy, by prefix.
 * @param st {Store} the store
 * @return {list of Policy} the policies
 */
export func policies(st as Store) as list of Policy {
    def t as Tables init tables($st.dialect);
    def out as list of Policy;
    for (def p in orm.all(
        orm.session($st.conn),
        orm.orderBy(orm.from($t.policies), "prefix_key", "asc"))) {
        $out[] = Policy{prefix: $p["prefix"], review: $p["review"]};
    }
    return $out;
}

/**
 * Set a prefix's review policy; `inherit` removes it, so the prefix follows
 * the longer-matching one above it.
 * @param st {Store} the store
 * @param prefix {string} a prefix from `perm.prefix`
 * @param review {string} `optional`, `required` or `inherit`
 * @throws {Error} kind "value" for another policy
 */
export func setPolicy(st as Store, prefix as string, review as string) as null {
    if ($review != "inherit" and not lists.contains(perm.POLICIES, $review)) {
        fail("value", "\"" + $review + "\" is no review policy; use optional, required or inherit");
    }
    def t as Tables init tables($st.dialect);
    def tx as sql.Tx init sql.begin($st.conn);
    defer sql.rollback($tx);
    def s as orm.Session init orm.transaction($tx);
    def key as string init perm.prefixKey($prefix);
    orm.deleteWhere($s, $t.policies, orm.where(orm.from($t.policies), "prefix_key", "=", $key));
    if ($review != "inherit") {
        orm.insert($s, $t.policies, {"prefix_key": $key, "prefix": $prefix, "review": $review});
    }
    sql.commit($tx);
}

# --- proposals ---------------------------------------------------------------------

/**
 * A text for one page that is not published yet.
 * @field id {int} its id
 * @field page {string} the page (which need not exist)
 * @field owner {string} its author
 * @field baseRev {int} the revision it started from, 0 for a new page; it
 *     moves only by `rebase`
 * @field format {string} the text's format
 * @field body {string} the text
 * @field comment {string} the edit comment for the revision it becomes
 * @field state {string} `draft` (its author's) or `review` (shared with
 *     the reviewers)
 * @field editors {list of string} who else changed the text (proofreading)
 * @field createdAt {string} when it was made, ISO 8601 UTC
 * @field updatedAt {string} when it was last saved
 */
export def struct Proposal {
    id as int,
    page as string,
    owner as string,
    baseRev as int,
    format as string,
    body as string,
    comment as string,
    state as string,
    editors as list of string,
    createdAt as string,
    updatedAt as string
};

func toProposal(r as map of string to string) as Proposal {
    def editors as list of string;
    if ($r["editors"] != "") {
        $editors = strings.split($r["editors"], ",");
    }
    return Proposal{
        id: convert.toInt($r["id"]),
        page: $r["page"],
        owner: $r["owner"],
        baseRev: convert.toInt($r["base_rev"]),
        format: $r["format"],
        body: $r["body"],
        comment: $r["comment"],
        state: $r["state"],
        editors: $editors,
        createdAt: $r["created_at"],
        updatedAt: $r["updated_at"]
    };
}

/**
 * A proposal.
 * @param st {Store} the store
 * @param id {int} its id
 * @return {Proposal} the proposal
 * @throws {Error} kind "notfound" for none
 */
export func proposal(st as Store, id as int) as Proposal {
    def t as Tables init tables($st.dialect);
    def r as map of string to string init orm.first(
        orm.session($st.conn),
        orm.where(orm.from($t.proposals), "id", "=", "{$id}"));
    if (len($r) == 0) {
        fail("notfound", "no proposal {$id}");
    }
    return toProposal($r);
}

/**
 * A user's proposal for a page.
 * @param st {Store} the store
 * @param page {string} the page
 * @param owner {string} the user
 * @return {int} its id, 0 for none
 */
export func proposalOf(st as Store, page as string, owner as string) as int {
    def t as Tables init tables($st.dialect);
    def q as orm.Query init orm.where(orm.from($t.proposals), "page", "=", $page);
    def r as map of string to string init orm.first(
        orm.session($st.conn),
        orm.where($q, "owner", "=", $owner));
    if (len($r) == 0) {
        return 0;
    }
    return convert.toInt($r["id"]);
}

/**
 * Proposals by page and owner: a user's own (`owner` set), or every one in
 * `review` (`owner` `""`), or those for one page in review (`page` set).
 * @param st {Store} the store
 * @param owner {string} the owner, `""` for all owners in review
 * @param page {string} the page, `""` for all pages
 * @return {list of Proposal} the proposals, newest change first
 */
export func proposals(st as Store, owner as string, page as string) as list of Proposal {
    def t as Tables init tables($st.dialect);
    def q as orm.Query init orm.from($t.proposals);
    if ($owner != "") {
        $q = orm.where($q, "owner", "=", $owner);
    } else {
        $q = orm.where($q, "state", "=", "review");
    }
    if ($page != "") {
        $q = orm.where($q, "page", "=", $page);
    }
    def out as list of Proposal;
    for (def r in orm.all(orm.session($st.conn), orm.orderBy($q, "updated_at", "desc"))) {
        $out[] = toProposal($r);
    }
    return $out;
}

/**
 * Start a proposal: a user's first for a page.
 * @param st {Store} the store
 * @param p {Proposal} the proposal (`id`, `state`, `editors` and the times
 *     are set here)
 * @return {int} its id
 * @throws {Error} kind "conflict" when the user has one for the page
 */
export func addProposal(st as Store, p as Proposal) as int {
    if (proposalOf($st, $p.page, $p.owner) != 0) {
        fail("conflict", $p.owner + " has a proposal for " + $p.page + " already");
    }
    def t as Tables init tables($st.dialect);
    def at as string init now();
    orm.insert(
        orm.session($st.conn),
        $t.proposals,
        {
            "page": $p.page,
            "owner": $p.owner,
            "base_rev": "{$p.baseRev}",
            "format": $p.format,
            "body": $p.body,
            "comment": $p.comment,
            "state": "draft",
            "editors": "",
            "created_at": $at,
            "updated_at": $at
        });
    return proposalOf($st, $p.page, $p.owner);
}

# updateProposal sets columns of one proposal, and its time.
func updateProposal(st as Store, id as int, set as map of string to string) as null {
    def t as Tables init tables($st.dialect);
    def values as map of string to string init $set;
    $values["updated_at"] = now();
    def q as orm.Query init orm.where(orm.from($t.proposals), "id", "=", "{$id}");
    if (orm.updateWhere(orm.session($st.conn), $t.proposals, $values, $q).affected != 1) {
        fail("notfound", "no proposal {$id}");
    }
}

/**
 * Save a proposal's text; its base stays. A user other than its owner is
 * recorded as one who changed it.
 * @param st {Store} the store
 * @param id {int} the proposal
 * @param by {string} who saves
 * @param format {string} the text's format
 * @param body {string} the text
 * @param comment {string} the edit comment
 */
export func editProposal(
    st as Store,
    id as int,
    by as string,
    format as string,
    body as string,
    comment as string) as null {
    def p as Proposal init proposal($st, $id);
    def editors as list of string init $p.editors;
    if ($by != $p.owner and not lists.contains($editors, $by)) {
        $editors[] = $by;
    }
    updateProposal(
        $st,
        $id,
        {
            "format": $format,
            "body": $body,
            "comment": $comment,
            "editors": strings.join($editors, ",")
        });
}

/**
 * Move a proposal to `draft` or `review`.
 * @param st {Store} the store
 * @param id {int} the proposal
 * @param state {string} `draft` or `review`
 */
export func setProposalState(st as Store, id as int, state as string) as null {
    if ($state != "draft" and $state != "review") {
        fail("value", "a proposal is a draft or in review, not " + $state);
    }
    updateProposal($st, $id, {"state": $state});
}

/**
 * Take a new base for a proposal: the revision its text now replaces.
 * @param st {Store} the store
 * @param id {int} the proposal
 * @param base {int} the page's current revision, 0 when it does not exist
 */
export func rebaseProposal(st as Store, id as int, base as int) as null {
    updateProposal($st, $id, {"base_rev": "{$base}"});
}

/**
 * Delete a proposal: published or given up.
 * @param st {Store} the store
 * @param id {int} the proposal
 */
export func removeProposal(st as Store, id as int) as null {
    def t as Tables init tables($st.dialect);
    orm.deleteWhere(
        orm.session($st.conn),
        $t.proposals,
        orm.where(orm.from($t.proposals), "id", "=", "{$id}"));
}

/**
 * Record a user the SSO portal named: added the first time, and each time
 * their address, their groups and when lore saw them. Their groups are what
 * their API tokens act with (Permissions).
 * @param st {Store} the store
 * @param name {string} the user
 * @param email {string} their address, `""` for none
 * @param groups {list of string} their groups
 */
export func ssoSeen(
    st as Store,
    name as string,
    email as string,
    groups as list of string) as null {
    def t as Tables init tables($st.dialect);
    def s as orm.Session init orm.session($st.conn);
    def at as string init now();
    def row as map of string to string init {
        "last_seen_at": $at,
        "sso_groups": strings.join($groups, ",")
    };
    if ($email != "") {
        $row["email"] = $email;
    }
    $row["name"] = $name;
    $row["must_change"] = "false";
    $row["created_at"] = $at;
    orm.upsert(
        $s,
        $t.users,
        $row,
        ["name"],
        orm.UpsertOptions{keep: ["must_change", "created_at"]});
}

/**
 * The groups an sso user had at their last request, and when that was.
 * @param st {Store} the store
 * @param name {string} the user
 * @return {list of string} the groups and, last, the time (ISO 8601 UTC);
 *     empty for a user lore has not seen
 */
export func ssoGroups(st as Store, name as string) as list of string {
    def t as Tables init tables($st.dialect);
    def r as map of string to string init orm.first(
        orm.session($st.conn),
        orm.where(orm.from($t.users), "name", "=", $name));
    if (len($r) == 0 or not maps.has($r, "last_seen_at")) {
        return [];
    }
    def out as list of string;
    if (maps.has($r, "sso_groups") and $r["sso_groups"] != "") {
        $out = strings.split($r["sso_groups"], ",");
    }
    $out[] = $r["last_seen_at"];
    return $out;
}

/**
 * Record that a publish target has the wiki as of a change.
 * @param st {Store} the store
 * @param target {string} the target's name
 * @param change {int} the change id it was published at
 */
export func published(st as Store, target as string, change as int) as null {
    def t as Tables init tables($st.dialect);
    def s as orm.Session init orm.session($st.conn);
    orm.upsert(
        $s,
        $t.publishes,
        {"target": $target, "last_change_id": "{$change}", "finished_at": now()},
        ["target"]);
}

/**
 * The change a publish target was last published at.
 * @param st {Store} the store
 * @param target {string} the target's name
 * @return {int} the change id, -1 for a target never published
 */
export func lastPublished(st as Store, target as string) as int {
    def t as Tables init tables($st.dialect);
    def r as map of string to string init orm.first(
        orm.session($st.conn),
        orm.where(orm.from($t.publishes), "target", "=", $target));
    if (len($r) == 0) {
        return -1;
    }
    return convert.toInt($r["last_change_id"]);
}

/**
 * An API token: whose it is and what it may do; the token itself is never
 * stored, only its SHA-256.
 * @field name {string} its name
 * @field user {string} the user it acts as
 * @field scope {string} `read`, `propose`, `edit`, `review` or `admin`
 * @field prefix {string} the pages it may write, `""` for all
 * @field createdAt {string} when it was made, ISO 8601 UTC
 * @field expiresAt {string} when it stops working, `""` for never
 * @field lastUsedAt {string} its last use, `""` for never
 */
export def struct Token {
    name as string,
    user as string,
    scope as string,
    prefix as string,
    createdAt as string,
    expiresAt as string,
    lastUsedAt as string
};

func toToken(r as map of string to string) as Token {
    def used as string init "";
    if (maps.has($r, "last_used_at")) {
        $used = $r["last_used_at"];
    }
    return Token{
        name: $r["name"],
        user: $r["user_name"],
        scope: $r["scope"],
        prefix: $r["prefix"],
        createdAt: $r["created_at"],
        expiresAt: $r["expires_at"],
        lastUsedAt: $used
    };
}

/**
 * Add a token.
 * @param st {Store} the store
 * @param t {Token} the token (`createdAt` is set here)
 * @param sha256 {string} the SHA-256 of the token, hex
 * @throws {Error} kind "conflict" when the name is taken, "notfound" for no
 *     such user
 */
export func addToken(st as Store, t as Token, sha256 as string) as null {
    def tb as Tables init tables($st.dialect);
    def s as orm.Session init orm.session($st.conn);
    if (orm.exists($s, orm.where(orm.from($tb.tokens), "name", "=", $t.name))) {
        fail("conflict", "there is a token " + $t.name + " already");
    }
    if (not hasUser($st, $t.user)) {
        fail("notfound", "no user " + $t.user);
    }
    orm.insert(
        $s,
        $tb.tokens,
        {
            "name": $t.name,
            "user_name": $t.user,
            "scope": $t.scope,
            "prefix": $t.prefix,
            "sha256": $sha256,
            "created_at": now(),
            "expires_at": $t.expiresAt
        });
}

/**
 * The token with a SHA-256.
 * @param st {Store} the store
 * @param sha256 {string} the SHA-256 of the token a request sent, hex
 * @return {Token} the token; `name` `""` for none
 */
export func tokenBySha(st as Store, sha256 as string) as Token {
    def tb as Tables init tables($st.dialect);
    def r as map of string to string init orm.first(
        orm.session($st.conn),
        orm.where(orm.from($tb.tokens), "sha256", "=", $sha256));
    if (len($r) == 0) {
        def none as Token;
        return $none;
    }
    return toToken($r);
}

/**
 * Every token, by name.
 * @param st {Store} the store
 * @return {list of Token} the tokens
 */
export func tokens(st as Store) as list of Token {
    def tb as Tables init tables($st.dialect);
    def out as list of Token;
    for (def r in orm.all(
        orm.session($st.conn),
        orm.orderBy(orm.from($tb.tokens), "name", "asc"))) {
        $out[] = toToken($r);
    }
    return $out;
}

/**
 * Remove a token.
 * @param st {Store} the store
 * @param name {string} the token
 * @throws {Error} kind "notfound" for no such token
 */
export func removeToken(st as Store, name as string) as null {
    def tb as Tables init tables($st.dialect);
    def q as orm.Query init orm.where(orm.from($tb.tokens), "name", "=", $name);
    if (orm.deleteWhere(orm.session($st.conn), $tb.tokens, $q).affected != 1) {
        fail("notfound", "no token " + $name);
    }
}

/**
 * Record a token's use.
 * @param st {Store} the store
 * @param name {string} the token
 */
export func tokenUsed(st as Store, name as string) as null {
    def tb as Tables init tables($st.dialect);
    def q as orm.Query init orm.where(orm.from($tb.tokens), "name", "=", $name);
    orm.updateWhere(orm.session($st.conn), $tb.tokens, {"last_used_at": now()}, $q);
}
