# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0
# pragma-jennifer-capability: net

/**
 * `mode = "oidc"`: lore signs readers in through an OpenID Connect provider
 * itself (Authelia, Keycloak, authentik, Entra ID, ...), no forward-auth proxy
 * in front. The authorization code flow with PKCE (`oauth`), a nonce, and the
 * ID token checked against the provider's keys (`jwt.verifyJwks`): issuer,
 * audience, expiry and nonce. The user is a claim (`preferred_username` by
 * default), their groups another (`groups`), and lore's grants name those
 * groups, as in `sso` mode; a user's groups are kept from their last sign-in
 * (`users.sso_groups`), for the browser and for their API tokens.
 * @module oidc
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use strings;
use regex;
use json;
use lists;
import "oauth.j" as oauth;
import "jwt.j" as jwt;
import "http.j" as http;
import "./sso.j" as sso;

/**
 * The provider and how lore reads its tokens, `[oidc]` in `lore.toml`.
 * @field on {bool} whether lore is in `oidc` mode
 * @field issuer {string} the provider's issuer URL (https)
 * @field clientId {string} lore's client id there
 * @field clientSecret {string} its secret (`LORE_OIDC_CLIENT_SECRET`)
 * @field scope {string} the scopes asked for
 * @field userClaim {string} the claim naming the user
 * @field groupsClaim {string} the claim listing their groups
 * @field emailClaim {string} the claim with their address
 * @field redirectUrl {string} where the provider sends readers back:
 *     `base_url` + `oidc/callback`
 */
export def struct Settings {
    on as bool,
    issuer as string,
    clientId as string,
    clientSecret as string,
    scope as string,
    userClaim as string,
    groupsClaim as string,
    emailClaim as string,
    redirectUrl as string
};

/**
 * The provider as discovered: its endpoints and its signing keys.
 * @field config {oauth.Config} the endpoints and the client
 * @field issuer {string} the issuer its metadata names
 * @field jwks {string} its key set (JSON)
 * @field endSession {string} its logout endpoint, `""` for none
 */
export def struct Provider {
    config as oauth.Config,
    issuer as string,
    jwks as string,
    endSession as string
};

/**
 * A sign-in begun: what the callback needs, kept until the provider answers.
 * @field url {string} where to send the reader
 * @field state {string} the request's state
 * @field verifier {string} its PKCE verifier
 * @field nonce {string} the nonce the ID token must carry
 */
export def struct Pending {
    url as string,
    state as string,
    verifier as string,
    nonce as string
};

/**
 * Who signed in.
 * @field user {string} the user name, `""` when refused
 * @field email {string} their address, `""` for none
 * @field groups {list of string} their groups
 * @field refused {string} why the token was refused, `""` when it was not
 */
export def struct Identity {
    user as string,
    email as string,
    groups as list of string,
    refused as string
};

func fail(message as string) as null {
    throw Error{kind: "oidc", message: $message};
}

/**
 * Find the provider: its metadata (`.well-known/openid-configuration`) and
 * its keys.
 * @param s {Settings} the settings
 * @return {Provider} the provider
 * @throws {Error} kind "oauth" or "net" when it cannot be reached; "oidc"
 *     for metadata without keys
 */
export func discover(s as Settings) as Provider {
    def d as oauth.Discovery init oauth.discoverMetadata(
        $s.issuer,
        $s.clientId,
        $s.clientSecret,
        $s.scope);
    if (not json.has($d.metadata, "/jwks_uri")) {
        fail($s.issuer + " names no jwks_uri: lore cannot check its ID tokens");
    }
    def keys as http.Response init http.get(
        json.asString($d.metadata, "/jwks_uri"),
        {"Accept": "application/json"});
    if ($keys.status != 200) {
        fail($s.issuer + ": its key set answered HTTP {$keys.status}");
    }
    def endSession as string init "";
    if (json.has($d.metadata, "/end_session_endpoint")) {
        $endSession = json.asString($d.metadata, "/end_session_endpoint");
    }
    def issuer as string init $s.issuer;
    if (json.has($d.metadata, "/issuer")) {
        $issuer = json.asString($d.metadata, "/issuer");
    }
    return Provider{config: $d.config, issuer: $issuer, jwks: $keys.body, endSession: $endSession};
}

/**
 * Begin a sign-in: the provider's authorization URL, with PKCE, a state and
 * a nonce.
 * @param p {Provider} the provider
 * @param s {Settings} the settings
 * @param nonce {string} a fresh random nonce
 * @return {Pending} where to go, and what the callback checks
 */
export func begin(p as Provider, s as Settings, nonce as string) as Pending {
    def r as oauth.AuthRequest init oauth.authorizeParams(
        $p.config,
        $s.redirectUrl,
        {"nonce": $nonce});
    return Pending{url: $r.url, state: $r.state, verifier: $r.verifier, nonce: $nonce};
}

/**
 * Finish a sign-in: the code exchanged for tokens, the ID token checked.
 * @param p {Provider} the provider
 * @param s {Settings} the settings
 * @param pending {Pending} what `begin` returned, found by the state
 * @param code {string} the code the provider sent back
 * @return {Identity} who signed in, or why not
 * @throws {Error} kind "oauth" when the provider refuses the code
 */
export func finish(p as Provider, s as Settings, pending as Pending, code as string) as Identity {
    def r as oauth.AuthRequest init oauth.AuthRequest{
        url: "",
        state: $pending.state,
        verifier: $pending.verifier,
        redirectUri: $s.redirectUrl
    };
    def token as oauth.Token init oauth.exchangeCode($p.config, $r, $code);
    if ($token.idToken == "") {
        def none as Identity init Identity{
            user: "",
            email: "",
            groups: [],
            refused: "the provider sent no ID token (is openid among the scopes?)"
        };
        return $none;
    }
    return identity($p, $s, $token.idToken, $pending.nonce);
}

# claimText is a string claim, `""` when it is missing or no string.
func claimText(claims as json.Value, name as string) as string {
    def ptr as string init "/" + $name;
    if (not json.has($claims, $ptr) or json.typeOf($claims, $ptr) != "string") {
        return "";
    }
    return json.asString($claims, $ptr);
}

/**
 * Check an ID token and read who it names: its signature by one of the
 * provider's keys, its issuer, audience, expiry and nonce; the user, their
 * address and groups from the claims the settings name.
 * @param p {Provider} the provider
 * @param s {Settings} the settings
 * @param idToken {string} the ID token
 * @param nonce {string} the nonce the sign-in sent
 * @return {Identity} who it names, or why it is refused
 */
export func identity(p as Provider, s as Settings, idToken as string, nonce as string) as Identity {
    def out as Identity init Identity{user: "", email: "", groups: [], refused: ""};
    def claims as json.Value;
    try {
        def alg as string init json.asString(jwt.header($idToken), "/alg");
        $claims = jwt.verifyJwks(
            $alg,
            $idToken,
            $p.jwks,
            jwt.Policy{iss: $p.issuer, aud: $s.clientId, requireExp: true, leewaySec: 60});
    } catch (e) {
        if ($e.kind == "limit") {
            throw $e;
        }
        $out.refused = "the ID token does not check: " + $e.message;
        return $out;
    }
    if (claimText($claims, "nonce") != $nonce) {
        $out.refused = "the ID token's nonce is not this sign-in's";
        return $out;
    }
    def user as string init strings.lower(strings.trim(claimText($claims, $s.userClaim)));
    if (not regex.matches(sso.USER_PATTERN, $user)) {
        $out.refused = "the claim " + $s.userClaim + " names no user lore can take: \"" + $user +
            "\"";
        return $out;
    }
    $out.user = $user;
    $out.email = claimText($claims, $s.emailClaim);
    def gptr as string init "/" + $s.groupsClaim;
    if (json.has($claims, $gptr) and json.typeOf($claims, $gptr) == "list") {
        def gs as list of string;
        for (def i in 0..json.length($claims, $gptr)) {
            def item as string init $gptr + "/{$i}";
            if (json.typeOf($claims, $item) == "string" and
                regex.matches(sso.GROUP_PATTERN, json.asString($claims, $item))) {
                $gs[] = json.asString($claims, $item);
            }
        }
        $out.groups = lists.sort(lists.unique($gs));
    }
    return $out;
}
