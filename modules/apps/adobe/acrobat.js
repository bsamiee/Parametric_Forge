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
        const idle = Number($.NSRunningApplication.runningApplicationsWithBundleIdentifier(scope[0]).count) === 0;
        const current = idle && $.CFPreferencesSynchronize(...scope) && $.CFPreferencesCopyMultiple(seed.allKeys, ...scope);
        return current.js ?? $.exit(Number(retry));
    };
    const initial = snapshot();
    const pending = Object.entries(seed.js ?? {}).map(([key, groups]) => ({ key, groups, saved: initial[key] ?? $.exit(Number(retry)) }));
    const merge = ({ key, groups, saved }) => {
        const stored = saved.js;
        const missing = Object.entries(groups.js).filter(([name, settings]) => {
            const existing = stored[name];
            return existing?.isKindOfClass($.NSDictionary) !== false && Object.keys(settings.js).some((setting) => !Object.hasOwn(existing?.js ?? {}, setting));
        });
        return { key, saved, stored, missing };
    };
    const changes = pending.filter(({ saved }) => saved.isKindOfClass($.NSDictionary)).map(merge);
    changes
        .filter(({ missing }) => missing.length)
        .forEach(({ key, saved, stored, missing }) => {
            const additions = missing.map(([name, settings]) => [name, $({ ...settings.js, ...stored[name]?.js })]);
            saved.isEqual(snapshot()[key]) || $.exit(Number(retry));
            $.CFPreferencesSetValue($(key), $({ ...stored, ...Object.fromEntries(additions) }), ...scope);
            $.CFPreferencesSynchronize(...scope) || $.exit(1);
        });
};
