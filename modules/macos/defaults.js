ObjC.import("Foundation");

// --- [SERVICES] ------------------------------------------------------------------------

ObjC.bindFunction("CFPreferencesCopyValue", ["id", ["id", "id", "id", "id"]]);
ObjC.bindFunction("CFPreferencesSetValue", ["void", ["id", "id", "id", "id", "id"]]);
ObjC.bindFunction("CFPreferencesSynchronize", ["bool", ["id", "id", "id"]]);

// --- [CONSTANTS] -----------------------------------------------------------------------

const kUser = $("kCFPreferencesCurrentUser");
const kAnyHost = $("kCFPreferencesAnyHost");
const kCurrentHost = $("kCFPreferencesCurrentHost");
const kAnyApp = $("kCFPreferencesAnyApplication");
const home = ObjC.unwrap($.NSHomeDirectory());
const fm = $.NSFileManager.defaultManager;

// --- [OPERATIONS] ----------------------------------------------------------------------

const raise = (error) => {
    throw new Error(ObjC.unwrap(error.localizedDescription));
};

const resolveDomain = (domain) => {
    if (domain === "NSGlobalDomain") return { app: kAnyApp, isContainer: false };
    if (domain.startsWith("/")) return { app: $(domain), isContainer: false };
    const containerDomain = `${home}/Library/Containers/${domain}/Data/Library/Preferences/${domain}`;
    return fm.fileExistsAtPath(`${containerDomain}.plist`) ? { app: $(containerDomain), isContainer: true } : { app: $(domain), isContainer: false };
};

const normalizeTile = (tile) => {
    const type = tile["tile-type"];
    if (type === "spacer-tile" || type === "small-spacer-tile") return type;
    const raw = tile["tile-data"]?.["file-data"]?.["_CFURLString"] ?? "";
    const path = decodeURIComponent(raw.replace(/^file:\/\//, "").replace(/\/$/, ""));
    return `${type === "directory-tile" ? "dir" : "file"}:${path}`;
};

const dockEqual = (actual, desired) => {
    const a = actual && !actual.isNil() ? ObjC.deepUnwrap(actual) : null;
    const d = ObjC.deepUnwrap(desired);
    return Array.isArray(a) && Array.isArray(d) && a.length === d.length && a.every((t, i) => normalizeTile(t) === normalizeTile(d[i]));
};

const valuesEqual = (domain, key, actual, desired) => {
    if (!actual || actual.isNil()) return false;
    if (domain === "com.apple.dock" && (key === "persistent-apps" || key === "persistent-others")) return dockEqual(actual, desired);
    return Boolean(actual.isEqual(desired));
};

const serializePlistB64 = (value) => {
    const err = $();
    const data = $.NSPropertyListSerialization.dataWithPropertyListFormatOptionsError(value, $.NSPropertyListXMLFormat_v1_0, 0, err);
    if (!data || data.isNil())
        err && !err.isNil()
            ? raise(err)
            : (() => {
                  throw new Error("defaults: failed to serialize plist fragment");
              })();
    return ObjC.unwrap(data.base64EncodedStringWithOptions(0));
};

const reconcileDomain = (domain, plistPath, host, scopeFlag, dryRun) => {
    const { app, isContainer } = resolveDomain(domain);
    const desiredDict = $.NSDictionary.dictionaryWithContentsOfFile(plistPath);
    if (!desiredDict || desiredDict.isNil()) throw new Error(`defaults: unreadable plist ${plistPath}`);
    const drifted = ObjC.deepUnwrap(desiredDict.allKeys)
        .map((key) => {
            const nsKey = $(key);
            return [key, nsKey, desiredDict.objectForKey(nsKey)];
        })
        .filter(([key, nsKey, desired]) => !valuesEqual(domain, key, $.CFPreferencesCopyValue(nsKey, app, kUser, host), desired));
    if (drifted.length === 0) return { changed: [], actions: [] };
    if (dryRun) {
        drifted.forEach(([key]) =>
            $.NSFileHandle.fileHandleWithStandardError.writeData($(`update ${domain} ${key}\n`).dataUsingEncoding($.NSUTF8StringEncoding)),
        );
        return { changed: [], actions: [] };
    }
    const actions = isContainer
        ? drifted.map(([key, , desired]) => `write\t${scopeFlag}\t${domain}\t${key}\t${serializePlistB64(desired)}`)
        : (drifted.forEach(([, nsKey, desired]) => $.CFPreferencesSetValue(nsKey, desired, app, kUser, host)),
          $.CFPreferencesSynchronize(app, kUser, host),
          []);
    return { changed: drifted.map(([key]) => [domain, key]), actions };
};

// --- [COMPOSITION] ---------------------------------------------------------------------

function run([manifestPath, dryRunFlag]) {
    const dryRun = dryRunFlag === "1";
    const error = $();
    const raw = ObjC.unwrap($.NSString.stringWithContentsOfFileEncodingError(manifestPath, $.NSUTF8StringEncoding, error)) ?? raise(error);
    const manifest = JSON.parse(raw);
    const results = [
        [manifest.allHosts, kAnyHost, "all"],
        [manifest.currentHost, kCurrentHost, "-currentHost"],
    ].flatMap(([entries, host, scopeFlag]) =>
        Object.entries(entries).map(([domain, plistPath]) => reconcileDomain(domain, plistPath, host, scopeFlag, dryRun)),
    );
    if (dryRun) return "";

    const changedPairs = results.flatMap((r) => r.changed);
    const changedKeys = new Set(changedPairs.map(([domain, key]) => `${domain}:${key}`));
    const changedDomains = new Set(changedPairs.map(([domain]) => domain));
    const restarts = Object.entries(manifest.readers)
        .filter(([, triggers]) => triggers.some((t) => (t.includes(":") ? changedKeys.has(t) : changedDomains.has(t))))
        .map(([proc]) => `restart\t${proc}`);

    return [...results.flatMap((r) => r.actions), ...restarts].join("\n");
}
