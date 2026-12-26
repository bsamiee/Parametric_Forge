ObjC.import('Foundation');
ObjC.bindFunction('_MDSetExclusion', ['int', ['id', 'int']]);

// --- [ENTRY_POINTS] --------------------------------------------------------------------

globalThis.run = ([volume, xml, ...paths]) => {
    const fail = (message) => {
        throw new Error(message);
    };
    const files = $.NSFileManager.defaultManager;
    const directoryType = $.NSFileTypeDirectory;
    const encoding = $.NSUTF8StringEncoding;
    const error = $();
    const plist = $.NSPropertyListSerialization.propertyListWithDataOptionsFormatError($(xml).dataUsingEncoding(encoding), $.NSPropertyListImmutable, null, error);
    const { Exclusions } = ObjC.deepUnwrap(plist) ?? fail(`spotlight-exclusions: volume plist | ${error.localizedDescription?.js ?? 'invalid plist'}`);
    const trimPath = (path) => path.replace(/(?<!\/)\/+$/v, '');
    const stored = new Map((Exclusions ?? []).map(trimPath).map((path) => [path.normalize(), path]));
    const bytes = (text) => text.match(/^\p{ASCII}*$/v)?.[0].length ?? Number($(text).lengthOfBytesUsingEncoding(encoding));
    const volumeBytes = bytes(volume) + 1;
    const observed = new Map();
    const eligible = (path) =>
        observed.getOrInsertComputed(path, (name) => {
            const size = volumeBytes + bytes(name);
            return size <= 0x400 && (size & 0x80) === 0 && files.attributesOfItemAtPathError(name, null).fileType?.isEqual(directoryType);
        });

    const candidates = new Set(paths.map((path) => trimPath(path).normalize()).filter((path) => path && !/(?:^|\/)\.|\.noindex(?:\/|$)/v.test(path)));
    const covers = (parent) => candidates.has(parent) && eligible(parent);
    const covered = (path) => path.matchAll(/\//gv).some(({ index }) => covers(path.slice(0, index)));
    const roots = new Set(candidates.values().filter((path) => !covered(path) && eligible(path)));
    const added = [...roots.difference(stored)].sort((left, right) => left.length - right.length);
    const removed = [...stored].filter(([key, path]) => !roots.has(key) && eligible(path)).map(([, path]) => path);

    const apply = (items, flag, action) => {
        const change = (path) => {
            try {
                return [path, $._MDSetExclusion($(path), flag)];
            } catch (cause) {
                return [path, cause];
            }
        };
        const rejected = items.map(change).filter(([, status]) => status !== 0);
        return rejected.map(([path, status]) => `spotlight-exclusions: ${action} ${path} | ${status}`);
    };
    const failures = Iterator.concat(apply(added, 1, 'add'), apply(removed, 0, 'remove'));
    failures.forEach((first) => fail([first, ...failures].join('\n')));
    return `spotlight-exclusions: ${added.length} added, ${removed.length} removed`;
};
