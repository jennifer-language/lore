# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0
# pragma-jennifer-capability: sql

/**
 * `lore dump` and `lore load`: the whole wiki as JSON lines, independent of
 * the database engine, for backups and for moving to another database.
 *
 * The file holds every page, revision, user (with password hashes), group,
 * grant, policy, proposal and token hash, so it is created with mode 0600
 * and never written to stdout. Its lines:
 *
 * - first, `{"lore": "dump", "format": 1, "schema": "0010", ...}`: the schema
 *   version is the last migration of the lore that wrote it;
 * - then one `{"table": "pages", "row": {...}}` per row, every value a string,
 *   a NULL column left out;
 * - last, `{"end": true, "rows": N}`, so a cut-off file is refused.
 *
 * `load` reads the whole file and checks it (the end line, each revision's
 * checksum) before it writes anything, then writes it in one transaction.
 * @module dump
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use fs;
use json;
use maps;
use lists;
use strings;
use hash;
use encoding;
import "./store.j" as store;

/** The dump format this lore writes and reads. */
export def const FORMAT as int init 1;

/**
 * What a dump or a load did.
 * @field rows {int} the rows written
 * @field revisions {int} of them, revisions
 * @field schema {string} the schema version of the dump
 */
export def struct Report {
    rows as int,
    revisions as int,
    schema as string
};

func fail(message as string) as null {
    throw Error{kind: "dump", message: $message};
}

# schemaVersion is the last migration this lore knows.
func schemaVersion(st as store.Store) as string {
    def ms as list of string;
    for (def m in store.migrations($st.dialect)) {
        $ms[] = $m.version;
    }
    return $ms[len($ms) - 1];
}

/**
 * Write the wiki into a new file, created with mode 0600.
 * @param st {store.Store} the store, fully migrated
 * @param out {string} the file; it must not exist
 * @param version {string} the lore version, recorded in the first line
 * @return {Report} what was written
 * @throws {Error} kind "dump" when the file exists or the schema has pending
 *     migrations
 */
export func write(st as store.Store, out as string, version as string) as Report {
    if (fs.exists($out)) {
        fail($out + " exists: lore dump writes a new file");
    }
    if (len(store.status($st).pending) > 0) {
        fail("the database has pending migrations: run lore serve --migrate first");
    }
    # Created empty, owner-only, before a line of it is written.
    fs.writeNew($out, "");
    fs.chmod($out, 0o600);
    def f as fs.File init fs.open($out, "write");
    defer fs.close($f);
    def rep as Report init Report{rows: 0, revisions: 0, schema: schemaVersion($st)};
    def head as json.Value init json.map({
        "lore": "dump",
        "schema": $rep.schema,
        "lore_version": $version
    });
    $head = json.set($head, "/format", json.scalar(FORMAT));
    $head = json.set($head, "/created_at", json.scalar(store.now()));
    fs.writeString($f, json.encode($head) + "\n");
    for (def table in store.DUMP_TABLES) {
        for (def r in store.rows($st, $table)) {
            def line as json.Value init json.map({"table": $table});
            $line = json.set($line, "/row", json.map($r));
            fs.writeString($f, json.encode($line) + "\n");
            $rep.rows = $rep.rows + 1;
            if ($table == "revisions") {
                $rep.revisions = $rep.revisions + 1;
            }
        }
    }
    def end as json.Value init json.map();
    $end = json.set($end, "/end", json.scalar(true));
    $end = json.set($end, "/rows", json.scalar($rep.rows));
    fs.writeString($f, json.encode($end) + "\n");
    fs.sync($f);
    return $rep;
}

/**
 * A dump read and checked, not yet written anywhere.
 * @field schema {string} its schema version
 * @field tables {map of string to list of map of string to string} each
 *     table's rows
 * @field rows {int} how many rows
 * @field revisions {int} of them, revisions
 */
export def struct Dump {
    schema as string,
    tables as map of string to list of map of string to string,
    rows as int,
    revisions as int
};

func sha256Hex(body as string) as string {
    return encoding.toText("hex", hash.compute("sha256", encoding.encode("utf-8", $body)));
}

# isTrue reads a dump's boolean.
func isTrue(v as string) as bool {
    return $v == "true";
}

/**
 * Read a dump and check it: its first and last lines, every row's table, and
 * each revision's checksum (a purged one aside).
 * @param file {string} the dump
 * @param known {string} the newest schema version the reader knows
 * @return {Dump} its rows
 * @throws {Error} kind "dump" for a file that is no dump, is cut off, comes
 *     from a newer lore or holds a damaged revision
 */
export func read(file as string, known as string) as Dump {
    def f as fs.File init fs.open($file, "read");
    defer fs.close($f);
    def d as Dump;
    def n as int;
    def ended as bool;
    def damaged as list of string;
    def tables as map of string to list of map of string to string;
    while (not fs.eof($f)) {
        def text as string init fs.readLine($f);
        $n = $n + 1;
        if (strings.trim($text) == "") {
            continue;
        }
        if ($ended) {
            fail($file + ": line {$n} comes after the end line");
        }
        def v as json.Value;
        try {
            $v = json.decode($text);
        } catch (e) {
            if ($e.kind == "limit") {
                throw $e;
            }
            fail($file + ": line {$n} is not JSON");
        }
        if ($n == 1) {
            if (not json.has($v, "/lore") or json.asString($v, "/lore") != "dump") {
                fail($file + " is not a lore dump");
            }
            def format as int init json.asInt($v, "/format");
            if ($format != FORMAT) {
                fail($file + ": dump format {$format}, this lore reads {FORMAT}");
            }
            $d.schema = json.asString($v, "/schema");
            if ($d.schema > $known) {
                fail(
                    $file + " was written by a newer lore (schema " + $d.schema +
                        ", this one knows " + $known + "); upgrade lore");
            }
            continue;
        }
        if (json.has($v, "/end")) {
            def counted as int init json.asInt($v, "/rows");
            if ($counted != $d.rows) {
                fail($file + ": the end line counts {$counted} rows, the file holds {$d.rows}");
            }
            $ended = true;
            continue;
        }
        def table as string init json.asString($v, "/table");
        if (not lists.contains(store.DUMP_TABLES, $table)) {
            fail($file + ": line {$n}: no table " + $table + " in a dump");
        }
        def row as map of string to string;
        for (def k in json.keys($v, "/row")) {
            $row[$k] = json.asString($v, "/row/" + $k);
        }
        if (not maps.has($tables, $table)) {
            $tables[$table] = [];
        }
        $tables[$table][] = $row;
        $d.rows = $d.rows + 1;
        if ($table == "revisions") {
            $d.revisions = $d.revisions + 1;
            if (not isTrue($row["purged"]) and sha256Hex($row["body"]) != $row["sha256"]) {
                $damaged[] = $row["page"] + " revision " + $row["rev"];
            }
        }
    }
    if ($n == 0) {
        fail($file + " is empty");
    }
    if (not $ended) {
        fail($file + " is cut off: it has no end line");
    }
    $d.tables = $tables;
    if (len($damaged) > 0) {
        fail($file + ": damaged revisions (their text does not match the checksum): " +
            strings.join($damaged, ", "));
    }
    return $d;
}

/**
 * Load a dump into an empty database: migrate it, check the dump, then write
 * every row in one transaction.
 * @param st {store.Store} the store
 * @param file {string} the dump
 * @return {Report} what was written
 * @throws {Error} kind "dump" as `read`; "value" when the database holds a
 *     wiki already
 */
export func load(st as store.Store, file as string) as Report {
    store.migrate($st);
    if (not store.empty($st)) {
        throw Error{
            kind: "value",
            message: "the database holds a wiki already: lore load needs an empty one"
        };
    }
    def d as Dump init read($file, schemaVersion($st));
    def n as int init store.load($st, $d.tables);
    return Report{rows: $n, revisions: $d.revisions, schema: $d.schema};
}
