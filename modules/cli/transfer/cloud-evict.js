#!/usr/bin/osascript -l JavaScript
ObjC.import("Foundation");
ObjC.import("stdlib");

// --- [OPERATIONS] ----------------------------------------------------------------------

const fm = $.NSFileManager.defaultManager;

const report = (text) => $.NSFileHandle.fileHandleWithStandardError.writeData($(`cloud-evict: ${text}\n`).dataUsingEncoding($.NSUTF8StringEncoding));

const evict = (raw) => {
    const url = $.NSURL.fileURLWithPath($(raw).stringByExpandingTildeInPath.js).URLByResolvingSymlinksInPath;
    const error = $();
    const message = !url.checkResourceIsReachableAndReturnError(error)
        ? error.localizedDescription.js
        : !fm.isUbiquitousItemAtURL(url)
          ? "use the provider's Remove Download or Free Up Space action in Finder"
          : !fm.evictUbiquitousItemAtURLError(url, error) && (error.localizedDescription ? error.localizedDescription.js : "eviction failed");
    return message && `${raw}: ${message}`;
};

// --- [COMPOSITION] ---------------------------------------------------------------------

globalThis.run = (argv) => {
    const failed = argv.length === 0 ? ["usage: cloud-evict <iCloud path> [path...]"] : argv.map((raw) => evict(raw)).filter(Boolean);
    failed.forEach((text) => report(text));
    $.exit(argv.length === 0 ? 2 : Number(failed.length > 0));
};
