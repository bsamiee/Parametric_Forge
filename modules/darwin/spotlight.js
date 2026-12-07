ObjC.import("Foundation");
ObjC.bindFunction("_MDSetExclusion", ["int", ["id", "int"]]);
ObjC.bindFunction("mkdir", ["int", ["string", "unsigned short"]]);
ObjC.bindFunction("rmdir", ["int", ["string"]]);

// --- [OPERATIONS] ----------------------------------------------------------------------

const ancestors = (path) => [...path.matchAll(/\//g)].slice(1).map(({ index }) => path.slice(0, index));

const raise = (error) => {
    throw new Error(ObjC.unwrap(error.localizedDescription));
};

const setExclusion = (path, excluded) => {
    const missing = excluded ? [] : [...ancestors(path), path].filter((directory) => !$.NSFileManager.defaultManager.fileExistsAtPath(directory));
    const created = missing.filter((directory) => $.mkdir(directory, 0o700) === 0);
    const status = created.length === missing.length ? $._MDSetExclusion($(path), excluded) : "mkdir";
    created.toReversed().forEach((directory) => $.rmdir(directory));
    return status;
};

// --- [COMPOSITION] ---------------------------------------------------------------------

function run([desiredFile, volume, stateFile]) {
    const error = $();
    const readText = (file) => ObjC.unwrap($.NSString.stringWithContentsOfFileEncodingError(file, $.NSUTF8StringEncoding, error)) ?? raise(error);
    const writeState = (paths) =>
        $(JSON.stringify(paths)).writeToFileAtomicallyEncodingError(stateFile, true, $.NSUTF8StringEncoding, error) || raise(error);
    const excludable = (path) => {
        const volumePathSize = Number($(volume + path).lengthOfBytesUsingEncoding($.NSUTF8StringEncoding)) + 1;
        return path !== "" && volumePathSize <= 0x400 && (volumePathSize & 0x80) === 0;
    };
    const requested = new Set(readText(desiredFile).split("\0").filter(excludable));
    const desired = [...requested].filter((path) => !ancestors(path).some((ancestor) => requested.has(ancestor)));
    const recorded = new Set($.NSFileManager.defaultManager.fileExistsAtPath(stateFile) ? JSON.parse(readText(stateFile)).filter(excludable) : []);
    const configurationFile = $.NSURL.fileURLWithPath(`${volume}/.Spotlight-V100/VolumeConfiguration.plist`);
    const configuration = ObjC.deepUnwrap($.NSDictionary.dictionaryWithContentsOfURLError(configurationFile, error)) ?? raise(error);
    const stored = new Set((configuration.Exclusions ?? []).map((path) => path.normalize()));
    const isStored = (path) => stored.has(path.normalize());
    const owned = new Set(desired.filter((path) => recorded.has(path) || !isStored(path)));
    const managed = [...new Set([...owned, ...recorded])];
    writeState(managed);
    const failures = new Map(
        managed
            .filter((path) => owned.has(path) !== isStored(path))
            .map((path) => [path, setExclusion(path, owned.has(path))])
            .filter(([, status]) => status !== 0),
    );
    writeState(managed.filter((path) => owned.has(path) !== failures.has(path)));
    if (failures.size > 0) return [...failures].map(([path, status]) => `spotlight-exclusions failed: ${path} | ${status}`).join("\n");
}
