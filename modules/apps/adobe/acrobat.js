ObjC.import('AppKit');
ObjC.import('stdlib');
ObjC.bindFunction('CFPreferencesCopyMultiple', ['id', ['id', 'id', 'id', 'id']]);
ObjC.bindFunction('CFPreferencesSetValue', ['void', ['id', 'id', 'id', 'id', 'id']]);
ObjC.bindFunction('CFPreferencesSynchronize', ['bool', ['id', 'id', 'id']]);

// --- [ENTRY_POINTS] --------------------------------------------------------------------

globalThis.run = ([domain, retry, seedFile]) => {
    const scope = [$(domain), ObjC.castRefToObject($.kCFPreferencesCurrentUser), ObjC.castRefToObject($.kCFPreferencesAnyHost)];
    const seed = $.NSDictionary.dictionaryWithContentsOfURLError($.NSURL.fileURLWithPath(seedFile), null);
    const snapshot = () => {
        const idle = Number($.NSRunningApplication.runningApplicationsWithBundleIdentifier(domain).count) === 0;
        const current = idle && $.CFPreferencesSynchronize(...scope) && $.CFPreferencesCopyMultiple(seed.allKeys, ...scope);
        return current.js ?? $.exit(Number(retry));
    };
    const initial = snapshot();
    Object.entries(seed.js ?? {})
        .map(([key, groups]) => ({ key, groups, stored: initial[key] ?? $.exit(Number(retry)) }))
        .filter(({ stored }) => stored.isKindOfClass($.NSDictionary))
        .map(({ key, groups, stored }) => {
            const existing = stored.js;
            const additions = Object.entries(groups.js)
                .filter(([name]) => existing[name]?.isKindOfClass($.NSDictionary) !== false)
                .map(([name, settings]) => [name, $({ ...settings.js, ...existing[name]?.js })]);
            return { key, stored, updated: $({ ...existing, ...Object.fromEntries(additions) }) };
        })
        .filter(({ stored, updated }) => !stored.isEqual(updated))
        .forEach(({ key, stored, updated }) => {
            stored.isEqual(snapshot()[key]) || $.exit(Number(retry));
            $.CFPreferencesSetValue($(key), updated, ...scope);
            $.CFPreferencesSynchronize(...scope) || $.exit(1);
        });
};
