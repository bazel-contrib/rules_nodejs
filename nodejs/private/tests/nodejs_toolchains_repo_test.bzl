"Unit tests for the toolchain platform table"

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//nodejs/private:nodejs_toolchains_repo.bzl", "PLATFORMS")

# Constraint values that are aliases. A toolchain() that names an alias is
# analyzed once per configuration instead of once.
_ALIASES = {
    "@platforms//cpu:arm": "@platforms//cpu:aarch32",
    "@platforms//cpu:arm64": "@platforms//cpu:aarch64",
    "@platforms//os:macos": "@platforms//os:osx",
}

def _platforms_use_no_aliases_test_impl(ctx):
    env = unittest.begin(ctx)
    found = []
    for platform, meta in PLATFORMS.items():
        for label in meta.compatible_with:
            if label in _ALIASES:
                found.append("{}: use {} instead of {}".format(platform, _ALIASES[label], label))
    asserts.equals(env, [], found)
    return unittest.end(env)

platforms_use_no_aliases_test = unittest.make(_platforms_use_no_aliases_test_impl)
