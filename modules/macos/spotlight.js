ObjC.import('Foundation');
ObjC.bindFunction('_MDSetExclusion', ['int', ['id', 'int']]);

// --- [OPERATIONS] ----------------------------------------------------------------------

const failed = (message) => {
    throw new Error(message);
};

const entries = (paths) => {
    const trimmed = paths.values().map((path) => path.replace(/(?<!\/)\/+$/v, ''));
    return new Map(trimmed.map((path) => [path.normalize(), path]));
};

// --- [ENTRY_POINTS] --------------------------------------------------------------------

globalThis.run = ([volume, xml, ...paths]) => {
    const files = $.NSFileManager.defaultManager;
    const folder = $.NSFileTypeDirectory;
    const encoding = $.NSUTF8StringEncoding;
    const error = $();
    const plist = $.NSPropertyListSerialization.propertyListWithDataOptionsFormatError($(xml).dataUsingEncoding(encoding), $.NSPropertyListImmutable, null, error);
    const state = ObjC.deepUnwrap(plist) ?? failed(`spotlight-exclusions: volume plist | ${error.localizedDescription?.js ?? 'invalid plist'}`);
    const stored = entries(state.Exclusions ?? []);
    const queueable = (path) => {
        const full = volume + path;
        const size = 1 + (full.match(/^[\p{ASCII}]*$/v)?.[0].length ?? Number($(full).lengthOfBytesUsingEncoding(encoding)));
        return size <= 0x400 && (size & 0x80) === 0;
    };
    const observed = new Map();
    const directory = (path) => observed.getOrInsertComputed(path, (name) => files.attributesOfItemAtPathError(name, null).fileType?.isEqual(folder));
    const desired = entries(paths).keys();
    const eligible = new Set(desired.filter((path) => path && !/(?:^|\/)\.|\.noindex(?:\/|$)/v.test(path) && queueable(path)));
    const covers = (parent) => eligible.has(parent) && directory(parent);
    const covered = (path) => path.matchAll(/\//gv).some(({ index }) => covers(path.slice(0, index)));
    const selected = [...eligible].filter((path) => !covered(path) && directory(path));
    const roots = new Set(selected.sort((left, right) => left.length - right.length));
    const added = roots.difference(stored);
    const removed = [...stored].filter(([key, path]) => !roots.has(key) && queueable(path) && directory(path)).map(([, path]) => path);

    const apply = (items, flag, action) => {
        const results = Array.from(items, (path) => ({ path, status: $._MDSetExclusion($(path), flag) }));
        return results.filter(({ status }) => status !== 0).map(({ path, status }) => `spotlight-exclusions: ${action} ${path} | ${status}`);
    };
    const failures = [...apply(added, 1, 'add'), ...apply(removed, 0, 'remove')];
    failures.length === 0 || failed(failures.join('\n'));
    return `spotlight-exclusions: ${added.size} added, ${removed.length} removed`;
};
