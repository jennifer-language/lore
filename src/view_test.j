# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

/**
 * White-box tests for `view.j`: the escaping rule on every shipped template.
 * @module view_test
 */
use testing;
use os;

def const HOSTILE as string init "<script>x</script>\"'";

func site() as Site {
    return Site{root: "/", mode: "", frontPage: "Home", version: "0.1.0"};
}

func hostileSite() as Site {
    return Site{root: HOSTILE, mode: HOSTILE, frontPage: HOSTILE, version: HOSTILE};
}

# Every value a shipped template prints goes through `| html`, `.bodyHtml`
# aside.
func testEveryShippedTemplateEscapes() {
    for (def name in fs.list("templates")) {
        testing.assertEqual(unescaped(fs.readString(path.join("templates", $name))), []);
    }
}

func testTheRuleFindsABareValue() {
    testing.assertEqual(
        unescaped('<p>{{ .name }}</p>{{ .x | upper }}'),
        ['{{ .name }}', '{{ .x | upper }}']);
    testing.assertEqual(
        unescaped(
            '{{ if .a }}{{ .a | html }}{{ end }}' +
                '{{ range .xs }}{{- .y | html -}}{{ end }}{{ .bodyHtml }}'),
        []);
    testing.assertEqual(unescaped('{{/* a comment */}}{{ $x := .a }}{{ template "t" . }}'), []);
}

# Every template, rendered with every string in its data hostile, prints none
# of it unescaped.
func testHostileDataStaysEscaped() {
    def v as View init load("templates", "");
    def s as Site init hostileSite();
    def outputs as list of string init [
        render($v, "page", pageData($s, HOSTILE, HOSTILE, "<p>body</p>", 3, HOSTILE, HOSTILE)),
        render($v, "missing", missingData($s, HOSTILE)),
        render(
            $v,
            "list",
            listData(
                $s,
                HOSTILE,
                HOSTILE,
                [Item{url: HOSTILE, label: HOSTILE, note: HOSTILE, class: HOSTILE}],
                HOSTILE)),
        render($v, "list", listData($s, HOSTILE, HOSTILE, [], HOSTILE)),
        render($v, "error", errorData($s, HOSTILE, HOSTILE)),
        render($v, "edit", editData($s, hostileEdit())),
        render(
            $v,
            "history",
            historyData(
                $s,
                HOSTILE,
                [
                    HistoryRow{
                        rev: 1,
                        when: HOSTILE,
                             author: HOSTILE,
                             via: HOSTILE,
                             comment: HOSTILE,
                             format: HOSTILE,
                             size: 3,
                             delta: 3
                    }
                ],
                             true,
                             2,
                             true)),
                             render($v, "move", moveData($s, HOSTILE, 2, HOSTILE, HOSTILE, 3, 1)),
                             render($v, "purge", purgeData($s, HOSTILE, 1, HOSTILE)),
                             render(
            $v,
                             "audit",
                             auditData(
                $s,
                             [
                    AuditRow{
                        when: HOSTILE, what: HOSTILE, user: HOSTILE, by: HOSTILE, reason: HOSTILE
                    }
                ],
                             HOSTILE)),
                             render($v, "delete", deleteData($s, HOSTILE, 2, [HOSTILE], HOSTILE)),
                             render(
            $v,
                             "recent",
                             recentData(
                $s,
                             [
                    RecentRow{
                        page: HOSTILE,
                             rev: 2,
                             when: HOSTILE,
                                  author: HOSTILE,
                                  comment: HOSTILE,
                                  delta: HOSTILE
                    }
                ],
                                  true,
                                  true)),
                                  render($v, "login", loginData($s, HOSTILE, HOSTILE, HOSTILE)),
                                  render(
            $v,
                                  "proposals",
                                  proposalsData(
                $s,
                                  [Item{
                    url: HOSTILE, label: HOSTILE, note: HOSTILE, class: HOSTILE
                }],
                                  [Item{
                    url: HOSTILE, label: HOSTILE, note: HOSTILE, class: HOSTILE
                }])),
                                  render(
            $v,
                                  "groups",
                                  groupsData(
                $s,
                                  [
                    GroupRow{
                        name: HOSTILE, description: HOSTILE, members: [HOSTILE], grants: [HOSTILE]
                    }
                ],
                                  [HOSTILE],
                                  true,
                                  true,
                                  HOSTILE)),
                                  render(
            $v, "password", passwordData($s, true, HOSTILE, [HOSTILE], HOSTILE)),
                                  render(
            $v,
                                  "missing",
                                  withViewer(
                missingData($s, HOSTILE),
                                  Viewer{
                    user: HOSTILE, canManage: true, csrf: HOSTILE, signIn: true
                }))
    ];
    for (def out in $outputs) {
        testing.assertFalse(strings.contains($out, "<script>x"));
        testing.assertFalse(strings.contains($out, "\"'"));
    }
}

func hostileEdit() as Edit {
    return Edit{
        name: HOSTILE,
        creating: false,
        baseRev: 2,
        format: HOSTILE,
        body: HOSTILE,
        comment: HOSTILE,
        notice: HOSTILE,
        problems: [HOSTILE],
        losses: [HOSTILE],
        previewHtml: "",
        saveAnyway: true,
        current: HOSTILE,
        currentRev: 2,
        currentAuthor: HOSTILE,
        editing: HOSTILE,
        action: HOSTILE,
        heading: HOSTILE,
        buttons: [Button{value: HOSTILE, label: HOSTILE}]
    };
}

func testTheHeaderShowsWhoIsReading() {
    def v as View init load("templates", "");
    def d as json.Value init missingData(site(), "Nope");
    def anon as string init render(
        $v,
        "missing",
        withViewer($d, Viewer{user: "", canManage: false, csrf: "", signIn: true}));
    testing.assertContains($anon, 'href="/login">Sign in</a>');
    testing.assertFalse(strings.contains($anon, "Create it"));
    def signed as string init render(
        $v,
        "missing",
        withViewer(
            json.set($d, "/mayEdit", json.scalar(true)),
            Viewer{user: "ann", canManage: true, csrf: "tok", signIn: true}));
    testing.assertContains($signed, '<input type="hidden" name="csrf" value="tok">');
    testing.assertContains($signed, '<a href="/groups">Groups</a>');
    testing.assertFalse(strings.contains($anon, "/groups"));
    testing.assertContains($signed, ">Sign out</button>");
    testing.assertContains($signed, '<a href="/edit/Nope">Create it</a>');
}

func testTheEditForm() {
    def e as Edit;
    $e.name = "Deck guide";
    $e.baseRev = 4;
    $e.format = "rst";
    $e.body = "Text";
    def out as string init render(load("templates", ""), "edit", editData(site(), $e));
    testing.assertContains(
        $out,
        '<form class="lore-edit" method="post" action="/edit/Deck_guide" data-preview="/preview/Deck_guide">');
    testing.assertContains($out, '<input type="hidden" name="base_rev" value="4">');
    testing.assertContains($out, '<option value="rst" selected>rst</option>');
    testing.assertFalse(strings.contains($out, "Save anyway"));
}

func testAPage() {
    def v as View init load("templates", "");
    def out as string init render(
        $v,
        "page",
        pageData(
            site(),
            "Deck guide",
            "The guide",
            "<p>Hello</p>",
            3,
            "2026-12-17T10:00:00Z",
            "markdown"));
    testing.assertContains($out, "<title>The guide</title>");
    testing.assertContains($out, "<p>Hello</p>");
    testing.assertContains($out, 'href="/static/theme.css"');
    testing.assertContains($out, 'href="/wiki/Home"');
    testing.assertContains($out, "revision 3");
    testing.assertFalse(strings.contains($out, "data-theme"));
}

func testThemeModeOnTheRoot() {
    def s as Site init site();
    $s.mode = "dark";
    def out as string init render(load("templates", ""), "missing", missingData($s, "Nope"));
    testing.assertContains($out, '<html lang="en" data-theme="dark">');
}

# theme.css comes before lore.css, so lore.css reads defined properties.
func testThemeCssIsLinkedFirst() {
    def out as string init render(load("templates", ""), "missing", missingData(site(), "x"));
    testing.assertTrue(strings.indexOf($out, "theme.css") < strings.indexOf($out, "lore.css"));
}

func testTheFooterLinksToTheProject() {
    def out as string init render(load("templates", ""), "missing", missingData(site(), "x"));
    testing.assertContains(
        $out,
        "<a href=\"https://github.com/jennifer-language/lore\">Jennifer's Lore</a></footer>");
}

# lore.js marks the reader's mode and shows the switch; without it, it stays
# hidden.
func testTheColourModeSwitch() {
    def out as string init render(load("templates", ""), "missing", missingData(site(), "x"));
    testing.assertContains($out, 'aria-label="Colour mode" hidden>');
    for (def m in ["light", "auto", "dark"]) {
        testing.assertContains($out, 'role="radio" aria-checked="false" data-mode="' + $m + '"');
    }
    testing.assertEqual(len(strings.split($out, "<svg ")), 4);
    testing.assertEqual(len(strings.split($out, "</svg>")), 4);
}

func testAnOverrideReplacesOneTemplate() {
    def dir as string init fs.makeTempDir(os.tempDir(), "lore-templates-");
    fs.writeString(
        path.join($dir, "missing.tmpl"),
        '{{ define "content" }}<p>Nothing at {{ .name | html }}</p>{{ end }}');
    def v as View init load("templates", $dir);
    testing.assertContains(render($v, "missing", missingData(site(), "X")), "<p>Nothing at X</p>");
    testing.assertContains(render($v, "error", errorData(site(), "Oops", "m")), "Oops");
    fs.removeAll($dir);
}

func testPageUrls() {
    testing.assertEqual(pageUrl(site(), "Deck guide/Install"), "/wiki/Deck_guide/Install");
    def s as Site init site();
    $s.root = "../../";
    testing.assertEqual(pageUrl($s, "Home"), "../../wiki/Home");
}
