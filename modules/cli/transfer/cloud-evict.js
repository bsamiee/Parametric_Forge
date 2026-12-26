#!/usr/bin/osascript -l JavaScript
ObjC.import('stdlib');

// --- [ENTRY_POINTS] --------------------------------------------------------------------

globalThis.run = (paths) => {
    const finish = (messages, status = Number(messages.length > 0)) => {
        messages.forEach((message) => console.log(`cloud-evict: ${message}`));
        $.exit(status);
    };
    paths[0] ?? finish(['usage: cloud-evict <iCloud path> [path...]'], 2);
    const files = $.NSFileManager.defaultManager;
    const operations = [
        [(url, error) => url.checkResourceIsReachableAndReturnError(error), (error) => error.localizedDescription?.js ?? 'unreachable'],
        [(url) => files.isUbiquitousItemAtURL(url), () => "use the provider's Remove Download or Free Up Space action in Finder"],
        [(url, error) => files.evictUbiquitousItemAtURLError(url, error), (error) => error.localizedDescription?.js ?? 'eviction failed'],
    ];
    const outcomes = paths.map((path) => {
        const url = $.NSURL.fileURLWithPath($(path).stringByExpandingTildeInPath).URLByResolvingSymlinksInPath;
        const error = $();
        const failure = operations.find(([perform]) => !perform(url, error));
        return { path, message: failure?.[1](error) };
    });
    finish(outcomes.filter(({ message }) => message != null).map(({ path, message }) => `${path}: ${message}`));
};
