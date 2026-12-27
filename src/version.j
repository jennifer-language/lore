# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

/**
 * The version `lore --version` prints. `deck.toml` and the PKGBUILD name the
 * same one; `.github/workflows/version.yml` checks that they agree.
 * @module version
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */

/** The release this tree is. */
export def const NUMBER as string init "0.1.0";

/**
 * The line `lore --version` prints.
 * @return {string} `lore X.Y.Z`
 */
export func line() as string {
    return "lore " + NUMBER;
}
