const { readFileSync } = require('node:fs');
const { gzipSync } = require('node:zlib');

// The landing and tree layouts both load the application entry point.
const APPLICATION = 'app/assets/builds/application.js';
const LIMIT_KIB = 768;

// Collect the entry and every chunk it statically imports. Dynamic imports are
// excluded: they are fetched on demand, not before the first render.
function initialOutputs(outputs, entry) {
    const loaded = new Set();

    function visit(outputPath) {
        if (loaded.has(outputPath)) return;
        const output = outputs[outputPath];
        if (!output) throw new Error(`Missing JavaScript output: ${outputPath}`);

        loaded.add(outputPath);
        for (const dependency of output.imports) {
            if (!dependency.external && dependency.kind === 'import-statement') {
                visit(dependency.path);
            }
        }
    }

    visit(entry);
    return loaded;
}

function checkBundleBudget(outputs, {
    entry = APPLICATION,
    limitKiB = LIMIT_KIB,
    read = readFileSync,
    log = console.log,
} = {}) {
    const loaded = initialOutputs(outputs, entry);
    const bytes = [...loaded].reduce((total, outputPath) =>
        total + gzipSync(read(outputPath)).length, 0);
    log(`Initial application JavaScript: ${(bytes / 1024).toFixed(1)} KiB gzip across ${loaded.size} files`);
    if (bytes > limitKiB * 1024) {
        throw new Error(`Initial application JavaScript exceeds the ${limitKiB} KiB gzip budget`);
    }
    return bytes;
}

module.exports = { checkBundleBudget, initialOutputs };
