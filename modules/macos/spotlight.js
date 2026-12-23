ObjC.import("Foundation");

// --- [SERVICES] ------------------------------------------------------------------------

ObjC.bindFunction("_MDSetExclusion", ["int", ["id", "int"]]);

const fm = $.NSFileManager.defaultManager;

// --- [OPERATIONS] ----------------------------------------------------------------------

const key = (path) => path.normalize("NFC");

const isDirectory = (path) => ObjC.deepUnwrap(fm.attributesOfItemAtPathError(path, null))?.NSFileType === "NSFileTypeDirectory";

const isIndexable = (path) => isDirectory(path) && !path.split("/").some((part) => part.startsWith("."));

const isQueueable = (path) => {
    const size = Number($(path).lengthOfBytesUsingEncoding($.NSUTF8StringEncoding)) + 1;
    return size <= 0x400 && (size & 0x80) === 0;
};

const outermost = (volume, paths) =>
    [...new Set(paths.map(key))]
        .filter((path) => isIndexable(path) && isQueueable(volume + path))
        .sort((a, b) => a.length - b.length)
        .reduce((kept, path) => (kept.some((parent) => path.startsWith(`${parent}/`)) ? kept : [...kept, path]), []);

const exclusions = (xml) =>
    ObjC.deepUnwrap(
        $.NSPropertyListSerialization.propertyListWithDataOptionsFormatError($(xml).dataUsingEncoding($.NSUTF8StringEncoding), 0, null, null),
    )?.Exclusions ?? [];

// --- [COMPOSITION] ---------------------------------------------------------------------

globalThis.run = ([volume, volumePlist, ...paths]) => {
    const stored = exclusions(volumePlist);
    const storedKeys = new Set(stored.map(key));
    const desired = outermost(volume, paths);
    const desiredKeys = new Set(desired);
    const changes = [
        ...desired.filter((path) => !storedKeys.has(path)).map((path) => [path, 1]),
        ...stored.filter((path) => !desiredKeys.has(key(path)) && isDirectory(path)).map((path) => [path, 0]),
    ].map(([path, exclude]) => ({ path, exclude, status: $._MDSetExclusion($(path), exclude) }));
    const failures = changes.filter(({ status }) => status !== 0);
    return failures.length > 0
        ? (() => {
              throw new Error(
                  failures.map(({ path, exclude, status }) => `spotlight-exclusions: ${exclude ? "add" : "remove"} ${path} | ${status}`).join("\n"),
              );
          })()
        : `spotlight-exclusions: ${changes.filter(({ exclude }) => exclude).length} added, ${changes.filter(({ exclude }) => !exclude).length} removed`;
};
