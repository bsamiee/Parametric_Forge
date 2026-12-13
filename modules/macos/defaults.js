ObjC.import("Foundation");

// --- [SERVICES] ------------------------------------------------------------------------

ObjC.bindFunction("CFPreferencesCopyMultiple", ["id", ["id", "id", "id", "id"]]);
ObjC.bindFunction("CFPreferencesSetMultiple", ["void", ["id", "id", "id", "id", "id"]]);
ObjC.bindFunction("CFPreferencesSynchronize", ["bool", ["id", "id", "id"]]);
ObjC.bindFunction("exit", ["void", ["int"]]);

// --- [CONSTANTS] -----------------------------------------------------------------------

const kUser = $("kCFPreferencesCurrentUser");
const kAnyHost = $("kCFPreferencesAnyHost");
const kCurrentHost = $("kCFPreferencesCurrentHost");
const kAnyApp = $("kCFPreferencesAnyApplication");

// --- [OPERATIONS] ----------------------------------------------------------------------

const tilePath = (data) => {
    const raw = data?.["file-data"]?._CFURLString ?? "";
    const path = raw.startsWith("file://") ? ObjC.unwrap($.NSURL.URLWithString(raw).path) : raw;
    return (path ?? raw).replace(/\/$/, "");
};

const tilesEqual = (actual, desired) => {
    const actualData = actual["tile-data"];
    const desiredData = desired["tile-data"];
    return (
        // Home Manager's app shorthand leaves the tile type for the Dock to populate.
        (desired["tile-type"] === undefined || actual["tile-type"] === desired["tile-type"]) &&
        tilePath(actualData) === tilePath(desiredData) &&
        ["arrangement", "displayas", "showas"].every((key) => desiredData?.[key] === undefined || actualData?.[key] === desiredData[key])
    );
};

const dockEqual = (actual, desired) => {
    const a = actual && !actual.isNil() ? ObjC.deepUnwrap(actual) : null;
    const d = ObjC.deepUnwrap(desired);
    return Array.isArray(a) && Array.isArray(d) && a.length === d.length && a.every((t, i) => tilesEqual(t, d[i]));
};

const valuesEqual = (domain, key, actual, desired) => {
    if (!actual || actual.isNil()) return false;
    if (domain === "com.apple.dock" && (key === "persistent-apps" || key === "persistent-others")) return dockEqual(actual, desired);
    return Boolean(actual.isEqual(desired));
};

const write = (handle, text) => handle.writeData($(text).dataUsingEncoding($.NSUTF8StringEncoding));

const reconcileDomain = (domain, desired, host, dryRun, initial) => {
    const app = domain === "NSGlobalDomain" ? kAnyApp : $(domain);
    const actual = $.CFPreferencesCopyMultiple(desired.allKeys, app, kUser, host);
    const drifted = ObjC.deepUnwrap(desired.allKeys).filter((key) => {
        const value = actual?.objectForKey(key);
        return initial ? !value || value.isNil() : !valuesEqual(domain, key, value, desired.objectForKey(key));
    });
    if (drifted.length === 0) return {};
    if (dryRun) {
        write($.NSFileHandle.fileHandleWithStandardError, drifted.map((key) => `update ${domain} ${key}\n`).join(""));
        return {};
    }
    const values = $.NSMutableDictionary.alloc.initWithCapacity(drifted.length);
    drifted.forEach((key) => values.setObjectForKey(desired.objectForKey(key), key));
    $.CFPreferencesSetMultiple(values, $.NSArray.array, app, kUser, host);
    return $.CFPreferencesSynchronize(app, kUser, host)
        ? { changed: [domain, ...drifted.map((key) => `${domain}:${key}`)] }
        : { error: `defaults: failed to synchronize ${domain} (${ObjC.unwrap(host)})` };
};

// --- [COMPOSITION] ---------------------------------------------------------------------

function run([manifestPath, dryRunFlag, initialFlag]) {
    const dryRun = dryRunFlag === "1";
    const manifest = $.NSDictionary.dictionaryWithContentsOfFile(manifestPath);
    if (!manifest || manifest.isNil()) throw new Error(`defaults: unreadable plist ${manifestPath}`);
    const scopes = [["allHosts", kAnyHost], ["currentHost", kCurrentHost], ...(initialFlag === "1" ? [["initialApps", kAnyHost, true]] : [])];
    const results = scopes.flatMap(([scope, host, initial]) => {
        const entries = manifest.objectForKey(scope);
        return ObjC.deepUnwrap(entries.allKeys).map((domain) => reconcileDomain(domain, entries.objectForKey(domain), host, dryRun, initial));
    });
    const changed = new Set(results.flatMap((result) => result.changed ?? []));
    const readers = Object.entries(ObjC.deepUnwrap(manifest.objectForKey("readers")))
        .filter(([, triggers]) => triggers.some((trigger) => changed.has(trigger)))
        .map(([process]) => process)
        .join("\n");
    const errors = results.flatMap((result) => (result.error ? [result.error] : []));
    if (errors.length === 0) return readers;
    write($.NSFileHandle.fileHandleWithStandardOutput, readers);
    write($.NSFileHandle.fileHandleWithStandardError, `${errors.join("\n")}\n`);
    $.exit(1);
}
