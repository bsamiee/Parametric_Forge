// --- [SVGO] ----------------------------------------------------------------------------
export default {
    multipass: true,
    js2svg: { finalNewline: true },
    plugins: [
        {
            name: "preset-default",
            params: {
                overrides: {
                    mergePaths: false,
                    removeHiddenElems: false,
                    cleanupIds: false,
                    collapseGroups: false,
                    removeEditorsNSData: false,
                    convertShapeToPath: false,
                    cleanupNumericValues: { convertToPx: false },
                    convertPathData: { transformPrecision: 4, makeArcs: false },
                },
            },
        },
    ],
};
