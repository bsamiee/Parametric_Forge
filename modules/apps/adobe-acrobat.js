ObjC.import("AppKit");

// --- [OPERATIONS] ----------------------------------------------------------------------

ObjC.bindFunction("CFPreferencesCopyValue", ["id", ["id", "id", "id", "id"]]);
ObjC.bindFunction("CFPreferencesSetValue", ["void", ["id", "id", "id", "id", "id"]]);
ObjC.bindFunction("CFPreferencesSynchronize", ["bool", ["id", "id", "id"]]);
ObjC.bindFunction("exit", ["void", ["int"]]);

function run([domain]) {
    const scope = [$(domain), $("kCFPreferencesCurrentUser"), $("kCFPreferencesAnyHost")];
    const root = $("DC");
    const read = () => $.CFPreferencesCopyValue(root, ...scope);
    const running = () => $.NSRunningApplication.runningApplicationsWithBundleIdentifier(scope[0]).count > 0;
    const synchronize = () => $.CFPreferencesSynchronize(...scope);
    if (running() || !synchronize()) $.exit(75);
    const dc = read();
    // Acrobat populates the DC root on first use. Retry without consuming the stamp.
    if (!dc || dc.isNil()) $.exit(75);
    if (!dc.isKindOfClass($.NSDictionary)) return;

    const existing = dc.objectForKey("JSPrefs");
    const absent = !existing || existing.isNil();
    if (!absent && !existing.isKindOfClass($.NSDictionary)) return;
    const missing = ["EnableDebugger", "ConsoleInput"].filter((key) => absent || existing.objectForKey(key).isNil());
    if (missing.length === 0) return;
    const updated = dc.mutableCopy;
    const js = absent ? $.NSMutableDictionary.alloc.init : existing.mutableCopy;
    js.addEntriesFromDictionary($(Object.fromEntries(missing.map((key) => [key, [0, true]]))));
    updated.setObjectForKey(js, "JSPrefs");
    if (!synchronize() || !dc.isEqual(read()) || running()) $.exit(75);
    $.CFPreferencesSetValue(root, updated, ...scope);
    if (!synchronize()) throw new Error("Could not synchronize Acrobat preferences");
}
