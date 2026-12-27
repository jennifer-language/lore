# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

/**
 * White-box tests for `oidc.j`: ID tokens signed here, with a key of a
 * provider made up for the test.
 * @module oidc_test
 */
use testing;
use crypto;
use time;
use encoding;
use json;

def const ISSUER as string init "https://id.example";

func settings() as Settings {
    return Settings{
        on: true,
        issuer: ISSUER,
        clientId: "lore",
        clientSecret: "secret",
        scope: "openid profile email groups",
        userClaim: "preferred_username",
        groupsClaim: "groups",
        emailClaim: "email",
        redirectUrl: "https://wiki.example/oidc/callback"
    };
}

# keyed is a provider with a fresh key, and the key to sign with.
func keyed() as list of string {
    def kp as crypto.Keypair init crypto.keypair("p256");
    def pem as string init encoding.decode("utf-8", $kp.private);
    def jwk as json.Value init json.decode(crypto.jwkPublic(encoding.encode("utf-8", $pem)));
    $jwk = json.set($jwk, "/kid", json.scalar("k1"));
    $jwk = json.set($jwk, "/alg", json.scalar("ES256"));
    def set as json.Value init json.set(json.map(), "/keys", json.list([$jwk]));
    return [$pem, json.encode($set)];
}

func provider(jwks as string) as Provider {
    def c as oauth.Config;
    return Provider{config: $c, issuer: ISSUER, jwks: $jwks, endSession: ""};
}

func token(pem as string, changes as map of string to string) as string {
    def now as int init time.unix(time.utc());
    def c as json.Value init json.map({
        "iss": ISSUER,
        "aud": "lore",
        "nonce": "n1",
        "preferred_username": "Alice",
        "email": "alice@example.org"
    });
    $c = json.set($c, "/exp", json.scalar($now + 300));
    $c = json.set($c, "/iat", json.scalar($now));
    $c = json.set(
        $c,
        "/groups",
        json.list([json.scalar("editors"), json.scalar("bad group!"), json.scalar("admins")]));
    for (def k in $changes) {
        if ($k == "exp") {
            $c = json.set($c, "/exp", json.scalar($now - 3600));
        } else {
            $c = json.set($c, "/" + $k, json.scalar($changes[$k]));
        }
    }
    return jwt.signWithKid("ES256", $c, encoding.encode("utf-8", $pem), "k1");
}

func testAGoodIdToken() {
    def k as list of string init keyed();
    def id as Identity init identity(provider($k[1]), settings(), token($k[0], {}), "n1");
    testing.assertEqual($id.refused, "");
    testing.assertEqual($id.user, "alice");
    testing.assertEqual($id.email, "alice@example.org");
    testing.assertEqual($id.groups, ["admins", "editors"]);
}

func testWhatIsRefused() {
    def k as list of string init keyed();
    def p as Provider init provider($k[1]);
    testing.assertContains(identity($p, settings(), token($k[0], {}), "other").refused, "nonce");
    testing.assertContains(
        identity($p, settings(), token($k[0], {"aud": "someone-else"}), "n1").refused,
        "does not check");
    testing.assertContains(
        identity($p, settings(), token($k[0], {"iss": "https://evil.example"}), "n1").refused,
        "does not check");
    testing.assertContains(
        identity($p, settings(), token($k[0], {"exp": ""}), "n1").refused,
        "does not check");
    testing.assertContains(
        identity($p, settings(), token($k[0], {"preferred_username": "a b"}), "n1").refused,
        "names no user");
    # Signed by another key: refused.
    def other as list of string init keyed();
    testing.assertContains(
        identity($p, settings(), token($other[0], {}), "n1").refused,
        "does not check");
}
