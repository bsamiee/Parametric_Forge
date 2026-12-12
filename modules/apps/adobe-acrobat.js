ObjC.import("Foundation");

// --- [OPERATIONS] ----------------------------------------------------------------------

ObjC.bindFunction("CFPreferencesCopyValue", ["id", ["id", "id", "id", "id"]]);
ObjC.bindFunction("CFPreferencesSetValue", ["void", ["id", "id", "id", "id", "id"]]);
ObjC.bindFunction("CFPreferencesSynchronize", ["bool", ["id", "id", "id"]]);
ObjC.bindFunction("exit", ["void", ["int"]]);

function run([domain]) {
    const app = $(domain);
    const user = $("kCFPreferencesCurrentUser");
    const host = $("kCFPreferencesAnyHost");
    const read = () => $.CFPreferencesCopyValue($("DC"), app, user, host);
    const dc = read();
    // Acrobat populates the DC root on first use. Retry without consuming the stamp.
    if (!dc || dc.isNil()) $.exit(75);
    if (!dc.isKindOfClass($.NSDictionary)) return;

    const existing = dc.objectForKey("JSPrefs");
    const absent = !existing || existing.isNil();
    if (!absent && !existing.isKindOfClass($.NSDictionary)) return;
    const defaults = Object.fromEntries(
        ["EnableDebugger", "ConsoleInput"].filter((key) => absent || existing.objectForKey(key).isNil()).map((key) => [key, [0, true]]),
    );
    if (Object.keys(defaults).length === 0) return;
    const updated = dc.mutableCopy;
    const js = absent ? $.NSMutableDictionary.alloc.init : existing.mutableCopy;
    js.addEntriesFromDictionary($(defaults));
    updated.setObjectForKey(js, "JSPrefs");
    if (!dc.isEqual(read())) throw new Error("Acrobat preferences changed while preparing defaults");
    $.CFPreferencesSetValue($("DC"), updated, app, user, host);
    if (!$.CFPreferencesSynchronize(app, user, host)) throw new Error("Could not synchronize Acrobat preferences");
}
