# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1

/**
 * White-box tests for `lore.j`.
 * @module lore_test
 */
use testing;
use os;

func testHealthUrl() {
    testing.assertEqual(healthUrl(":8080"), "http://127.0.0.1:8080/healthz");
    testing.assertEqual(healthUrl("0.0.0.0:9000"), "http://127.0.0.1:9000/healthz");
    testing.assertEqual(healthUrl("10.0.0.5:8080"), "http://10.0.0.5:8080/healthz");
}

func testTheWelcomePageLinksAMissingPage() {
    def tree as doctree.Node init markup.parse("markdown", WELCOME);
    testing.assertEqual(markup.title($tree, "Home"), "Welcome");
    testing.assertEqual(links.targets($tree), ["Another page"]);
}

func testVersionAndHelp() {
    testing.assertEqual(run(".", ["lore", "--version"]), 0);
    testing.assertEqual(run(".", ["lore", "--no-such-flag"]), 2);
}

func testSsoNeedsTrustedProxies() {
    def c as config.Config init config.resolve(config.Inputs{
        toml: 'mode = "sso"',
        dotenv: {},
        dotenvSource: {},
        env: {},
        dir: "."
    });
    testing.assertThrowsArgs("ssoSettings", [$c], "config");
    def ok as config.Config init config.resolve(config.Inputs{
        toml: 'mode = "sso"' + "\n" + '[sso]' + "\n" + 'trusted_proxies = ["10.0.0.0/8"]',
        dotenv: {},
        dotenvSource: {},
        env: {},
        dir: "."
    });
    def s as sso.Settings init ssoSettings($ok);
    testing.assertTrue($s.on);
    testing.assertEqual($s.userHeader, "Remote-User");
}

func testInitWritesTheFrontPageOnce() {
    if (os.getEnv("LORE_TEST_DATABASE") == "") {
        return;
    }
    def st as store.Store init store.open(os.getEnv("LORE_TEST_DATABASE"));
    store.dropAll($st);
    store.migrate($st);
    testing.assertTrue(initPages($st, "home"));
    testing.assertFalse(initPages($st, "home"));
    testing.assertEqual(store.page($st, "Home").title, "Welcome");
    store.close($st);
}

func testRulesText() {
    testing.assertEqual(rulesText(12, []), "At least 12 characters.");
    testing.assertEqual(
        rulesText(14, ["upper", "digit"]),
        "At least 14 characters, with an upper-case letter, a digit.");
}

func testInitMakesOneAdmin() {
    if (os.getEnv("LORE_TEST_DATABASE") == "") {
        return;
    }
    def st as store.Store init store.open(os.getEnv("LORE_TEST_DATABASE"));
    store.dropAll($st);
    store.migrate($st);
    testing.assertThrowsArgs("initAdmin", [$st, "Not A Name"], "value");
    def pw as string init initAdmin($st, "boss");
    testing.assertEqual(len($pw), 20);
    def u as store.User init store.user($st, "boss");
    testing.assertEqual(store.userGroups($st, "boss"), ["admins"]);
    testing.assertTrue($u.mustChange);
    testing.assertTrue(auth.verify($pw, $u.passwordHash));
    testing.assertEqual(initAdmin($st, "other"), "");
    testing.assertFalse(store.hasUser($st, "other"));
    store.close($st);
}

# The man page names every command and every long option the parser knows.
func testTheManPageListsEveryCommandAndOption() {
    # roff writes a hyphen as \-; read it back as one.
    def man as string init strings.replace(fs.readString("packaging/man/lore.1"), "\\-", "-");
    def missing as list of string;
    for (def c in parser().commands) {
        if (not strings.contains($man, "\n.B " + $c.name)) {
            $missing[] = $c.name;
        }
        for (def a in $c.parser.args) {
            if ($a.kind != "positional" and $a.name != "help" and
                not strings.contains($man, "--" + $a.name)) {
                $missing[] = $c.name + " --" + $a.name;
            }
        }
        for (def sub in $c.parser.commands) {
            if (not strings.contains($man, $c.name + " " + $sub.name)) {
                $missing[] = $c.name + " " + $sub.name;
            }
        }
    }
    testing.assertEqual($missing, []);
}

func limitsConfig(toml as string, env as map of string to string) as config.Config {
    return config.resolve(config.Inputs{
        toml: $toml,
        dotenv: {},
        dotenvSource: {},
        env: $env,
        dir: "."
    });
}

func testRateLimitsAreSettings() {
    def d as auth.Limits init limitsOf(limitsConfig("", {}));
    testing.assertEqual($d.signInsPerUser, 5);
    testing.assertEqual($d.signInWindow, 900);
    testing.assertEqual($d.apiReads, 300);
    def c as config.Config init limitsConfig(
        '[limits]' + "\n" + 'api_reads_per_minute = 1000' + "\n" + 'sign_in_window = "1h"',
        {"LORE_LIMITS_SEARCHES_PER_MINUTE": "5"});
    def l as auth.Limits init limitsOf($c);
    testing.assertEqual($l.apiReads, 1000);
    testing.assertEqual($l.signInWindow, 3600);
    testing.assertEqual($l.searchesPerMinute, 5);
    testing.assertEqual(auth.open("", $l).limits.apiReads, 1000);
    testing.assertThrowsArgs(
        "limitsOf",
        [limitsConfig('[limits]' + "\n" + 'api_writes_per_minute = 0', {})],
        "config");
}
