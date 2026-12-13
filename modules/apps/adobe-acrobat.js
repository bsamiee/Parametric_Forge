ObjC.import("AppKit");

// --- [CONSTANTS] -----------------------------------------------------------------------

const Keys = ["EnableDebugger", "ConsoleInput"];
const Retry = 75;

// --- [OPERATIONS] ----------------------------------------------------------------------

ObjC.bindFunction("CFPreferencesCopyValue", ["id", ["id", "id", "id", "id"]]);
ObjC.bindFunction("CFPreferencesSetValue", ["void", ["id", "id", "id", "id", "id"]]);
ObjC.bindFunction("CFPreferencesSynchronize", ["bool", ["id", "id", "id"]]);
ObjC.bindFunction("exit", ["void", ["int"]]);

const nil = (value) => !value || value.isNil();
const table = (value) => !nil(value) && value.isKindOfClass($.NSDictionary);
const seed = (dc, existing, missing) => {
    const updated = dc.mutableCopy;
    const js = nil(existing) ? $.NSMutableDictionary.alloc.init : existing.mutableCopy;
    js.addEntriesFromDictionary($(Object.fromEntries(missing.map((key) => [key, [0, true]]))));
    updated.setObjectForKey(js, "JSPrefs");
    return updated;
};

globalThis.run = ([domain]) => {
    const scope = [$(domain), $("kCFPreferencesCurrentUser"), $("kCFPreferencesAnyHost")];
    const root = $("DC");
    const read = () => $.CFPreferencesCopyValue(root, ...scope);
    const settled = () =>
        $.NSRunningApplication.runningApplicationsWithBundleIdentifier(scope[0]).count === 0 && $.CFPreferencesSynchronize(...scope);
    const commit = (updated) => {
        $.CFPreferencesSetValue(root, updated, ...scope);
        return $.CFPreferencesSynchronize(...scope) || $.exit(1);
    };
    // Acrobat populates the DC root on first use, so a running app or an absent root retries without consuming the stamp
    const dc = settled() ? read() : undefined;
    const existing = table(dc) ? dc.objectForKey("JSPrefs") : undefined;
    const missing = table(dc) && (nil(existing) || table(existing)) ? Keys.filter((key) => nil(existing) || nil(existing.objectForKey(key))) : [];
    return nil(dc)
        ? $.exit(Retry)
        : missing.length === 0
          ? undefined
          : ((updated) => (settled() && dc.isEqual(read()) ? commit(updated) : $.exit(Retry)))(seed(dc, existing, missing));
};
