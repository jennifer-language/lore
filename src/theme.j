# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.1

/**
 * lore's side of the themes, which come from `@jennifer/themes`, the deck
 * lore shares with grimoire and cantrip: resolve the `theme` setting, write
 * `theme.css` (the deck's custom properties, prefixed `lore`), and hand the
 * print layer to the book exports.
 *
 * Unlike grimoire, an unknown theme name is not quietly replaced by the
 * default: it stops lore at start, like any other bad setting.
 * @module theme
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use fs;
use path;

import "@jennifer/themes/" as themes;
import "@jennifer/themes/css.j" as css;
import "@jennifer/themes/model.j" as model;
import "@jennifer/themes/themefile.j" as themefile;

/** The theme lore wears when the configuration names none. */
export def const FALLBACK as string init "spectrum";

/** The custom property prefix: `--lore-bg`, `--lore-accent`, ... */
export def const PREFIX as string init "lore";

/** Where a theme file's own files are served and exported, below `static/`. */
export def const FILES_DIR as string init "theme/";

/**
 * The theme a `theme` setting names: a shipped theme, or a theme file read on
 * top of the shipped theme it extends (`FALLBACK` when it names none).
 * @param spec {string} a shipped theme's name, or a theme file's path (already
 *     made relative to `lore.toml`'s directory)
 * @return {themefile.Loaded} the theme, and for a file its directory,
 *     stylesheets, files and font faces
 * @throws {Error} kind "theme" for an unknown name or an unusable file
 */
export func resolve(spec as string) as themefile.Loaded {
    return themes.resolve($spec, FALLBACK);
}

/**
 * The theme as the pages show it: the deck's `web` layer.
 * @param l {themefile.Loaded} the resolved theme
 * @return {model.Resolved} its web layer
 */
export func web(l as themefile.Loaded) as model.Resolved {
    return themes.forLayer($l.theme, "web");
}

/**
 * The theme as the PDF, DOCX and ODT exports draw it: the `print` layer,
 * whose light palette is the paper's.
 * @param l {themefile.Loaded} the resolved theme
 * @return {model.Resolved} its print layer
 */
export func paper(l as themefile.Loaded) as model.Resolved {
    return themes.forLayer($l.theme, "print");
}

/**
 * `static/theme.css`: the deck's properties for both schemes (the scheme
 * chosen by `data-theme` on the root, none following the system), then a
 * theme file's font faces and its own web stylesheet, which win.
 * @param l {themefile.Loaded} the resolved theme
 * @return {string} the stylesheet
 */
export func stylesheet(l as themefile.Loaded) as string {
    def out as string init css.stylesheet(
        web($l),
        css.CssOptions{prefix: PREFIX, attribute: "data-theme", autoValue: ""});
    def faces as string init css.fontFaces($l.faces, FILES_DIR);
    if ($faces != "") {
        $out = $out + "\n/* the theme's fonts */\n" + $faces;
    }
    def own as string init themefile.stylesheetFor($l, "web");
    if ($own != "") {
        $out = $out + "\n/* the theme's own stylesheet */\n" +
            fs.readString(path.join($l.dir, $own));
    }
    return $out;
}

/**
 * The value of the root's `data-theme` for a `theme_mode` setting: what a
 * reader without a choice of their own sees.
 * @param mode {string} `auto`, `light` or `dark`
 * @return {string} `""` for `auto` (follow the system), else the mode
 */
export func rootMode(mode as string) as string {
    if ($mode == "auto") {
        return "";
    }
    return $mode;
}

/**
 * The names of the shipped themes, for messages.
 * @return {list of string} the names, alphabetically
 */
export func names() as list of string {
    return themes.names();
}
