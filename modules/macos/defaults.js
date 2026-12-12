ObjC.import("Foundation");

// --- [SERVICES] ------------------------------------------------------------------------

ObjC.bindFunction("CFPreferencesCopyValue", ["id", ["id", "id", "id", "id"]]);
ObjC.bindFunction("CFPreferencesSetValue", ["void", ["id", "id", "id", "id", "id"]]);
ObjC.bindFunction("CFPreferencesSynchronize", ["bool", ["id", "id", "id"]]);

// --- [OPERATIONS] ----------------------------------------------------------------------

const kUser = $("kCFPreferencesCurrentUser");
const kAnyHost = $("kCFPreferencesAnyHost");
const kCurrentHost = $("kCFPreferencesCurrentHost");
const kAnyApp = $("kCFPreferencesAnyApplication");
const home = ObjC.unwrap($.NSHomeDirectory());
const fm = $.NSFileManager.defaultManager;

const resolveDomain = (domain) => {
    if (domain === "NSGlobalDomain") return { app: kAnyApp, isContainer: false };
    if (domain.startsWith("/")) return { app: $(domain), isContainer: false };
    const containerDomain = `${home}/Library/Containers/${domain}/Data/Library/Preferences/${domain}`;
    if (fm.fileExistsAtPath(`${containerDomain}.plist`)) return { app: $(containerDomain), isContainer: true };
    return { app: $(domain), isContainer: false };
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
    if (!data || data.isNil()) throw new Error("defaults: failed to serialize plist fragment");
    return ObjC.unwrap(data.base64EncodedStringWithOptions(0));
};

// --- [COMPOSITION] ---------------------------------------------------------------------

function run([manifestPath, dryRunFlag]) {
    const dryRun = dryRunFlag === "1";
    const error = $();
    const manifest = JSON.parse(ObjC.unwrap($.NSString.stringWithContentsOfFileEncodingError(manifestPath, $.NSUTF8StringEncoding, error)));
    const changed = new Set();
    const actions = [];

    const applyScope = (entries, host, scopeFlag) =>
        Object.entries(entries).forEach(([domain, plistPath]) => {
            const { app, isContainer } = resolveDomain(domain);
            const desiredDict = $.NSDictionary.dictionaryWithContentsOfFile(plistPath);
            if (!desiredDict || desiredDict.isNil()) throw new Error(`defaults: unreadable plist ${plistPath}`);
            const keys = ObjC.deepUnwrap(desiredDict.allKeys);
            const drifted = keys.filter((key) => {
                const desired = desiredDict.objectForKey($(key));
                const actual = $.CFPreferencesCopyValue($(key), app, kUser, host);
                return !valuesEqual(domain, key, actual, desired);
            });
            if (drifted.length === 0) return;
            drifted.forEach((key) => {
                changed.add(`${domain}:${key}`);
                const desired = desiredDict.objectForKey($(key));
                if (dryRun) {
                    $.NSFileHandle.fileHandleWithStandardError.writeData($(`update ${domain} ${key}\n`).dataUsingEncoding($.NSUTF8StringEncoding));
                } else if (isContainer) {
                    actions.push(`write\t${scopeFlag}\t${domain}\t${key}\t${serializePlistB64(desired)}`);
                } else {
                    $.CFPreferencesSetValue($(key), desired, app, kUser, host);
                }
            });
            if (!dryRun && !isContainer) {
                $.CFPreferencesSynchronize(app, kUser, host);
            }
        });

    applyScope(manifest.allHosts, kAnyHost, "all");
    applyScope(manifest.currentHost, kCurrentHost, "-currentHost");
    if (dryRun) return "";

    Object.entries(manifest.readers)
        .filter(([, triggers]) => triggers.some((t) => (t.includes(":") ? changed.has(t) : [...changed].some((c) => c.startsWith(`${t}:`)))))
        .forEach(([proc]) => actions.push(`restart\t${proc}`));

    return actions.join("\n");
}
