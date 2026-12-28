// Regression test for inferring the calling repository when only a runfiles
// manifest is available and `sourceRepo` is not passed to `resolve()`.
const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');

const libPath = path.resolve(process.argv.slice(2).find(p => path.basename(p) === 'runfiles.js'));
const tmp = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'runfiles-')));

function write(file, content) {
  const p = path.join(tmp, file);
  fs.mkdirSync(path.dirname(p), {recursive: true});
  fs.writeFileSync(p, content);
  return p;
}

try {
  // The same apparent name maps to a different repo for each caller.
  const repoMapping = write('repo_mapping', ',dep,main_dep+\nplugin+,dep,plugin_dep+\n');
  const manifest = write('MANIFEST', [
    `_repo_mapping ${repoMapping}`,
    'main_dep+/data.json /real/main_dep/data.json',
    'plugin_dep+/data.json /real/plugin_dep/data.json',
    '',
  ].join('\n'));

  const callers = {
    '_main/consumer.js': '/real/main_dep/data.json',
    '_main/external/plugin+/consumer.js': '/real/plugin_dep/data.json',
    '_main/bazel-out/k8-fastbuild/bin/external/plugin+/consumer.js': '/real/plugin_dep/data.json',
  };
  for (const [file, expected] of Object.entries(callers)) {
    const consumer = require(write(file, `
      const {Runfiles} = require(${JSON.stringify(libPath)});
      const runfiles = new Runfiles({RUNFILES_MANIFEST_FILE: ${JSON.stringify(manifest)}});
      module.exports = modulePath => runfiles.resolve(modulePath);
    `));
    // Apparent name, mapped from the perspective of the caller.
    assert.strictEqual(consumer('dep/data.json'), expected, file);
    // Canonical name, listed as is in the manifest.
    assert.strictEqual(consumer('plugin_dep+/data.json'), '/real/plugin_dep/data.json', file);
  }
} finally {
  fs.rmSync(tmp, {recursive: true, force: true});
}
