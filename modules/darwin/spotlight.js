// --- [BINDINGS] ------------------------------------------------------------------------
ObjC.import("Foundation");
ObjC.import("CoreServices");
ObjC.bindFunction("_MDSetExclusion", ["int", ["id", "int"]]);
ObjC.bindFunction("mkdir", ["int", ["string", "unsigned short"]]);
ObjC.bindFunction("rmdir", ["int", ["string"]]);

const read = (file) => ObjC.unwrap($.NSString.stringWithContentsOfFileEncodingError(file, $.NSUTF8StringEncoding, null));
const write = (file, rows) => $(JSON.stringify(rows)).writeToFileAtomicallyEncodingError(file, true, $.NSUTF8StringEncoding, null);

// --- [OPERATIONS] ----------------------------------------------------------------------
function exclusion(path, excluded) {
    const missing = [];
    if (!excluded) {
        for (
            let parent = path;
            !$.NSFileManager.defaultManager.fileExistsAtPath(parent);
            parent = ObjC.unwrap($(parent).stringByDeletingLastPathComponent)
        ) {
            missing.unshift(parent);
        }
    }
    const created = missing.filter((directory) => $.mkdir(directory, 0o700) === 0);
    const status = created.length === missing.length ? $._MDSetExclusion($(path), Number(excluded)) : "mkdir";
    created.reverse().forEach((directory) => $.rmdir(directory));
    return status;
}

// --- [ENTRY] ---------------------------------------------------------------------------
function run([input, state, prepared, configurationFile, volume]) {
    const paths = read(input)
        .split("\0")
        .filter(Boolean)
        .map((path) => path.replace(/\/+$/, ""));
    const queued = (path) => Number($(volume + path).lengthOfBytesUsingEncoding($.NSUTF8StringEncoding)) + 1;
    const queueable = (path) => queued(path) <= 0x400 && (queued(path) & 0x80) === 0;
    const settable = new Set(paths.filter(queueable));
    const covered = (path) => {
        for (let index = path.lastIndexOf("/"); index > 0; index = path.lastIndexOf("/", index - 1)) {
            if (settable.has(path.slice(0, index))) return true;
        }
        return false;
    };
    const desired = [...settable].filter((path) => !covered(path));
    const previous = new Set($.NSFileManager.defaultManager.fileExistsAtPath(state) ? JSON.parse(read(state)) : []);
    const configuration = $.NSPropertyListSerialization.propertyListWithDataOptionsFormatError(
        $.NSData.dataWithContentsOfFile(configurationFile),
        0,
        null,
        null,
    );
    if (configuration.isNil()) throw new Error("Cannot read Spotlight volume configuration " + configurationFile);
    const rows = configuration.objectForKey("Exclusions");
    const current = new Set(rows.isNil() ? [] : ObjC.deepUnwrap(rows).map((row) => row.normalize()));
    const stored = (path) => current.has(path.normalize());
    const owned = new Set(desired.filter((path) => previous.has(path) || !stored(path)));
    const managed = new Set([...owned, ...previous]);
    const changes = [...managed].filter((path) => queueable(path) && owned.has(path) !== stored(path));
    if (!write(state, [...managed])) throw new Error("Cannot write pending Spotlight exclusions to " + state);
    const failed = new Map(changes.map((path) => [path, exclusion(path, owned.has(path))]).filter(([, status]) => status !== 0));
    const committed = [...managed].filter((path) => owned.has(path) !== failed.has(path));
    if (!write(prepared, committed)) throw new Error("Cannot write Spotlight exclusions to " + prepared);
    if (failed.size > 0) return [...failed].map(([path, status]) => "spotlight-exclusions failed: " + path + " | " + status).join("\n");
}
