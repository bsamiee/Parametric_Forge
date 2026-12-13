ObjC.import("Foundation");

// --- [SERVICES] ------------------------------------------------------------------------

ObjC.bindFunction("_MDSetExclusion", ["int", ["id", "int"]]);

const fm = $.NSFileManager.defaultManager;

// --- [OPERATIONS] ----------------------------------------------------------------------

const ancestors = (path) => [...path.matchAll(/\//g)].slice(1).map(({ index }) => path.slice(0, index));

const raise = (operation, error) => {
    const description = error[0] && ObjC.unwrap(error[0].localizedDescription);
    throw new Error(`spotlight-exclusions: ${operation}${description ? `: ${description}` : ""}`);
};

const attributes = (path) => ObjC.deepUnwrap(fm.attributesOfItemAtPathError(path, null));

const indexPaths = (paths) => new Map(paths.filter((path) => path !== "").map((path) => [path.normalize(), path]));

const isVolumeDirectory = (path, device) => {
    const stat = attributes(path);
    if (stat?.NSFileType !== "NSFileTypeDirectory" || stat.NSFileSystemNumber !== device) return false;
    const resolved = ObjC.unwrap($.NSURL.fileURLWithPath(path).URLByResolvingSymlinksInPath.path);
    return resolved.normalize() === path.normalize();
};

// --- [COMPOSITION] ---------------------------------------------------------------------

function run([policyFile, scratch, scan]) {
    const error = Ref();
    const readText = (file) =>
        ObjC.unwrap($.NSString.stringWithContentsOfFileEncodingError(file, $.NSUTF8StringEncoding, error)) ?? raise(`read ${file}`, error);
    const readPlist = (file) =>
        ObjC.deepUnwrap($.NSDictionary.dictionaryWithContentsOfURLError($.NSURL.fileURLWithPath(file), error)) ?? raise(`read ${file}`, error);
    const { volume, stateFile, paths } = readPlist(policyFile);
    const device = attributes(volume)?.NSFileSystemNumber;
    if (device === undefined) throw new Error("spotlight-exclusions: Data volume unavailable");

    const stored = indexPaths(readPlist(`${scratch}/volume.plist`).Exclusions ?? []);
    const recorded = indexPaths(fm.fileExistsAtPath(stateFile) ? JSON.parse(readText(stateFile)) : []);
    let lastState = JSON.stringify([...recorded.values()].sort());
    const writeState = (paths) => {
        const serialized = JSON.stringify([...paths].sort());
        if (serialized === lastState) return;
        if (!$(serialized).writeToFileAtomicallyEncodingError(stateFile, true, $.NSUTF8StringEncoding, error)) raise(`write ${stateFile}`, error);
        lastState = serialized;
    };

    const excludable = (path) => {
        // mds frames the volume-relative client path with the Data mount prefix.
        const size = Number($(volume + path).lengthOfBytesUsingEncoding($.NSUTF8StringEncoding)) + 1;
        return size <= 0x400 && (size & 0x80) === 0;
    };
    const staticPaths = indexPaths(paths);
    const dynamicPaths = indexPaths(scan === "complete" ? readText(`${scratch}/dynamic`).split("\0") : []);
    const manual = (key) => stored.has(key) && !recorded.has(key);
    const desired = new Map();
    const unsupported = [];
    // Resolve ancestors first so covered paths never need filesystem queries.
    const candidates = [...new Map([...dynamicPaths, ...staticPaths])].sort(([a], [b]) => a.length - b.length);
    for (const [key, path] of candidates) {
        if (manual(key) || ancestors(key).some((parent) => desired.has(parent) || manual(parent)) || !isVolumeDirectory(path, device)) continue;
        if (excludable(path)) desired.set(key, path);
        else unsupported.push([key, path]);
    }
    const unsupportedDynamic = unsupported.filter(([key]) => !staticPaths.has(key)).length;
    if (unsupportedDynamic) console.log(`spotlight-exclusions: skipped ${unsupportedDynamic} dynamic path(s) hitting the mds length limit`);

    // Journal pending ownership before calling mds, so an interrupted add remains recoverable.
    const managed = new Map([...recorded, ...desired]);
    writeState(managed.values());
    const errors = unsupported.filter(([key]) => staticPaths.has(key)).map(([, path]) => [path, "length"]);
    for (const [key, path] of desired) {
        if (stored.has(key)) continue;
        const status = isVolumeDirectory(path, device) ? $._MDSetExclusion($(path), true) : "path changed";
        if (status === 0) continue;
        if (!recorded.has(key)) managed.delete(key);
        errors.push([path, status]);
    }

    // Add replacements before removing their former ancestors or descendants.
    if (errors.length === 0 && scan === "complete") {
        for (const key of recorded.keys()) {
            if (desired.has(key)) continue;
            const current = stored.get(key);
            if (current === undefined) {
                managed.delete(key);
                continue;
            }
            if (!excludable(current) || !isVolumeDirectory(current, device)) continue;
            const status = $._MDSetExclusion($(current), false);
            if (status === 0) managed.delete(key);
            else errors.push([current, status]);
        }
    }
    writeState(managed.values());
    if (errors.length) throw new Error(errors.map(([path, status]) => `spotlight-exclusions failed: ${path} | ${status}`).join("\n"));
}
