ObjC.import("Foundation");

// --- [SERVICES] ------------------------------------------------------------------------

ObjC.bindFunction("_MDSetExclusion", ["int", ["id", "int"]]);
ObjC.bindFunction("mkdir", ["int", ["string", "unsigned short"]]);
ObjC.bindFunction("rmdir", ["int", ["string"]]);

const home = ObjC.unwrap($.NSHomeDirectory());
const fm = $.NSFileManager.defaultManager;

// --- [OPERATIONS] ----------------------------------------------------------------------

const ancestors = (path) => [...path.matchAll(/\//g)].slice(1).map(({ index }) => path.slice(0, index));

const raise = (error) => {
    throw new Error(ObjC.unwrap(error.localizedDescription));
};

const setExclusion = (path, excluded) => {
    const missing = excluded ? [] : [...ancestors(path), path].filter((directory) => !fm.fileExistsAtPath(directory));
    const created = missing.filter((directory) => $.mkdir(directory, 0o700) === 0);
    const status = created.length === missing.length ? $._MDSetExclusion($(path), excluded) : "mkdir";
    created.toReversed().forEach((directory) => $.rmdir(directory));
    return status;
};

// --- [COMPOSITION] ---------------------------------------------------------------------

function run([staticFile, dynamicFile, volume, stateFile, configurationPath]) {
    const error = $();
    const readText = (file) =>
        file === "/dev/null" || file === ""
            ? ""
            : (ObjC.unwrap($.NSString.stringWithContentsOfFileEncodingError(file, $.NSUTF8StringEncoding, error)) ?? raise(error));
    const writeState = (paths) =>
        $(JSON.stringify(paths)).writeToFileAtomicallyEncodingError(stateFile, true, $.NSUTF8StringEncoding, error) || raise(error);
    const excludable = ([, path]) => {
        const volumePathSize = Number($(volume + path).lengthOfBytesUsingEncoding($.NSUTF8StringEncoding)) + 1;
        return volumePathSize <= 0x400 && (volumePathSize & 0x80) === 0;
    };
    const canonicalPaths = (paths) => paths.filter((path) => path !== "").map((path) => [path.normalize(), path]);
    const staticListed = new Map(canonicalPaths(readText(staticFile).split("\0")));
    const dynamicListed = new Map(canonicalPaths(readText(dynamicFile).split("\0")));
    const listed = new Map([...dynamicListed, ...staticListed]);
    const requested = new Map([...listed].filter(excludable));
    const covered = (key) => ancestors(key).some((ancestor) => requested.has(ancestor));
    const desired = new Map([...requested].filter(([key]) => !covered(key)));
    const unsupportedStatic = [...staticListed].filter(([key]) => !requested.has(key) && !covered(key));
    const unsupportedDynamic = [...dynamicListed].filter(([key]) => !requested.has(key) && !covered(key) && !staticListed.has(key));
    if (unsupportedDynamic.length > 0) {
        console.log(`spotlight-exclusions: skipped ${unsupportedDynamic.length} dynamic path(s) hitting MIG length limit`);
    }
    const recorded = new Map(canonicalPaths(fm.fileExistsAtPath(stateFile) ? JSON.parse(readText(stateFile)) : []).filter(excludable));
    const configurationFile = $.NSURL.fileURLWithPath(configurationPath);
    const configuration = ObjC.deepUnwrap($.NSDictionary.dictionaryWithContentsOfURLError(configurationFile, error)) ?? raise(error);
    const stored = new Set((configuration.Exclusions ?? []).map((path) => path.normalize()));
    const owned = new Map([...desired].filter(([key]) => recorded.has(key) || !stored.has(key)));
    const managed = new Map([...recorded, ...owned]);
    writeState([...managed.values()]);
    const failures = new Map(
        [...managed]
            .filter(([key]) => owned.has(key) !== stored.has(key))
            .map(([key, path]) => [key, setExclusion(path, owned.has(key))])
            .filter(([, status]) => status !== 0),
    );
    writeState([...managed].filter(([key]) => owned.has(key) !== failures.has(key)).map(([, path]) => path));
    const errors = [...failures].map(([key, status]) => [managed.get(key), status]).concat(unsupportedStatic.map(([, path]) => [path, "length"]));
    if (errors.length > 0) throw new Error(errors.map(([path, status]) => `spotlight-exclusions failed: ${path} | ${status}`).join("\n"));
}
