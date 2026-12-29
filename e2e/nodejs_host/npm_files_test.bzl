"Test which OpenSSL headers are in npm_files"

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")

_ARCHS_DIR = "/include/node/openssl/archs/"

def _openssl_archs_test_impl(ctx):
    env = analysistest.begin(ctx)
    files = analysistest.target_under_test(env)[DefaultInfo].files.to_list()
    archs = {
        f.path.split(_ARCHS_DIR)[1].split("/")[0]: None
        for f in files
        if _ARCHS_DIR in f.path
    }
    asserts.equals(env, ctx.attr.archs, archs.keys())
    return analysistest.end(env)

openssl_archs_test = analysistest.make(
    _openssl_archs_test_impl,
    attrs = {"archs": attr.string_list(doc = "The directories in openssl/archs that npm_files should have")},
)
