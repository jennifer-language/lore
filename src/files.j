# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

/**
 * Files: any file a page refers to, kept in the database as a page of its
 * own, its name the file's (`Project1/schema.png`, `Handbook/Report.pdf`).
 * A page embeds an image with `![schema](./schema.png)` and links to any file
 * with `[the report](./Report.pdf)`; the file's page shows it, its history
 * and its description.
 *
 * - A file's type comes from its name's extension; an image's bytes must be
 *   the image its extension says (`images.info`).
 * - Only types a browser shows without running anything are served inline
 *   (images, PDF, plain text); every other file is a download, so an
 *   uploaded HTML or SVG file cannot run in the wiki's origin.
 * - A JPEG or PNG upload is decoded and encoded again, which drops its
 *   metadata (a photo's place and camera), unless `strip_metadata` is off.
 * @module files
 * @author mplx <mplx@jennifer-lang.dev>
 * @license LGPL-3.0-only
 */
use strings;
use lists;
use maps;
use path;
use images;

/** The media type of each extension lore knows; others are octet streams. */
export def const TYPES as map of string to string init {
    ".png": "image/png",
    ".jpg": "image/jpeg",
    ".jpeg": "image/jpeg",
    ".gif": "image/gif",
    ".webp": "image/webp",
    ".svg": "image/svg+xml",
    ".pdf": "application/pdf",
    ".txt": "text/plain; charset=utf-8",
    ".csv": "text/csv; charset=utf-8",
    ".md": "text/markdown; charset=utf-8",
    ".json": "application/json",
    ".xml": "application/xml",
    ".html": "text/html; charset=utf-8",
    ".htm": "text/html; charset=utf-8",
    ".zip": "application/zip",
    ".gz": "application/gzip",
    ".tar": "application/x-tar",
    ".docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
    ".xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
    ".pptx": "application/vnd.openxmlformats-officedocument.presentationml.presentation",
    ".odt": "application/vnd.oasis.opendocument.text",
    ".ods": "application/vnd.oasis.opendocument.spreadsheet",
    ".odp": "application/vnd.oasis.opendocument.presentation",
    ".mp3": "audio/mpeg",
    ".ogg": "audio/ogg",
    ".mp4": "video/mp4",
    ".webm": "video/webm"
};

/** The types served inline: shown by a browser, nothing in them runs. */
export def const INLINE as list of string init [
    "image/png",
    "image/jpeg",
    "image/gif",
    "image/webp",
    "application/pdf",
    "text/plain; charset=utf-8",
    "audio/mpeg",
    "audio/ogg",
    "video/mp4",
    "video/webm"
];

/** The extensions `images.info` checks: an upload must be such an image. */
export def const CHECKED as map of string to string init {
    ".png": "png",
    ".jpg": "jpeg",
    ".jpeg": "jpeg",
    ".gif": "gif"
};

/**
 * Whether a name is a file's: its last part has an extension.
 * @param name {string} a page name
 * @return {bool} true for `Project1/schema.png`, false for `Project1/Schema`
 */
export func looksLikeFile(name as string) as bool {
    return extOf($name) != "";
}

# extOf is the extension of the name's last part, lower case, `""` for none.
func extOf(name as string) as string {
    def last as string init path.base($name);
    def dot as int init strings.lastIndexOf($last, ".");
    if ($dot <= 0 or $dot == len($last) - 1) {
        return "";
    }
    return strings.lower($last[$dot..]);
}

/**
 * A file's media type, from its name.
 * @param name {string} the file's page name
 * @return {string} the type; `application/octet-stream` for an unknown one
 */
export func typeOf(name as string) as string {
    def ext as string init extOf($name);
    if (maps.has(TYPES, $ext)) {
        return TYPES[$ext];
    }
    return "application/octet-stream";
}

/**
 * Whether a file of this type is served inline, else as a download.
 * @param contentType {string} the type
 * @return {bool} true for inline
 */
export func inline(contentType as string) as bool {
    return lists.contains(INLINE, $contentType);
}

/**
 * Whether a type is an image a page can embed with `![...](...)`.
 * @param contentType {string} the type
 * @return {bool} true for one
 */
export func isImage(contentType as string) as bool {
    return strings.startsWith($contentType, "image/") and $contentType != "image/svg+xml";
}

/**
 * A file checked and made ready to store.
 * @field contentType {string} its type
 * @field data {bytes} its bytes (an image's re-encoded, without metadata)
 * @field width {int} an image's width, 0 for another file
 * @field height {int} an image's height, 0 for another file
 */
export def struct Checked {
    contentType as string,
    data as bytes,
    width as int,
    height as int
};

/**
 * Check an upload: its size, and for an image extension that it is that
 * image; a JPEG or PNG loses its metadata.
 * @param name {string} the file's page name, which gives its type
 * @param data {bytes} the upload
 * @param maxBytes {int} the largest file taken
 * @param strip {bool} whether to drop a JPEG's or PNG's metadata
 * @return {Checked} the file to store
 * @throws {Error} kind "value" for an empty, too large or mismatched file,
 *     a name with no extension
 */
export func check(name as string, data as bytes, maxBytes as int, strip as bool) as Checked {
    def ext as string init extOf($name);
    if ($ext == "") {
        throw Error{
            kind: "value",
            message: $name + " has no extension: a file's name says its type (schema.png)"
        };
    }
    if (len($data) == 0) {
        throw Error{kind: "value", message: "the file is empty"};
    }
    if (len($data) > $maxBytes) {
        throw Error{
            kind: "value",
            message: "the file is {len($data)} bytes, over the {$maxBytes} allowed (files.max_mb)"
        };
    }
    def out as Checked init Checked{contentType: typeOf($name), data: $data, width: 0, height: 0};
    if (not maps.has(CHECKED, $ext)) {
        return $out;
    }
    def info as images.Info;
    try {
        $info = images.info($data);
    } catch (e) {
        if ($e.kind == "limit") {
            throw $e;
        }
        throw Error{kind: "value", message: "the file is no " + CHECKED[$ext] + " image"};
    }
    if ($info.format != CHECKED[$ext]) {
        throw Error{
            kind: "value",
            message: "the file is a " + $info.format + " image, but its name says " + CHECKED[$ext]
        };
    }
    $out.width = $info.width;
    $out.height = $info.height;
    if ($strip and ($info.format == "jpeg" or $info.format == "png")) {
        # Decoded and encoded again: the pixels stay, EXIF and the rest go.
        def img as images.Image init images.decode($data);
        if ($info.format == "jpeg") {
            $out.data = images.encode("jpeg", $img, images.EncodeOptions{quality: 92});
        } else {
            $out.data = images.encode("png", $img);
        }
    }
    return $out;
}
