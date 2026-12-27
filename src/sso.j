# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1

/**
 * `sso` mode: an SSO portal (Authelia) behind the reverse proxy's
 * forward-auth vouches for the user, and the proxy passes them on as headers
 * (`Remote-User`, `Remote-Groups`, `Remote-Email`, `Remote-Name`). lore
 * believes those headers only from the proxy: a request from anywhere else
 * that carries one is refused, not served as anonymous, since a header lore
 * ignored would hide a misconfigured proxy.
 *
 * Pure: the settings and a request's address and headers come in as values.
 * @module sso
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use strings;
use regex;
use lists;
import "ipnet.j" as ipnet;

/** What a user name from the portal may be. */
export def const USER_PATTERN as string init '^[A-Za-z0-9][A-Za-z0-9._@+-]{0,127}$';

/** What a group name from the portal may be; others are left out. */
export def const GROUP_PATTERN as string init '^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$';

/**
 * The `[sso]` settings, read once.
 * @field on {bool} whether the wiki is in `sso` mode
 * @field nets {list of ipnet.Network} the proxy's networks
 * @field unix {bool} whether a request over a Unix socket comes from the proxy
 * @field userHeader {string} the header naming the user
 * @field groupsHeader {string} the header listing their groups
 * @field emailHeader {string} the header with their address
 * @field nameHeader {string} the header with their full name
 * @field logoutUrl {string} where `/logout` sends a user, `""` for the front page
 */
export def struct Settings {
    on as bool,
    nets as list of ipnet.Network,
    unix as bool,
    userHeader as string,
    groupsHeader as string,
    emailHeader as string,
    nameHeader as string,
    logoutUrl as string
};

/**
 * Who the portal says a request comes from.
 * @field user {string} the user, `""` for none (anonymous)
 * @field groups {list of string} their groups
 * @field email {string} their address, `""` for none
 * @field refused {string} why the request is refused, `""` when it is not
 */
export def struct Identity {
    user as string,
    groups as list of string,
    email as string,
    refused as string
};

/**
 * The settings of `sso` mode.
 * @param proxies {list of string} `trusted_proxies`: CIDRs, single
 *     addresses, or `unix:` for requests over lore's Unix socket
 * @param headers {list of string} the user, groups, email and name headers
 * @param logoutUrl {string} `logout_url`
 * @return {Settings} the settings
 * @throws {Error} kind "config" for no proxies or one that does not parse
 */
export func settings(
    proxies as list of string,
    headers as list of string,
    logoutUrl as string) as Settings {
    def s as Settings;
    $s.on = true;
    if (len($proxies) == 0) {
        throw Error{
            kind: "config",
            message: "mode = \"sso\" needs sso.trusted_proxies: the addresses the proxy " +
                "connects from"
        };
    }
    for (def p in $proxies) {
        if (strings.startsWith($p, "unix:")) {
            $s.unix = true;
            continue;
        }
        def cidr as string init $p;
        if (not strings.contains($cidr, "/")) {
            $cidr = $cidr + "/32";
            if (strings.contains($p, ":")) {
                $cidr = $p + "/128";
            }
        }
        try {
            $s.nets[] = ipnet.parse($cidr);
        } catch (e) {
            if ($e.kind != "ipnet") {
                throw $e;
            }
            throw Error{
                kind: "config",
                message: "sso.trusted_proxies: \"" + $p + "\" is no address or network"
            };
        }
    }
    $s.userHeader = $headers[0];
    $s.groupsHeader = $headers[1];
    $s.emailHeader = $headers[2];
    $s.nameHeader = $headers[3];
    $s.logoutUrl = $logoutUrl;
    return $s;
}

/**
 * Whether a request comes from the proxy.
 * @param s {Settings} the settings
 * @param host {string} the peer's address without the port (`web.remoteHost`);
 *     not an address for a request over a Unix socket
 * @return {bool} true when it does
 */
export func fromProxy(s as Settings, host as string) as bool {
    def addr as ipnet.Address;
    try {
        $addr = ipnet.parseAddress($host);
    } catch (e) {
        if ($e.kind != "ipnet") {
            throw $e;
        }
        return $s.unix;
    }
    for (def n in $s.nets) {
        if (ipnet.contains($n, $addr)) {
            return true;
        }
    }
    return false;
}

/**
 * The groups in a groups header: comma-separated, trimmed; a name that is not
 * a group name is left out.
 * @param value {string} the header's value
 * @return {list of string} the groups, sorted, each once
 */
export func groups(value as string) as list of string {
    def out as list of string;
    for (def g in strings.split($value, ",")) {
        def name as string init strings.trim($g);
        if (regex.matches(GROUP_PATTERN, $name)) {
            $out[] = $name;
        }
    }
    return lists.sort(lists.unique($out));
}

/**
 * Who a request is, from its peer address and its headers.
 * @param s {Settings} the settings
 * @param host {string} the peer's address without the port
 * @param header {func(string) as string} reads a request header, `""` when
 *     absent
 * @return {Identity} the identity; `refused` set for headers from elsewhere
 *     or a user name lore cannot take
 */
export func identity(s as Settings, host as string, header as func(string) as string) as Identity {
    def id as Identity;
    def present as bool;
    for (def h in [$s.userHeader, $s.groupsHeader, $s.emailHeader, $s.nameHeader]) {
        if ($header($h) != "") {
            $present = true;
        }
    }
    if (not fromProxy($s, $host)) {
        if ($present) {
            $id.refused = "a request with " + $s.userHeader + " headers came from " + $host +
                ", which is not one of sso.trusted_proxies";
        }
        return $id;
    }
    def user as string init strings.trim($header($s.userHeader));
    if ($user == "") {
        return $id;
    }
    if (not regex.matches(USER_PATTERN, $user)) {
        $id.refused = "the portal named a user lore cannot take: \"" + $user + "\"";
        return $id;
    }
    $id.user = $user;
    $id.groups = groups($header($s.groupsHeader));
    $id.email = strings.trim($header($s.emailHeader));
    return $id;
}
