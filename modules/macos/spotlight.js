ObjC.import("Foundation");

// --- [SERVICES] ------------------------------------------------------------------------

ObjC.bindFunction("_MDSetExclusion", ["int", ["id", "int"]]);

const fm = $.NSFileManager.defaultManager;

// --- [OPERATIONS] ----------------------------------------------------------------------

const fail = (message) => {
    throw new Error(`spotlight-exclusions: ${message}`);
};

const ancestors = (path) => [...path.matchAll(/\//g)].slice(1).map(({ index }) => path.slice(0, index));

const attributes = (path) => ObjC.deepUnwrap(fm.attributesOfItemAtPathError(path, null));

const indexPaths = (paths) => new Map(paths.filter((path) => path !== "").map((path) => [path.normalize(), path]));

const serialize = (paths) => JSON.stringify([...paths].sort());

// Ancestors sort first, so a covered path never needs a filesystem query; O(N) single pass without cloning Map/Array per entry
const selectExclusions = (entries, isManual, isVolumeDirectory, isExcludable) => {
    const desired = new Map();
    const unsupported = [];
    [...entries]
        .sort(([a], [b]) => a.length - b.length)
        .forEach(([key, path]) =>
            isManual(key) || ancestors(key).some((parent) => desired.has(parent) || isManual(parent)) || !isVolumeDirectory(path)
                ? undefined
                : isExcludable(path)
                  ? desired.set(key, path)
                  : unsupported.push([key, path]),
        );
    return { desired, unsupported };
};

// --- [COMPOSITION] ---------------------------------------------------------------------

globalThis.run = ([policyFile, scratch, scan]) => {
    const error = Ref();
    const raise = (operation) => fail(`${operation}: ${error[0] ? ObjC.unwrap(error[0].localizedDescription) : "unknown error"}`);
    const readText = (file) =>
        ObjC.unwrap($.NSString.stringWithContentsOfFileEncodingError(file, $.NSUTF8StringEncoding, error)) ?? raise(`read ${file}`);
    const readPlist = (file) =>
        ObjC.deepUnwrap($.NSDictionary.dictionaryWithContentsOfURLError($.NSURL.fileURLWithPath(file), error)) ?? raise(`read ${file}`);
    const { volume, stateFile, paths } = readPlist(policyFile);
    const device = attributes(volume)?.NSFileSystemNumber ?? fail("Data volume unavailable");
    const isVolumeDirectory = (path) => {
        const stat = attributes(path);
        return (
            stat?.NSFileType === "NSFileTypeDirectory" &&
            stat.NSFileSystemNumber === device &&
            ObjC.unwrap($.NSURL.fileURLWithPath(path).URLByResolvingSymlinksInPath.path).normalize() === path.normalize()
        );
    };
    // mds frames the volume-relative client path with the Data mount prefix
    const excludable = (path) => {
        const size = Number($(volume + path).lengthOfBytesUsingEncoding($.NSUTF8StringEncoding)) + 1;
        return size <= 0x400 && (size & 0x80) === 0;
    };
    // mds refuses to release a missing path, so a vanished directory stands again for its release and leaves with its created parents
    const releaseVanished = (path) => {
        const created = [...ancestors(path), path].find((entry) => !fm.fileExistsAtPath(entry));
        return isVolumeDirectory(created.slice(0, created.lastIndexOf("/"))) &&
            fm.createDirectoryAtPathWithIntermediateDirectoriesAttributesError(path, true, $.NSDictionary.dictionary, error)
            ? ((status) => (fm.removeItemAtPathError(created, error) ? status : raise(`remove ${created}`)))($._MDSetExclusion($(path), false))
            : null;
    };
    const persist = (managed, previous) => {
        const serialized = serialize(managed.values());
        return serialized === previous || $(serialized).writeToFileAtomicallyEncodingError(stateFile, true, $.NSUTF8StringEncoding, error)
            ? serialized
            : raise(`write ${stateFile}`);
    };

    const stored = indexPaths(readPlist(`${scratch}/volume.plist`).Exclusions ?? []);
    const recorded = indexPaths(fm.fileExistsAtPath(stateFile) ? JSON.parse(readText(stateFile)) : []);
    const manual = (key) => stored.has(key) && !recorded.has(key);
    const staticPaths = indexPaths(paths);
    const dynamicPaths = indexPaths(scan === "complete" ? readText(`${scratch}/dynamic`).split("\0") : []);

    // Ancestors sort first, so a covered path never needs a filesystem query
    const { desired, unsupported } = selectExclusions(new Map([...dynamicPaths, ...staticPaths]), manual, isVolumeDirectory, excludable);
    const skipped = unsupported.filter(([key]) => !staticPaths.has(key)).length;
    const notices = skipped > 0 ? [`skipped ${skipped} dynamic path(s) hitting the mds length limit`] : [];

    // Pending ownership is journaled before mds runs, so an interrupted add stays recoverable
    const journaled = persist(new Map([...recorded, ...desired]), serialize(recorded.values()));
    // Transient dynamic build dirs vanishing mid-scan (ENOENT / path changed) skip cleanly instead of blocking stale releases
    const addOutcomes = [...desired]
        .filter(([key]) => !stored.has(key))
        .map(([key, path]) => {
            if (!isVolumeDirectory(path)) return { key, path, status: "path changed", transient: !staticPaths.has(key) };
            const status = $._MDSetExclusion($(path), true);
            return { key, path, status, transient: status !== 0 && !staticPaths.has(key) && !fm.fileExistsAtPath(path) };
        })
        .filter(({ status }) => status !== 0);
    const failedAdds = new Set(addOutcomes.filter(({ key }) => !recorded.has(key)).map(({ key }) => key));
    const addErrors = [
        ...unsupported.filter(([key]) => staticPaths.has(key)).map(([, path]) => ({ path, status: "length" })),
        ...addOutcomes.filter(({ transient }) => !transient),
    ];

    // Replacements land before their former ancestors or descendants leave
    const released = (addErrors.length === 0 && scan === "complete" ? [...recorded.keys()].filter((key) => !desired.has(key)) : []).map((key) => {
        const path = stored.get(key);
        return path === undefined
            ? { key, status: 0 }
            : !excludable(path) || (fm.fileExistsAtPath(path) && !isVolumeDirectory(path))
              ? { key, status: null }
              : { key, path, status: isVolumeDirectory(path) ? $._MDSetExclusion($(path), false) : releaseVanished(path) };
    });
    const releasedKeys = new Set(released.filter(({ status }) => status === 0).map(({ key }) => key));
    const errors = [...addErrors, ...released.filter(({ status }) => status !== 0 && status !== null)];

    persist(new Map([...recorded, ...desired].filter(([key]) => !failedAdds.has(key) && !releasedKeys.has(key))), journaled);
    return errors.length > 0
        ? fail([...notices, ...errors.map(({ path, status }) => `failed: ${path} | ${status}`)].join("\n"))
        : notices.map((notice) => `spotlight-exclusions: ${notice}`)[0];
};
