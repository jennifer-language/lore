# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1

/**
 * White-box tests for `config.j`.
 * @module config_test
 */
use testing;
use regex;

func inputs(
    tomlText as string,
    dotenvVars as map of string to string,
    env as map of string to string) as Inputs {
    def i as Inputs;
    $i.toml = $tomlText;
    $i.dotenv = $dotenvVars;
    for (def v in $dotenvVars) {
        $i.dotenvSource[$v] = ".env";
    }
    $i.env = $env;
    $i.dir = "/etc/lore";
    return $i;
}

func testDefaultsWithoutAnything() {
    def c as Config init resolve(inputs("", {}, {}));
    testing.assertEqual(str($c, "mode"), "static");
    testing.assertEqual(str($c, "theme"), "spectrum");
    testing.assertEqual(str($c, "theme_mode"), "auto");
    testing.assertEqual(str($c, "front_page"), "Home");
    testing.assertEqual(str($c, "LORE_LISTEN"), ":8080");
    testing.assertEqual(integer($c, "password.min_length"), 12);
    testing.assertEqual(items($c, "password.classes"), []);
    testing.assertFalse(flag($c, "files.external_images"));
    testing.assertEqual($c.sources["theme"], "default");
}

# The process environment wins over .env, which wins over lore.toml.
func testPrecedence() {
    def t as string init 'theme = "nordic"' + "\n" + 'read = "signed-in"' + "\n" +
        'default_format = "myst"';
    def c as Config init resolve(inputs(
        $t,
        {"LORE_THEME": "carbon", "LORE_READ": "public"},
        {"LORE_THEME": "solar"}));
    testing.assertEqual(str($c, "theme"), "solar");
    testing.assertEqual($c.sources["theme"], "env LORE_THEME");
    testing.assertEqual(str($c, "read"), "public");
    testing.assertEqual($c.sources["read"], ".env");
    testing.assertEqual(str($c, "default_format"), "myst");
    testing.assertEqual($c.sources["default_format"], "lore.toml");
}

func testSectionsAndTheirVariables() {
    def t as string init "[password]\nmin_length = 14\n" + 'classes = ["lower", "digit"]';
    def c as Config init resolve(inputs($t, {}, {}));
    testing.assertEqual(integer($c, "password.min_length"), 14);
    testing.assertEqual(items($c, "password.classes"), ["lower", "digit"]);
    $c = resolve(inputs(
        $t,
        {},
        {"LORE_PASSWORD_MIN_LENGTH": "16", "LORE_PASSWORD_CLASSES": "upper, symbol"}));
    testing.assertEqual(integer($c, "password.min_length"), 16);
    testing.assertEqual(items($c, "password.classes"), ["upper", "symbol"]);
}

func refuses(
    tomlText as string,
    dotenvVars as map of string to string,
    env as map of string to string) as null {
    try {
        resolve(inputs($tomlText, $dotenvVars, $env));
    } catch (e) {
        testing.assertEqual($e.kind, "config");
        return;
    }
    testing.assertTrue(false);
}

# A typo never falls back to a default.
func testStrictness() {
    refuses("theem = \"nordic\"", {}, {});
    refuses("[password]\nmin_lenght = 3", {}, {});
    refuses("[password]\nmin_length = \"12\"", {}, {});
    refuses("theme_mode = \"sepia\"", {}, {});
    refuses("", {"LORE_THEEM": "x"}, {});
    refuses("", {}, {"LORE_PASSWORD_MIN_LENGTH": "twelve"});
    refuses("", {}, {"LORE_PASSWORD_CLASSES": "lower,emoji"});
    refuses("", {}, {"LORE_READ": "everyone"});
}

# Other variables in a .env file are left alone (JENNIFER_ENV, PATH, ...).
func testOtherDotenvVariablesAreIgnored() {
    def c as Config init resolve(inputs("", {"JENNIFER_ENV": "dev"}, {}));
    testing.assertEqual(str($c, "theme"), "spectrum");
}

func testMachineVariables() {
    def c as Config init resolve(inputs(
        "",
        {"LORE_DATABASE": "postgres://x"},
        {"LORE_MIGRATE": "1"}));
    testing.assertEqual(str($c, "LORE_DATABASE"), "postgres://x");
    testing.assertTrue(flag($c, "LORE_MIGRATE"));
    testing.assertFalse(flag($c, "LORE_INIT_ADMIN"));
}

func testVariableNames() {
    testing.assertEqual(varName("password.min_length"), "LORE_PASSWORD_MIN_LENGTH");
    testing.assertEqual(varName("theme_mode"), "LORE_THEME_MODE");
}

# A key with `_` in it is never read as a section: no two keys may share a
# variable, nor a key a machine variable.
func testNoTwoSettingsShareAVariable() {
    def seen as map of string to bool;
    for (def v in allVars()) {
        testing.assertFalse(maps.has($seen, $v));
        $seen[$v] = true;
    }
}

func testEveryDefaultPassesItsOwnCheck() {
    for (def k in keys()) {
        testing.assertEqual(check($k, $k.value, "default"), $k.value);
    }
}

func testPathsAreRelativeToTheConfigFile() {
    def c as Config init resolve(inputs("theme = \"house/theme.toml\"", {}, {}));
    testing.assertEqual(filePath($c, "theme"), "/etc/lore/house/theme.toml");
    testing.assertEqual(filePath($c, "pdf_font"), "");
}

# `.env.example` is generated, and the tracked copy must match it.
func testEnvExampleIsCurrent() {
    testing.assertEqual(fs.readString(".env.example"), envExample());
    for (def v in allVars()) {
        testing.assertContains(envExample(), "#" + $v + "=");
    }
}

func testLoadReadsDotenvAsASecret() {
    def dir as string init fs.makeTempDir(os.tempDir(), "lore-config-");
    def toml as string init path.join($dir, "lore.toml");
    fs.writeString($toml, 'theme = "nordic"');
    fs.writeString(path.join($dir, ".env"), "LORE_THEME_MODE=dark\n");
    fs.chmod(path.join($dir, ".env"), 0o644);
    try {
        load($toml);
        testing.assertTrue(false);
    } catch (e) {
        testing.assertEqual($e.kind, "dotenv");
        testing.assertContains($e.message, "chmod 600");
    }
    fs.chmod(path.join($dir, ".env"), 0o600);
    def c as Config init load($toml);
    testing.assertEqual(str($c, "theme"), "nordic");
    testing.assertEqual(str($c, "theme_mode"), "dark");
    testing.assertEqual($c.sources["theme_mode"], ".env");
    fs.removeAll($dir);
}

func testLoadReadsFileVariables() {
    def dir as string init fs.makeTempDir(os.tempDir(), "lore-config-");
    fs.writeString(path.join($dir, "db"), "postgres://lore:pw@localhost/lore\n");
    fs.chmod(path.join($dir, "db"), 0o600);
    fs.writeString(path.join($dir, ".env"), "LORE_DATABASE_FILE=" + path.join($dir, "db") + "\n");
    fs.chmod(path.join($dir, ".env"), 0o600);
    fs.writeString(path.join($dir, "lore.toml"), "");
    def c as Config init load(path.join($dir, "lore.toml"));
    testing.assertEqual(str($c, "LORE_DATABASE"), "postgres://lore:pw@localhost/lore");
    fs.removeAll($dir);
}

# An unknown LORE_* variable in the environment stops lore, as one in a .env
# file does; the test suites' own are left alone.
func testLoadRefusesAnUnknownEnvironmentVariable() {
    def dir as string init fs.makeTempDir(os.tempDir(), "lore-config-");
    fs.writeString(path.join($dir, "lore.toml"), "");
    os.setEnv("LORE_TEST_SOMETHING", "x");
    os.setEnv("LORE_THEMEX", "nordic");
    testing.assertThrowsArgs("load", [path.join($dir, "lore.toml")], "config");
    os.unsetEnv("LORE_THEMEX");
    os.setEnv("LORE_THEME", "nordic");
    testing.assertEqual(str(load(path.join($dir, "lore.toml")), "theme"), "nordic");
    os.unsetEnv("LORE_THEME");
    os.unsetEnv("LORE_TEST_SOMETHING");
    fs.removeAll($dir);
}

func testPublishTargets() {
    def t as string init '[[publish]]' + "\n" + 'name = "site"' + "\n" + 'format = "html"' + "\n" +
        'out = "/srv/www"' + "\n" + '[[publish]]' + "\n" + 'name = "repo"' + "\n" +
        'format = "markdown"' + "\n" + 'out = "git/wiki"' + "\n" +
        'git = { commit = true, push = "origin" }';
    def c as Config init resolve(inputs($t, {}, {"LORE_PUBLISH_SITE_AUTHORS": "true"}));
    testing.assertEqual(len($c.targets), 2);
    testing.assertEqual($c.targets[0].name, "repo");
    testing.assertTrue($c.targets[0].gitCommit);
    testing.assertEqual($c.targets[0].gitPush, "origin");
    testing.assertEqual($c.targets[1].out, "/srv/www");
    testing.assertTrue($c.targets[1].authors);
    # A target only in the environment needs a format and a folder.
    def env as Config init resolve(inputs(
        "",
        {},
        {"LORE_PUBLISH_BACKUP_FORMAT": "source", "LORE_PUBLISH_BACKUP_OUT": "/backup"}));
    testing.assertEqual($env.targets[0].name, "backup");
    testing.assertThrowsArgs(
        "resolve",
        [inputs("", {}, {"LORE_PUBLISH_X_FORMAT": "html"})],
        "config");
    testing.assertThrowsArgs(
        "resolve",
        [inputs("", {}, {"LORE_PUBLISH_X_COLOUR": "red"})],
        "config");
    def bad as list of string init [
        '[[publish]]' + "\n" + 'format = "html"' + "\n" + 'out = "x"',
        '[[publish]]' + "\n" + 'name = "Site"' + "\n" + 'format = "html"' + "\n" + 'out = "x"',
        '[[publish]]' + "\n" + 'name = "s"' + "\n" + 'format = "pdf"' + "\n" + 'out = "x"',
        '[[publish]]' + "\n" + 'name = "s"' + "\n" + 'format = "html"' + "\n" + 'out = "x"' + "\n" +
            'git = { commit = true }',
        '[[publish]]' + "\n" + 'name = "s"' + "\n" + 'format = "html"' + "\n" + 'out = "x"' + "\n" +
            'colour = 1'
    ];
    for (def b in $bad) {
        testing.assertThrowsArgs("resolve", [inputs($b, {}, {})], "config");
    }
}

# An unknown LORE_* variable stops lore, so a stale template would not start.
func testTheUnraidTemplateSetsKnownVariables() {
    def xml as string init fs.readString("packaging/unraid/lore.xml");
    def env as map of string to string;
    for (def m in regex.findAll('Target="(LORE_[A-Z_]+)"[^>]*(?:/>|>([^<]*)<)', $xml)) {
        $env[$m.groups[0]] = $m.groups[1];
    }
    testing.assertEqual(len($env), 6);
    def c as Config init resolve(inputs("", {}, $env));
    testing.assertEqual(str($c, "read"), "public");
    testing.assertEqual(str($c, "LORE_INIT_ADMIN"), "admin");
}
