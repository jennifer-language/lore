# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

/**
 * The configuration: `lore.toml` (optional), the `.env` cascade and the
 * environment, merged over the built-in defaults, highest first: the process
 * environment, a `.env` file, `lore.toml`, the default.
 *
 * Every `lore.toml` key is also a variable, `LORE_` + the section and the key,
 * upper-cased (`[password] min_length` is `LORE_PASSWORD_MIN_LENGTH`), and
 * every variable can be read from a file instead (`LORE_DATABASE_FILE`). Both
 * are read strictly: an unknown key or a value of the wrong type stops lore,
 * naming it, so a typo never falls back to a default.
 *
 * `resolve` is the pure core, over texts and maps; `load` does the reading.
 * @module config
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use strings;
use fs;
use os;
use path;
use maps;
use lists;
use toml;
use regex;
use convert;
import "dotenv.j" as dotenv;

/**
 * One known setting.
 * @field name {string} its `lore.toml` name, dotted below a section
 *     (`password.min_length`)
 * @field kind {string} `string`, `int`, `bool`, `list` or `duration`
 *     (`90d`, `12h`, `30m`, `45s`)
 * @field choices {list of string} the values allowed, empty for any
 * @field value {string} the default, as text (a list comma-separated)
 * @field help {string} one line for `.env.example`
 */
export def struct Key {
    name as string,
    kind as string,
    choices as list of string,
    value as string,
    help as string
};

func key(
    name as string,
    kind as string,
    choices as list of string,
    value as string,
    help as string) as Key {
    return Key{name: $name, kind: $kind, choices: $choices, value: $value, help: $help};
}

/**
 * The keys of `lore.toml`, each also a `LORE_*` variable.
 * @return {list of Key} every key, in `.env.example` order
 */
export func keys() as list of Key {
    return [
        key("mode", "string", ["static", "sso", "oidc"], "static", "who decides who a user is"),
        key("read", "string", ["public", "signed-in"], "public", "who may read"),
        key("archived", "bool", [], "false", "read only: nobody edits, admins included"),
        key(
            "metrics.enabled",
            "bool",
            [],
            "false",
            "serve Prometheus metrics at /metrics, open to anyone"),
        key(
            "default_format",
            "string",
            ["markdown", "myst", "rst"],
            "markdown",
            "the format of a new page"),
        key("base_url", "string", [], "", "the public URL, for the feed and absolute links"),
        key("front_page", "string", [], "Home", "the page / shows"),
        key(
            "title",
            "string",
            [],
            "",
            "the wiki's name, in books and PDFs (else the front page's)"),
        key("lang", "string", [], "en", "the wiki's language (BCP 47), in pages and PDFs"),
        key("templates_dir", "string", [], "", "a directory of templates that replace lore's"),
        key("theme", "string", [], "spectrum", "a shipped theme's name, or a theme file (.toml)"),
        key(
            "theme_mode",
            "string",
            ["auto", "light", "dark"],
            "auto",
            "the colour scheme a reader without a choice sees"),
        key("pdf_font", "string", [], "", "a TrueType font file for PDFs"),
        key("oidc.issuer", "string", [], "", "oidc: the provider's issuer URL (https)"),
        key("oidc.client_id", "string", [], "", "oidc: lore's client id at the provider"),
        key(
            "oidc.scope",
            "string",
            [],
            "openid profile email groups",
            "oidc: the scopes lore asks for"),
        key(
            "oidc.user_claim",
            "string",
            [],
            "preferred_username",
            "oidc: the claim naming the user"),
        key("oidc.groups_claim", "string", [], "groups", "oidc: the claim listing their groups"),
        key("oidc.email_claim", "string", [], "email", "oidc: the claim with their address"),
        key("files.max_mb", "int", [], "10", "the largest file an upload may be, in MB"),
        key(
            "files.strip_metadata",
            "bool",
            [],
            "true",
            "drop the metadata (place, camera) of uploaded JPEG and PNG images"),
        key(
            "files.external_images",
            "bool",
            [],
            "false",
            "show images of other sites (https), which then see who reads"),
        key("password.min_length", "int", [], "12", "the shortest password"),
        key(
            "limits.sign_in_failures_per_user",
            "int",
            [],
            "5",
            "failed sign-ins per user name before a lock-out"),
        key(
            "limits.sign_in_failures_per_address",
            "int",
            [],
            "30",
            "failed sign-ins per address before a lock-out"),
        key("limits.sign_in_window", "duration", [], "15m", "how long failed sign-ins count"),
        key("limits.searches_per_minute", "int", [], "60", "searches per reader and minute"),
        key(
            "limits.documents_per_minute",
            "int",
            [],
            "10",
            "PDF, DOCX and ODT downloads per reader and minute"),
        key(
            "limits.api_reads_per_minute",
            "int",
            [],
            "300",
            "API reads per token (or address) and minute"),
        key("limits.api_writes_per_minute", "int", [], "60", "API writes per token and minute"),
        key(
            "limits.api_heavy_per_minute",
            "int",
            [],
            "20",
            "expensive API requests (search, render, convert, export) per token and minute"),
        key(
            "password.classes",
            "list",
            ["lower", "upper", "digit", "symbol"],
            "",
            "the character classes a password needs"),
        key(
            "sso.trusted_proxies",
            "list",
            [],
            "",
            "sso: the addresses (CIDR) or unix: socket the proxy connects from"),
        key(
            "sso.logout_url",
            "string",
            [],
            "",
            "sso: where /logout sends a user (the portal's logout)"),
        key("sso.user_header", "string", [], "Remote-User", "sso: the header naming the user"),
        key(
            "sso.groups_header",
            "string",
            [],
            "Remote-Groups",
            "sso: the header listing their groups"),
        key("sso.email_header", "string", [], "Remote-Email", "sso: the header with their address"),
        key("sso.name_header", "string", [], "Remote-Name", "sso: the header with their full name"),
        key(
            "sso.groups_max_age",
            "duration",
            [],
            "30d",
            "sso: how long a user's last groups count for their API tokens")
    ];
}

/**
 * A setting with no `lore.toml` key: a secret, or one machine's.
 * @return {map of string to string} variable to its default
 */
export func machineVars() as map of string to string {
    return {
        "LORE_DATABASE": "",
        "LORE_LISTEN": ":8080",
        "LORE_SESSIONS_PATH": "",
        "LORE_MIGRATE": "",
        "LORE_INIT_ADMIN": "",
        "LORE_CONFIG": "",
        "LORE_OIDC_CLIENT_SECRET": ""
    };
}

/**
 * The variable a key is also read from.
 * @param name {string} a key's name (`password.min_length`)
 * @return {string} e.g. `LORE_PASSWORD_MIN_LENGTH`
 */
export func varName(name as string) as string {
    return "LORE_" + strings.upper(strings.replace($name, ".", "_"));
}

/**
 * The merged configuration, every value with its kind's type.
 * @field values {map of string to string} every key's value, as text
 * @field sources {map of string to string} where each came from: `default`,
 *     `lore.toml`, a `.env` file's name, or `env LORE_X`
 * @field dir {string} the directory of `lore.toml` (or the working
 *     directory): what a relative path in it is relative to
 * @field targets {list of Target} the `[[publish]]` targets, by name
 */
export def struct Config {
    values as map of string to string,
    sources as map of string to string,
    dir as string,
    targets as list of Target
};

/**
 * A `[[publish]]` target: where `lore publish` writes an export.
 * @field name {string} its name: lower-case letters and digits
 * @field format {string} `html`, `source` or `markdown`
 * @field out {string} the folder it writes, relative to `lore.toml`'s
 * @field authors {bool} whether the export names who edited
 * @field after {string} a command run after each publish, `""` for none
 * @field gitCommit {bool} whether to commit the folder (a git working tree)
 * @field gitPush {string} the remote to push to after committing, `""` for none
 */
export def struct Target {
    name as string,
    format as string,
    out as string,
    authors as bool,
    after as string,
    gitCommit as bool,
    gitPush as string
};

/** The formats a target may publish. */
export def const TARGET_FORMATS as list of string init ["html", "source", "markdown"];

/** A target's keys, as `LORE_PUBLISH_<NAME>_<KEY>` names them (upper-cased). */
export def const TARGET_KEYS as list of string init [
    "format",
    "out",
    "authors",
    "after",
    "git_commit",
    "git_push"
];

/**
 * The inputs `resolve` merges, read by `load` or built by a test.
 * @field toml {string} the text of `lore.toml`, `""` for none
 * @field dotenv {map of string to string} the `.env` cascade's variables
 * @field dotenvSource {map of string to string} which file set each
 * @field env {map of string to string} the process environment's `LORE_*`
 *     variables, each `X_FILE` already read into `X`
 * @field dir {string} `Config.dir`
 */
export def struct Inputs {
    toml as string,
    dotenv as map of string to string,
    dotenvSource as map of string to string,
    env as map of string to string,
    dir as string
};

# fail throws the configuration error.
func fail(message as string) as null {
    throw Error{kind: "config", message: $message};
}

# byVar maps each variable name to its key.
func byVar() as map of string to Key {
    def out as map of string to Key;
    for (def k in keys()) {
        $out[varName($k.name)] = $k;
    }
    return $out;
}

# check parses `text` as key `k`'s kind and choices, returning it normalized.
func check(k as Key, text as string, from as string) as string {
    def v as string init $text;
    match ($k.kind) {
        when "int" {
            if (not regex.matches('^-?[0-9]+$', strings.trim($v))) {
                fail("{$from}: {$k.name} must be a whole number, not \"{$v}\"");
            }
            $v = strings.trim($v);
        }
        when "bool" {
            if ($v != "true" and $v != "false") {
                fail("{$from}: {$k.name} must be true or false, not \"{$v}\"");
            }
        }
        when "duration" {
            if (not regex.matches('^[0-9]{1,9}[smhd]$', strings.trim($v))) {
                fail("{$from}: {$k.name} must be a duration such as 30d, 12h or 15m, not \"{$v}\"");
            }
            $v = strings.trim($v);
        }
        when "list" {
            def items as list of string;
            for (def item in strings.split($v, ",")) {
                if (strings.trim($item) != "") {
                    $items[] = strings.trim($item);
                }
            }
            for (def item in $items) {
                checkChoice($k, $item, $from);
            }
            return strings.join($items, ",");
        }
        else { checkChoice($k, $v, $from); }
    }
    return $v;
}

func checkChoice(k as Key, v as string, from as string) as null {
    if (len($k.choices) > 0 and not lists.contains($k.choices, $v)) {
        def allowed as string init strings.join($k.choices, ", ");
        fail("{$from}: {$k.name} is \"{$v}\", not one of {$allowed}");
    }
}

# tomlValues reads `lore.toml` into key name -> text, refusing unknown keys and
# wrong types.
func tomlValues(text as string) as map of string to string {
    def out as map of string to string;
    if (strings.trim($text) == "") {
        return $out;
    }
    def known as map of string to Key;
    for (def k in keys()) {
        $known[$k.name] = $k;
    }
    def doc as toml.Value init toml.decode($text);
    def leaves as map of string to string init tomlLeaves($doc);
    for (def name in $leaves) {
        # [[publish]] is read by tomlTargets.
        if ($name == "publish") {
            continue;
        }
        if (not maps.has($known, $name)) {
            fail("lore.toml: unknown key {$name}");
        }
        $out[$name] = tomlScalar($doc, $leaves[$name], $known[$name]);
    }
    return $out;
}

# tomlLeaves maps each setting in `doc` to its pointer: a top-level value is
# `name`, a value in a section `section.name`.
func tomlLeaves(doc as toml.Value) as map of string to string {
    def out as map of string to string;
    for (def top in toml.keys($doc, "")) {
        if (toml.typeOf($doc, "/" + $top) != "map") {
            $out[$top] = "/" + $top;
            continue;
        }
        for (def sub in toml.keys($doc, "/" + $top)) {
            $out[$top + "." + $sub] = "/" + $top + "/" + $sub;
        }
    }
    return $out;
}

# tomlScalar reads one TOML value of key `k`'s kind as text.
func tomlScalar(doc as toml.Value, ptr as string, k as Key) as string {
    def got as string init toml.typeOf($doc, $ptr);
    def want as map of string to string init {
        "string": "string",
        "int": "int",
        "bool": "bool",
        "list": "list",
        "duration": "string"
    };
    if ($got != $want[$k.kind]) {
        fail("lore.toml: {$k.name} must be a {$k.kind}, not a {$got}");
    }
    match ($k.kind) {
        when "int" { return convert.toString(toml.asInt($doc, $ptr)); }
        when "bool" { return convert.toString(toml.asBool($doc, $ptr)); }
        when "list" { return strings.join(toml.asStrings($doc, $ptr), ","); }
        else { return toml.asString($doc, $ptr); }
    }
}

/**
 * Merge the inputs over the defaults, highest first: the process
 * environment, the `.env` cascade, `lore.toml`. A variable given as `X_FILE`
 * has already been read into `X` by `load`.
 * @param inputs {Inputs} what was read
 * @return {Config} the configuration
 * @throws {Error} kind "config" for an unknown key or variable, a value of the
 *     wrong type, or a value outside its choices; "toml" for malformed TOML
 */
export func resolve(inputs as Inputs) as Config {
    def c as Config;
    $c.dir = $inputs.dir;
    def vars as map of string to Key init byVar();
    for (def k in keys()) {
        $c.values[$k.name] = $k.value;
        $c.sources[$k.name] = "default";
    }
    def machine as map of string to string init machineVars();
    for (def v in $machine) {
        $c.values[$v] = $machine[$v];
        $c.sources[$v] = "default";
    }
    def fromToml as map of string to string init tomlValues($inputs.toml);
    for (def name in $fromToml) {
        $c.values[$name] = check($vars[varName($name)], $fromToml[$name], "lore.toml");
        $c.sources[$name] = "lore.toml";
    }
    def targets as map of string to map of string to string init tomlTargets($inputs.toml);
    for (def v in $inputs.dotenv) {
        if (strings.startsWith($v, "LORE_PUBLISH_")) {
            $targets = targetVar($targets, $v, $inputs.dotenv[$v], $inputs.dotenvSource[$v]);
        } elseif (strings.startsWith($v, "LORE_")) {
            $c = apply($c, $vars, $v, $inputs.dotenv[$v], $inputs.dotenvSource[$v]);
        }
    }
    for (def v in $inputs.env) {
        if (strings.startsWith($v, "LORE_PUBLISH_")) {
            $targets = targetVar($targets, $v, $inputs.env[$v], "env " + $v);
        } else {
            $c = apply($c, $vars, $v, $inputs.env[$v], "env " + $v);
        }
    }
    for (def name in lists.sort(maps.keys($targets))) {
        $c.targets[] = target($name, $targets[$name]);
    }
    return $c;
}

# tomlTargets reads `[[publish]]` into target name -> key -> text.
func tomlTargets(text as string) as map of string to map of string to string {
    def out as map of string to map of string to string;
    if (strings.trim($text) == "") {
        return $out;
    }
    def doc as toml.Value init toml.decode($text);
    if (not toml.has($doc, "/publish")) {
        return $out;
    }
    if (toml.typeOf($doc, "/publish") != "list") {
        fail("lore.toml: publish must be [[publish]] tables");
    }
    for (def i in 0..toml.length($doc, "/publish")) {
        def at as string init "/publish/{$i}";
        if (toml.typeOf($doc, $at) != "map" or not toml.has($doc, $at + "/name") or
            toml.typeOf($doc, $at + "/name") != "string") {
            fail("lore.toml: every [[publish]] needs a name");
        }
        def name as string init toml.asString($doc, $at + "/name");
        checkTargetName($name, "lore.toml");
        if (maps.has($out, $name)) {
            fail("lore.toml: two [[publish]] targets are named " + $name);
        }
        def t as map of string to string;
        for (def k in toml.keys($doc, $at)) {
            $t = tomlTargetKey($t, $doc, $at, $k, $name);
        }
        $t["_source"] = "lore.toml";
        $out[$name] = $t;
    }
    return $out;
}

# tomlTargetKey reads one key of a [[publish]] table.
func tomlTargetKey(
    t as map of string to string,
    doc as toml.Value,
    at as string,
    k as string,
    name as string) as map of string to string {
    def out as map of string to string init $t;
    def ptr as string init $at + "/" + $k;
    match ($k) {
        when "name" { return $out; }
        when "format", "out", "after" {
            if (toml.typeOf($doc, $ptr) != "string") {
                fail("lore.toml: publish " + $name + ": " + $k + " must be a string");
            }
            $out[$k] = toml.asString($doc, $ptr);
        }
        when "authors" {
            if (toml.typeOf($doc, $ptr) != "bool") {
                fail("lore.toml: publish " + $name + ": authors must be true or false");
            }
            $out["authors"] = convert.toString(toml.asBool($doc, $ptr));
        }
        when "git" {
            if (toml.typeOf($doc, $ptr) != "map") {
                fail("lore.toml: publish " + $name + ": git must be a table");
            }
            for (def g in toml.keys($doc, $ptr)) {
                if ($g == "commit" and toml.typeOf($doc, $ptr + "/commit") == "bool") {
                    $out["git_commit"] = convert.toString(toml.asBool($doc, $ptr + "/commit"));
                } elseif ($g == "push" and toml.typeOf($doc, $ptr + "/push") == "string") {
                    $out["git_push"] = toml.asString($doc, $ptr + "/push");
                } else {
                    fail("lore.toml: publish " + $name + ": git." + $g + " is no setting");
                }
            }
        }
        else { fail("lore.toml: publish " + $name + ": unknown key " + $k); }
    }
    return $out;
}

func checkTargetName(name as string, from as string) as null {
    if (not regex.matches('^[a-z0-9]{1,32}$', $name)) {
        fail("{$from}: a publish target's name is lower-case letters and digits, not \"{$name}\"");
    }
}

# targetVar sets one key of a target from `LORE_PUBLISH_<NAME>_<KEY>`.
func targetVar(
    targets as map of string to map of string to string,
    v as string,
    value as string,
    source as string) as map of string to map of string to string {
    def rest as string init strings.trimPrefix($v, "LORE_PUBLISH_");
    def out as map of string to map of string to string init $targets;
    for (def k in TARGET_KEYS) {
        def suffix as string init "_" + strings.upper($k);
        if (not strings.endsWith($rest, $suffix)) {
            continue;
        }
        def name as string init strings.lower($rest[..len($rest) - len($suffix)]);
        checkTargetName($name, $source);
        if (not maps.has($out, $name)) {
            $out[$name] = {"_source": $source};
        }
        def t as map of string to string init $out[$name];
        $t[$k] = $value;
        $out[$name] = $t;
        return $out;
    }
    fail("{$source}: {$v} is not a lore setting");
    return $out;
}

# target checks one target's keys.
func target(name as string, t as map of string to string) as Target {
    def from as string init $t["_source"] + ": publish " + $name;
    def out as Target;
    $out.name = $name;
    if (not maps.has($t, "format") or not lists.contains(TARGET_FORMATS, $t["format"])) {
        fail($from + " needs a format: " + strings.join(TARGET_FORMATS, ", "));
    }
    $out.format = $t["format"];
    if (not maps.has($t, "out") or strings.trim($t["out"]) == "") {
        fail($from + " needs out, the folder it writes");
    }
    $out.out = $t["out"];
    for (def k in ["authors", "git_commit"]) {
        if (maps.has($t, $k) and $t[$k] != "true" and $t[$k] != "false") {
            fail($from + ": " + $k + " must be true or false");
        }
    }
    $out.authors = maps.has($t, "authors") and $t["authors"] == "true";
    $out.gitCommit = maps.has($t, "git_commit") and $t["git_commit"] == "true";
    if (maps.has($t, "git_push")) {
        $out.gitPush = $t["git_push"];
    }
    if (maps.has($t, "after")) {
        $out.after = $t["after"];
    }
    if (($out.gitCommit or $out.gitPush != "") and $out.format == "html") {
        fail($from + ": git is for source and markdown targets");
    }
    if ($out.gitPush != "" and not $out.gitCommit) {
        fail($from + ": git.push needs git.commit");
    }
    return $out;
}

# apply sets variable `v` from `source`, refusing a name that is no key.
func apply(
    c as Config,
    vars as map of string to Key,
    v as string,
    value as string,
    source as string) as Config {
    if (maps.has($vars, $v)) {
        def k as Key init $vars[$v];
        $c.values[$k.name] = check($k, $value, $source);
        $c.sources[$k.name] = $source;
    } elseif (maps.has(machineVars(), $v)) {
        $c.values[$v] = $value;
        $c.sources[$v] = $source;
    } else {
        fail("{$source}: {$v} is not a lore setting");
    }
    return $c;
}

/**
 * A setting's value as text.
 * @param c {Config} the configuration
 * @param name {string} a key's name, or a machine variable (`LORE_LISTEN`)
 * @return {string} the value
 */
export func str(c as Config, name as string) as string {
    return $c.values[$name];
}

/**
 * An `int` setting.
 * @param c {Config} the configuration
 * @param name {string} the key's name
 * @return {int} the value
 */
export func integer(c as Config, name as string) as int {
    return convert.toInt($c.values[$name]);
}

/**
 * A `bool` setting, or a machine variable that is on when set to `1` or
 * `true`.
 * @param c {Config} the configuration
 * @param name {string} the key's name
 * @return {bool} the value
 */
export func flag(c as Config, name as string) as bool {
    return $c.values[$name] == "true" or $c.values[$name] == "1";
}

/**
 * A `duration` setting, in seconds.
 * @param c {Config} the configuration
 * @param name {string} the key's name
 * @return {int} the seconds
 */
export func seconds(c as Config, name as string) as int {
    def v as string init $c.values[$name];
    def n as int init convert.toInt($v[..len($v) - 1]);
    match ($v[len($v) - 1..]) {
        when "d" { return $n * 86400; }
        when "h" { return $n * 3600; }
        when "m" { return $n * 60; }
        else { return $n; }
    }
}

/**
 * A `list` setting.
 * @param c {Config} the configuration
 * @param name {string} the key's name
 * @return {list of string} the items
 */
export func items(c as Config, name as string) as list of string {
    if ($c.values[$name] == "") {
        return [];
    }
    return strings.split($c.values[$name], ",");
}

/**
 * A path setting, relative to `lore.toml`'s directory.
 * @param c {Config} the configuration
 * @param name {string} the key's name
 * @return {string} the path, `""` when unset
 */
export func filePath(c as Config, name as string) as string {
    def p as string init $c.values[$name];
    if ($p == "" or path.isAbs($p)) {
        return $p;
    }
    return path.join($c.dir, $p);
}

/**
 * Every variable lore reads: the keys' and the machine variables.
 * @return {list of string} the variable names
 */
export func allVars() as list of string {
    def out as list of string;
    for (def k in keys()) {
        $out[] = varName($k.name);
    }
    for (def v in machineVars()) {
        $out[] = $v;
    }
    return $out;
}

/**
 * `.env.example`: every variable, commented out, with its default.
 * @return {string} the file's text
 */
export func envExample() as string {
    def out as list of string init [
        "# Every variable lore reads, with its default. Copy to .env (mode 0600)",
        "# and uncomment what you set. Any of them may be read from a file",
        "# instead: LORE_DATABASE_FILE=/run/secrets/lore_db.",
        ""
    ];
    for (def k in keys()) {
        def choices as string init "";
        if (len($k.choices) > 0) {
            $choices = " (" + strings.join($k.choices, ", ") + ")";
        }
        $out[] = "# " + $k.help + $choices;
        $out[] = "#" + varName($k.name) + "=" + $k.value;
    }
    $out[] = "";
    $out[] = "# The database, as a connection string; it never sits in lore.toml.";
    $out[] = "#LORE_DATABASE=postgres://lore:secret@localhost/lore";
    $out[] = "# Where lore serve listens.";
    $out[] = "#LORE_LISTEN=:8080";
    $out[] = "# Keep sessions in this file, so a restart signs nobody out.";
    $out[] = "#LORE_SESSIONS_PATH=";
    $out[] = "# 1: lore serve applies pending migrations (as --migrate).";
    $out[] = "#LORE_MIGRATE=";
    $out[] = "# On an empty database, lore serve runs lore init with this admin.";
    $out[] = "#LORE_INIT_ADMIN=";
    $out[] = "# lore.toml somewhere other than the working directory.";
    $out[] = "#LORE_CONFIG=";
    $out[] = "# oidc: lore's client secret at the provider; best as LORE_OIDC_CLIENT_SECRET_FILE.";
    $out[] = "#LORE_OIDC_CLIENT_SECRET=";
    $out[] = "";
    $out[] = "# A publish target, as [[publish]] in lore.toml: NAME is lower-case letters and";
    $out[] = "# digits, FORMAT html, source or markdown.";
    $out[] = "#LORE_PUBLISH_NAME_FORMAT=html";
    $out[] = "#LORE_PUBLISH_NAME_OUT=/srv/www/wiki";
    $out[] = "#LORE_PUBLISH_NAME_AUTHORS=false";
    $out[] = "#LORE_PUBLISH_NAME_AFTER=";
    $out[] = "#LORE_PUBLISH_NAME_GIT_COMMIT=false";
    $out[] = "#LORE_PUBLISH_NAME_GIT_PUSH=";
    return strings.join($out, "\n") + "\n";
}

# The .env cascade's files, lowest first, as dotenv's: lore reads them one by
# one to say which file set a variable.
func cascadeFiles(profile as string) as list of string {
    def out as list of string init [".env", ".env.local"];
    if ($profile != "") {
        $out[] = ".env." + $profile;
        $out[] = ".env." + $profile + ".local";
    }
    return $out;
}

/**
 * Variables lore leaves alone although they start with `LORE_`: its test
 * suites' (`LORE_TEST_DATABASE`).
 */
export def const TEST_PREFIX as string init "LORE_TEST_";

# lorePart keeps the `LORE_*` variables of `vars`, test variables aside.
func lorePart(vars as map of string to string) as map of string to string {
    def out as map of string to string;
    for (def v in $vars) {
        if (strings.startsWith($v, "LORE_") and not strings.startsWith($v, TEST_PREFIX)) {
            $out[$v] = $vars[$v];
        }
    }
    return $out;
}

/**
 * Read the configuration: `lore.toml` from `configFile` (else `LORE_CONFIG`,
 * else the working directory, where it is optional), the `.env` cascade beside
 * it (the profile from `JENNIFER_ENV`), and the process environment's `LORE_*`
 * variables.
 *
 * `dotenv` refuses a `.env` file, or a file an `X_FILE` names, that group or
 * others can read or another user owns. A `LORE_*` variable that names no
 * setting stops lore, in a `.env` file and in the environment alike;
 * `LORE_TEST_*` is the test suites'.
 * @param configFile {string} `--config`, `""` when not given
 * @return {Config} the configuration
 * @throws {Error} kind "config" (see `resolve`), "toml" for malformed TOML,
 *     "dotenv" for a file that is refused or malformed
 */
export func load(configFile as string) as Config {
    def inputs as Inputs;
    def file as string init $configFile;
    if ($file == "") {
        $file = os.getEnv("LORE_CONFIG");
    }
    def required as bool init $file != "";
    if ($file == "") {
        $file = "lore.toml";
    }
    if (fs.exists($file)) {
        $inputs.toml = fs.readString($file);
    } elseif ($required) {
        fail("{$file}: no such file");
    }
    $inputs.dir = path.dir($file);
    for (def name in cascadeFiles(os.getEnv("JENNIFER_ENV"))) {
        def f as string init path.join($inputs.dir, $name);
        if (not fs.exists($f)) {
            continue;
        }
        def vars as map of string to string init dotenv.resolveFiles(lorePart(dotenv.read($f)));
        for (def v in $vars) {
            $inputs.dotenv[$v] = $vars[$v];
            $inputs.dotenvSource[$v] = $name;
        }
    }
    def env as map of string to string;
    for (def v in os.listEnv("LORE_")) {
        $env[$v] = os.getEnv($v);
    }
    $inputs.env = dotenv.resolveFiles(lorePart($env));
    return resolve($inputs);
}
