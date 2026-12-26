#!/usr/bin/osascript -l JavaScript
ObjC.import('Foundation');
ObjC.import('stdlib');

// --- [ENTRY_POINTS] --------------------------------------------------------------------

globalThis.run = ([first, ...rest]) => {
    const usage = () => {
        console.log('cloud-evict: usage: cloud-evict <iCloud path> [path...]');
        $.exit(2);
    };
    const files = $.NSFileManager.defaultManager;
    const failures = [first ?? usage(), ...rest]
        .map((path) => {
            const url = $.NSURL.fileURLWithPath($(path).stringByExpandingTildeInPath).URLByResolvingSymlinksInPath;
            const error = $();
            const cloud = url.checkResourceIsReachableAndReturnError(error) && files.isUbiquitousItemAtURL(url);
            const removed = cloud && files.evictUbiquitousItemAtURLError(url, error);
            const message = error.localizedDescription?.js || (cloud && 'eviction failed') || "use the provider's Remove Download or Free Up Space action in Finder";
            return { path, removed, message };
        })
        .filter(({ removed }) => !removed);
    failures.forEach(({ path, message }) => console.log(`cloud-evict: ${path}: ${message}`));
    $.exit(Number(failures.length > 0));
};
