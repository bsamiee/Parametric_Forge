ObjC.import("AppKit");

// --- [OPERATIONS] ----------------------------------------------------------------------

ObjC.bindFunction("CFPreferencesCopyValue", ["id", ["id", "id", "id", "id"]]);
ObjC.bindFunction("CFPreferencesSetValue", ["void", ["id", "id", "id", "id", "id"]]);
ObjC.bindFunction("CFPreferencesSynchronize", ["bool", ["id", "id", "id"]]);
ObjC.bindFunction("exit", ["void", ["int"]]);

const nil = (value) => !value || value.isNil();
const table = (value) => !nil(value) && value.isKindOfClass($.NSDictionary);

// --- [COMPOSITION] ---------------------------------------------------------------------

globalThis.run = ([domain, retry, seedFile]) => {
    const scope = [$(domain), $("kCFPreferencesCurrentUser"), $("kCFPreferencesAnyHost")];
    const root = $("DC");
    const read = () => $.CFPreferencesCopyValue(root, ...scope);
    const settled = () =>
        Number($.NSRunningApplication.runningApplicationsWithBundleIdentifier(scope[0]).count) === 0 && $.CFPreferencesSynchronize(...scope);
    const commit = (updated) => {
        $.CFPreferencesSetValue(root, updated, ...scope);
        return $.CFPreferencesSynchronize(...scope) || $.exit(1);
    };
    // Held entries win over seeded ones, so a seed adds only the keys Acrobat lacks
    const seeded = (existing) => {
        const err = Ref();
        const js = $.NSMutableDictionary.dictionaryWithContentsOfURLError($.NSURL.fileURLWithPath(seedFile), err);
        return nil(js) ? undefined : nil(existing) ? js : (js.addEntriesFromDictionary(existing), js);
    };
    const replaced = (dc, js) => {
        const updated = dc.mutableCopy;
        updated.setObjectForKey(js, "JSPrefs");
        return updated;
    };
    // Acrobat populates the DC root on first use, so a running app or an absent root retries without consuming the stamp
    const dc = settled() ? read() : undefined;
    const existing = table(dc) ? dc.objectForKey("JSPrefs") : undefined;
    const js = table(dc) && (nil(existing) || table(existing)) ? seeded(existing) : undefined;
    return nil(dc)
        ? $.exit(Number(retry))
        : nil(js) || js.isEqual(existing)
          ? undefined
          : settled() && dc.isEqual(read())
            ? commit(replaced(dc, js))
            : $.exit(Number(retry));
};
