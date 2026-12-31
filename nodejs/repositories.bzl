"Rules to be called from the users WORKSPACE"

load("//nodejs/private:node_versions.bzl", "NODE_VERSIONS")
load("//nodejs/private:nodejs_repo_host_os_alias.bzl", "nodejs_repo_host_os_alias")
load("//nodejs/private:nodejs_toolchains_repo.bzl", "PLATFORMS", "nodejs_toolchains_repo")
load("//nodejs/private:version_from_attr.bzl", "version_from_attr")

# Default base name for node toolchain repositories
# created by the module extension
DEFAULT_NODE_REPOSITORY = "nodejs"

# Default Node.js URL used as the default for node_urls
DEFAULT_NODE_URL = "https://nodejs.org/dist/v{version}/{filename}"

# Currently v22 is the "active" LTS release:
# https://nodejs.dev/en/about/releases/
# We can only change that in a major release of rules_nodejs,
# as it's a semver-breaking change for our users who rely on it.
DEFAULT_NODE_VERSION = [
    v
    for v in NODE_VERSIONS.keys()
    if v.startswith("22.")
][-1]  # Versions are sorted increasing, so last one is the latest version

# Versions are sorted increasing, so last one is the latest version
LATEST_KNOWN_NODE_VERSION = NODE_VERSIONS.keys()[-1]

BUILT_IN_NODE_PLATFORMS = PLATFORMS.keys()

_ATTRS = {
    "node_download_auth": attr.string_dict(),
    "node_repositories": attr.string_list_dict(),
    "node_urls": attr.string_list(),
    "node_version": attr.string(),
    "node_version_from_nvmrc": attr.label(allow_single_file = True),
    "include_headers": attr.bool(),
    "platform": attr.string(
        doc = "Internal use only. Which platform to install as a toolchain. If unset, we assume the repository is named nodejs_[platform]",
        values = BUILT_IN_NODE_PLATFORMS,
    ),
}

NODE_EXTRACT_DIR = "bin/nodejs"

# x86_64 and arm64 keep each other's headers, for cross-compiling. The ppc64le headers include
# linux-elf or linux-ppc64 unless L_ENDIAN is defined.
_OPENSSL_ARCHS = {
    "darwin_amd64": ["darwin64-arm64-cc", "darwin64-x86_64-cc"],
    "darwin_arm64": ["darwin64-arm64-cc", "darwin64-x86_64-cc"],
    "linux_amd64": ["linux-aarch64", "linux-x86_64"],
    "linux_arm64": ["linux-aarch64", "linux-x86_64"],
    "linux_ppc64le": ["linux-elf", "linux-ppc64", "linux-ppc64le"],
    "linux_s390x": ["linux64-s390x"],
}

GET_SCRIPT_DIR = """
# From stackoverflow.com
SOURCE="${BASH_SOURCE[0]}"
# Resolve $SOURCE until the file is no longer a symlink
while [ -h "$SOURCE" ]; do
  DIR="$(cd -P "$(dirname "$SOURCE" )" >/dev/null && pwd)"
  SOURCE="$(readlink "$SOURCE")"
  # if $SOURCE was a relative symlink, we need to resolve it relative to the
  # path where the symlink file was located.
  [[ $SOURCE != /* ]] && SOURCE="$DIR/$SOURCE"
done
SCRIPT_DIR="$(cd -P "$( dirname "$SOURCE" )" >/dev/null && pwd)"
"""

def _node_platform(repository_ctx):
    # If platform is unset, we assume the repository follows the naming convention
    # @nodejs_PLATFORM where PLATFORM is one of BUILT_IN_NODE_PLATFORMS
    return repository_ctx.attr.platform or repository_ctx.name.split("nodejs_", 1)[1]

def _download_node(repository_ctx):
    """Used to download a Node.js runtime package.

    Args:
      repository_ctx: The repository rule context
    """

    host_os = _node_platform(repository_ctx)

    node_version = version_from_attr(repository_ctx, repository_ctx.attr)

    node_repositories = repository_ctx.attr.node_repositories

    # We insert our default value here, not on the attribute's default, so it isn't documented.
    # The size of NODE_VERSIONS constant is huge and not useful to document.
    if not node_repositories.items():
        node_repositories = NODE_VERSIONS.get(node_version, {})

    node_urls = repository_ctx.attr.node_urls[:]
    if not node_urls:
        # Go back the default if the user explicitly specifies []
        node_urls = [DEFAULT_NODE_URL]

    version_host_os = "%s-%s" % (node_version, host_os)
    if version_host_os not in node_repositories.keys():
        fail("No nodejs is available for {} at version {}".format(host_os, node_version) +
             "\n    Consider upgrading by setting node_version in a call to node_repositories in WORKSPACE." +
             "\n    Note that Node 16.x is the minimum published for Apple Silicon (M1 Macs), and 20.x is the minimum for Windows ARM64.")

    filename, strip_prefix, sha256 = node_repositories[version_host_os]

    urls = [url.format(version = node_version, filename = filename) for url in node_urls]
    auth = {}
    for url in urls:
        auth[url] = repository_ctx.attr.node_download_auth

    repository_ctx.download_and_extract(
        auth = auth,
        url = urls,
        output = NODE_EXTRACT_DIR,
        stripPrefix = strip_prefix,
        sha256 = sha256,
    )

    repository_ctx.file("node_info", content = """# filename: {filename}
# strip_prefix: {strip_prefix}
# sha256: {sha256}
""".format(
        filename = filename,
        strip_prefix = strip_prefix,
        sha256 = sha256,
    ))

    # Return whether the download was reproducible
    return sha256 != None

def _prepare_node(repository_ctx):
    """Sets up BUILD files and shell wrappers for the versions of Node.js, npm just set up.

    Windows and other OSes set up the node runtime with different names and paths, which we hide away via
    the BUILD file here.
    In addition, we create a bash script wrapper around NPM that passes a given NPM command to all package.json labels
    passed into here.
    Finally, we create a reusable template bash script around NPM that can be used rules to access NPM.

    Args:
      repository_ctx: The repository rule context
    """

    # TODO: Maybe we want to encode the OS as a specific attribute rather than do it based on naming?
    is_windows = "_windows_" in repository_ctx.attr.name

    node_path = NODE_EXTRACT_DIR
    node_package = NODE_EXTRACT_DIR
    node_bin = ("%s/bin/node" % node_path) if not is_windows else ("%s/node.exe" % node_path)
    node_bin_label = ("%s/bin/node" % node_package) if not is_windows else ("%s/node.exe" % node_package)

    # Use the npm-cli.js script as the bin for osx & linux so there are no symlink issues with `%s/bin/npm`
    npm_bin = ("%s/lib/node_modules/npm/bin/npm-cli.js" % node_path) if not is_windows else ("%s/npm.cmd" % node_path)
    npm_bin_label = ("%s/lib/node_modules/npm/bin/npm-cli.js" % node_package) if not is_windows else ("%s/npm.cmd" % node_package)
    npm_script = ("%s/lib/node_modules/npm/bin/npm-cli.js" % node_path) if not is_windows else ("%s/node_modules/npm/bin/npm-cli.js" % node_path)

    npx_script = ("%s/lib/node_modules/npm/bin/npx-cli.js" % node_path) if not is_windows else ("%s/node_modules/npm/bin/npx-cli.js" % node_path)

    # Use the npx-cli.js script as the bin for osx & linux so there are no symlink issues with `%s/bin/npx`
    npx_bin = ("%s/lib/node_modules/npm/bin/npx-cli.js" % node_path) if not is_windows else ("%s/npx.cmd" % node_path)
    npx_bin_label = ("%s/lib/node_modules/npm/bin/npx-cli.js" % node_package) if not is_windows else ("%s/npx.cmd" % node_package)

    entry_ext = ".cmd" if is_windows else ""
    node_entry = "bin/node%s" % entry_ext
    npm_entry = "bin/npm%s" % entry_ext
    npx_entry = "bin/npx%s" % entry_ext

    node_bin_relative = _strip_bin(node_bin)
    npm_script_relative = _strip_bin(npm_script)
    npx_script_relative = _strip_bin(npx_script)

    # The entry points for node for osx/linux and windows
    if not is_windows:
        # Sets PATH and runs the application
        repository_ctx.file("bin/node", content = """#!/usr/bin/env bash
# Generated by node_repositories.bzl
# Immediately exit if any command fails.
set -e
{get_script_dir}
export PATH="$SCRIPT_DIR":$PATH
exec "$SCRIPT_DIR/{node}" "$@"
""".format(
            get_script_dir = GET_SCRIPT_DIR,
            node = node_bin_relative,
        ))
    else:
        # Sets PATH for node, npm and run user script
        repository_ctx.file("bin/node.cmd", content = """
@echo off
SET SCRIPT_DIR=%~dp0
SET PATH=%SCRIPT_DIR%;%PATH%
CALL "%SCRIPT_DIR%\\{node}" %*
""".format(node = node_bin_relative))

    # The entry points for npm for osx/linux and windows
    # Runs npm using appropriate node entry point
    # --scripts-prepend-node-path is set to false since the correct paths
    # for the Bazel entry points of node, npm are set in the node
    # entry point
    for kind in [
        {"name": "npm", "script": npm_script_relative},
        {"name": "npx", "script": npx_script_relative},
    ]:
        if not is_windows:
            # entry point
            repository_ctx.file(
                "bin/%s" % kind["name"],
                content = """#!/usr/bin/env bash
    # Generated by node_repositories.bzl
    # Immediately exit if any command fails.
    set -e
    {get_script_dir}
    "$SCRIPT_DIR/{node}" "$SCRIPT_DIR/{script}" --scripts-prepend-node-path=false "$@"
    """.format(
                    get_script_dir = GET_SCRIPT_DIR,
                    node = node_bin_relative,
                    script = kind["script"],
                ),
                executable = True,
            )
        else:
            # entry point
            repository_ctx.file(
                "bin/%s.cmd" % kind["name"],
                content = """@echo off
    SET SCRIPT_DIR=%~dp0
    "%SCRIPT_DIR%\\{node}" "%SCRIPT_DIR%\\{script}" --scripts-prepend-node-path=false %*
    """.format(
                    node = node_bin_relative,
                    script = kind["script"],
                ),
                executable = True,
            )

    # Base BUILD file for this repository
    build_content = """# Generated by node_repositories.bzl
package(default_visibility = ["//visibility:public"])
exports_files([
  "{node_entry}",
  "{npm_entry}",
  "{npx_entry}"
  ])
alias(name = "node_bin", actual = "{node_bin_label}")
alias(name = "npm_bin", actual = "{npm_bin_label}")
alias(name = "npx_bin", actual = "{npx_bin_label}")
alias(name = "node", actual = "{node_entry}")
alias(name = "npm", actual = "{npm_entry}")
alias(name = "npx", actual = "{npx_entry}")
filegroup(
  name = "node_files",
  srcs = [":node", ":node_bin"],
)
filegroup(
  name = "npm_files",
  srcs = glob(
    ["bin/nodejs/**"],
    exclude = ["bin/nodejs/include/node/openssl/archs/**"],
  ) + glob(
    {openssl_headers},
    allow_empty = True,
  ) + [":node_files"],
)
""".format(
        node_bin_export = "\n  \"%s\"," % node_bin,
        npm_bin_export = "\n  \"%s\"," % npm_bin,
        npx_bin_export = "\n  \"%s\"," % npx_bin,
        node_bin_label = node_bin_label,
        npm_bin_label = npm_bin_label,
        npx_bin_label = npx_bin_label,
        node_entry = node_entry,
        npm_entry = npm_entry,
        npx_entry = npx_entry,
        openssl_headers = [
            "bin/nodejs/include/node/openssl/archs/%s/**" % arch
            for arch in _OPENSSL_ARCHS.get(_node_platform(repository_ctx), [])
        ],
    )

    if repository_ctx.attr.include_headers:
        build_content += """
load("@rules_cc//cc:defs.bzl", "cc_library")
cc_library(
  name = "headers",
  hdrs = glob(
    ["bin/nodejs/include/node/**"],
    # Apparently, node.js doesn't ship the headers in their Windows package.
    # https://stackoverflow.com/questions/50745670/nodejs-headers-on-windows-are-not-installed-automatically
    # I see the same thing from downloading
    # https://nodejs.org/dist/v18.17.1/node-v18.17.1-win-x64.zip
    # and run
    # unzip -t ~/Downloads/node-v18.17.1-win-x64.zip  | grep uv\\.h
    # -> no results ...
    allow_empty = True,
  ),
  copts = ["-std=c++17"],
  includes = ["bin/nodejs/include/node"],
)
"""

    if repository_ctx.attr.platform:
        build_content += """
load("@rules_nodejs//nodejs:toolchain.bzl", "nodejs_toolchain")
nodejs_toolchain(
    name = "toolchain",
    node = ":node_bin",
    npm = ":npm",
    npm_srcs = [":npm_files"],
    headers = {headers},
)
# alias for backward compat
alias(
    name = "node_toolchain",
    actual = ":toolchain",
)
""".format(headers = "\":headers\"" if repository_ctx.attr.include_headers else "None")

    repository_ctx.file("BUILD.bazel", content = build_content)

def _strip_bin(path):
    if not path.startswith("bin/"):
        fail("Expected path to start with 'bin/' but was %s" % path)

    return path[len("bin/"):]

def _nodejs_repositories_impl(repository_ctx):
    reproducible = _download_node(repository_ctx)
    _prepare_node(repository_ctx)

    # Bazel <8.3.0 lacks repository_ctx.repo_metadata
    if not hasattr(repository_ctx, "repo_metadata"):
        return None

    return repository_ctx.repo_metadata(reproducible = reproducible)

_nodejs_repositories = repository_rule(
    _nodejs_repositories_impl,
    attrs = _ATTRS,
)

def nodejs_repositories(
        name,
        node_download_auth = {},
        node_repositories = {},
        node_urls = [DEFAULT_NODE_URL],
        node_version = DEFAULT_NODE_VERSION,
        node_version_from_nvmrc = None,
        include_headers = False,
        **kwargs):
    """To be run in user's WORKSPACE to install rules_nodejs dependencies.

    This rule sets up node, npm, and npx. The versions of these tools can be specified in one of three ways

    ### Simplest Usage

    Specify no explicit versions. This will download and use the latest Node.js that was available when the
    version of rules_nodejs you're using was released.

    ### Forced version(s)

    You can select the version of Node.js to download & use by specifying it when you call node_repositories,
    using a value that matches a known version (see the default values)

    ### Using a custom version

    You can pass in a custom list of Node.js repositories and URLs for node_repositories to use.

    #### Custom Node.js versions

    To specify custom Node.js versions, use the `node_repositories` attribute

    ```python
    nodejs_repositories(
        node_repositories = {
            "10.10.0-darwin_amd64": ("node-v10.10.0-darwin-x64.tar.gz", "node-v10.10.0-darwin-x64", "00b7a8426e076e9bf9d12ba2d571312e833fe962c70afafd10ad3682fdeeaa5e"),
            "10.10.0-linux_amd64": ("node-v10.10.0-linux-x64.tar.xz", "node-v10.10.0-linux-x64", "686d2c7b7698097e67bcd68edc3d6b5d28d81f62436c7cf9e7779d134ec262a9"),
            "10.10.0-windows_amd64": ("node-v10.10.0-win-x64.zip", "node-v10.10.0-win-x64", "70c46e6451798be9d052b700ce5dadccb75cf917f6bf0d6ed54344c856830cfb"),
        },
    )
    ```

    These can be mapped to a custom download URL, using `node_urls`

    ```python
    nodejs_repositories(
        node_version = "10.10.0",
        node_repositories = {"10.10.0-darwin_amd64": ("node-v10.10.0-darwin-x64.tar.gz", "node-v10.10.0-darwin-x64", "00b7a8426e076e9bf9d12ba2d571312e833fe962c70afafd10ad3682fdeeaa5e")},
        node_urls = ["https://mycorpproxy/mirror/node/v{version}/{filename}"],
    )
    ```

    A Mac client will try to download node from `https://mycorpproxy/mirror/node/v10.10.0/node-v10.10.0-darwin-x64.tar.gz`
    and expect that file to have sha256sum `00b7a8426e076e9bf9d12ba2d571312e833fe962c70afafd10ad3682fdeeaa5e`

    See the [the repositories documentation](repositories.html) for how to use the resulting repositories.

    ### Using a custom node.js.

    To avoid downloads, you can check in a vendored node.js binary or can build one from source.
    See [toolchains](./toolchains.md).

    Args:
        name: Unique name for the repository rule

        node_download_auth: Auth to use for all url requests.

            Example: { "type": "basic", "login": "<UserName>", "password": "<Password>" }

        node_repositories: Custom list of node repositories to use

            A dictionary mapping Node.js versions to sets of hosts and their corresponding (filename, strip_prefix, sha256) tuples.
            You should list a node binary for every platform users have, likely Mac, Windows, and Linux.

            By default, if this attribute has no items, we'll use a list of all public Node.js releases.

        node_urls: List of URLs to use to download Node.js.

            Each entry is a template for downloading a node distribution.

            The `{version}` parameter is substituted with the `node_version` attribute,
            and `{filename}` with the matching entry from the `node_repositories` attribute.

        node_version: The specific version of Node.js to install

        node_version_from_nvmrc: The .nvmrc file containing the version of Node.js to use.

            If set then the version found in the .nvmrc file is used instead of the one specified by node_version.

        include_headers: Set headers field in NodeInfo provided by this toolchain.

            This setting creates a dependency on a c++ toolchain.

        **kwargs: Additional parameters
    """
    use_nvmrc = kwargs.pop("use_nvmrc", None)
    if use_nvmrc:
        # buildifier: disable=print
        print("""\
WARNING: use_nvmrc attribute of node_repositories is deprecated; use node_version_from_nvmrc instead of use_nvmrc
""")
        node_version_from_nvmrc = use_nvmrc

    _nodejs_repositories(
        name = name,
        node_download_auth = node_download_auth,
        node_repositories = node_repositories,
        node_urls = node_urls,
        node_version = node_version,
        node_version_from_nvmrc = node_version_from_nvmrc,
        include_headers = include_headers,
        **kwargs
    )

def node_repositories(**kwargs):
    """Deprecated. Use nodejs_repositories instead.

    Args:
        **kwargs: Parameters to forward to nodejs_repositories rule.
    """

    # buildifier: disable=print
    print("""\
WARNING: node_repositories is deprecated; use nodejs_repositories instead.

If you are not calling node_repositories directly you may need to upgrade to rules_js 2.x to suppress this warning.
""")

    nodejs_repositories(**kwargs)

# Wrapper macro around everything above, this is the primary API
def nodejs_register_toolchains(name = DEFAULT_NODE_REPOSITORY, register = True, **kwargs):
    """Convenience macro for users which does typical setup.

    - create a repository for each built-in platform like "node16_linux_amd64" -
      this repository is lazily fetched when node is needed for that platform.
    - create a convenience repository for the host platform like "node16_host"
    - create a repository exposing toolchains for each platform like "node16_platforms"
    - register a toolchain pointing at each platform

    Users can avoid this macro and do these steps themselves, if they want more control.

    Args:
        name: base name for all created repos, like "node16"
        register: whether to call Bazel register_toolchains on the created toolchains.
            Should be True when used from a WORKSPACE file, and False used from bzlmod
            which has its own toolchain registration syntax.
        **kwargs: passed to each nodejs_repositories call
    """
    for platform in BUILT_IN_NODE_PLATFORMS:
        nodejs_repositories(
            name = name + "_" + platform,
            platform = platform,
            **kwargs
        )
        if register:
            native.register_toolchains(
                "@%s_toolchains//:%s_runtime_toolchain" % (name, platform),
                "@%s_toolchains//:%s_toolchain" % (name, platform),
            )

    nodejs_repo_host_os_alias(
        name = name,
        user_node_repository_name = name,
    )

    # For backwards compatibility, also provide it under the name with _host suffix.
    nodejs_repo_host_os_alias(
        name = name + "_host",
        user_node_repository_name = name,
    )

    nodejs_toolchains_repo(
        name = name + "_toolchains",
        user_node_repository_name = name,
    )

def rules_nodejs_dependencies():
    # This is a no-op, but we keep it around for backwards compatibility.
    return True
