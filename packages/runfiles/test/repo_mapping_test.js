// Tests how `resolve()` infers the calling repository and applies the repo
// mapping when `sourceRepo` is not passed.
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

// Creates a module at the given path which calls `resolve()`.
function createCaller(file) {
  return require(write(file, `
    const {Runfiles} = require(${JSON.stringify(libPath)});
    module.exports = (env, ...args) => new Runfiles(env).resolve(...args);
  `));
}

// Creates a runfiles manifest and a runfiles directory with the same content.
function createRunfiles(name, repoMapping) {
  const files = ['main_dep+/data.json', 'plugin_dep+/data.json'];
  const mappingPath = write(`${name}/_repo_mapping`, repoMapping);
  const manifestPath = write(`${name}.manifest`, [
    `_repo_mapping ${mappingPath}`,
    ...files.map(f => `${f} ${write(`${name}/${f}`, '{}')}`),
    '',
  ].join('\n'));
  return {
    file: f => path.join(tmp, name, f),
    envs: [{RUNFILES_MANIFEST_FILE: manifestPath}, {RUNFILES_DIR: path.join(tmp, name)}],
  };
}

const tests = {
  'infers the calling repository'() {
    // The same apparent name maps to a different repo for each caller.
    const {file, envs} = createRunfiles('exact', ',dep,main_dep+\nplugin+,dep,plugin_dep+\n');
    const callers = {
      '_main/consumer.js': 'main_dep+/data.json',
      '_main/external/plugin+/consumer.js': 'plugin_dep+/data.json',
      '_main/bazel-out/k8-fastbuild/bin/external/plugin+/consumer.js': 'plugin_dep+/data.json',
      // Stack frames have backslashes on Windows. Elsewhere these are part of the file name.
      'win\\_main\\external\\plugin+\\consumer.js': 'plugin_dep+/data.json',
      'win\\_main\\bazel-out\\x64_windows-fastbuild\\bin\\external\\plugin+\\consumer.js':
          'plugin_dep+/data.json',
    };
    for (const [caller, expected] of Object.entries(callers)) {
      const resolve = createCaller(caller);
      for (const env of envs) {
        assert.strictEqual(resolve(env, 'dep/data.json'), file(expected), caller);
        // Canonical names need no mapping.
        assert.strictEqual(resolve(env, 'plugin_dep+/data.json'), file('plugin_dep+/data.json'));
      }
    }
  },

  'resolves from the main repository without a mapping for it'() {
    const resolve = createCaller('_main/no_mapping.js');
    for (const [name, mapping] of [['empty', ''], ['no_main', 'plugin+,dep,plugin_dep+\n']]) {
      const {file, envs} = createRunfiles(name, mapping);
      for (const env of envs) {
        assert.strictEqual(resolve(env, 'main_dep+/data.json'), file('main_dep+/data.json'), name);
        assert.throws(() => resolve(env, 'dep/data.json'), {code: 'MODULE_NOT_FOUND'}, name);
      }
    }
  },

  'applies compact mappings to all repositories with the prefix'() {
    const {file, envs} = createRunfiles(
        'compact', ',dep,main_dep+\n+ext+*,dep,plugin_dep+\n+ext+exact,dep,main_dep+\n');
    const callers = {
      '_main/external/+ext+plugin/consumer.js': 'plugin_dep+/data.json',
      // An exact match takes precedence.
      '_main/external/+ext+exact/consumer.js': 'main_dep+/data.json',
    };
    for (const env of envs) {
      for (const [caller, expected] of Object.entries(callers)) {
        const resolve = createCaller(caller);
        assert.strictEqual(resolve(env, 'dep/data.json'), file(expected), caller);
        assert.strictEqual(resolve(env, 'main_dep+/data.json'), file('main_dep+/data.json'));
      }
    }
  },

  'rejects unknown source repositories'() {
    const {envs} = createRunfiles('unknown', ',dep,main_dep+\n+ext+*,dep,plugin_dep+\n');
    const resolve = createCaller('_main/unknown.js');
    for (const env of envs) {
      assert.throws(() => resolve(env, 'main_dep+/data.json', '+other+repo'), /not found in repo mappings/);
    }
  },
};

let failed = false;
try {
  for (const [name, test] of Object.entries(tests)) {
    try {
      test();
    } catch (e) {
      failed = true;
      console.error(`FAILED: ${name}\n${e.stack}\n`);
    }
  }
} finally {
  fs.rmSync(tmp, {recursive: true, force: true});
}
process.exitCode = failed ? 1 : 0;
