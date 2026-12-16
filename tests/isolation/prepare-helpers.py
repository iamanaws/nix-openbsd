"""Extract the patched Nix methods used by the native regression tests."""

import re
import sys
from pathlib import Path


def added_file(patch, name):
    section = re.search(
        r"\+\+\+ b/" + re.escape(name) + r"\n@@[^\n]*\n"
        r"(.*?)(?=\n--- |\Z)",
        patch,
        re.DOTALL,
    )
    if section is None:
        raise ValueError(f"sandbox patch is missing {name}")
    return "\n".join(line[1:] for line in section.group(1).splitlines() if line.startswith("+")) + "\n"


def policies(template, sandbox, builder, pty):
    start = builder.index("Pid cleanup = startProcess([&] {") + len("Pid cleanup = startProcess([&] {")
    caller = builder[start : builder.index("\n            });", start)]
    caller = re.sub(r"\buid\b", "buildUser->getUID()", caller)
    caller = re.sub(r"\bgid\b", "buildUser->getGID()", caller)
    caller = caller.replace(
        "cleanupOpenBSDSysVIPC(buildUser->getUID());", "createOwnedIPC();\ncleanupOpenBSDSysVIPC(buildUser->getUID());"
    )
    caller = caller.replace("_exit(0);", "checkCleanup();\n_exit(0);")
    start = builder.index("        if (!live) {")
    transaction = builder[start : builder.index("\n        // Signal as the build UID", start)]
    transaction = re.sub(r"\buid\b", "buildUser->getUID()", transaction)
    transaction = re.sub(r"\bgid\b", "buildUser->getGID()", transaction)
    start = builder.index("void ChrootOpenBSDDerivationBuilder::killSandbox(bool)")
    cleanup = builder[builder.index("{", start) + 1 : builder.index("\n}", start)]
    transaction = cleanup.replace(
        "stopBuildUser(buildUser->getUID(), buildUser->getGID());", "([&] {\n" + transaction + "\n})();"
    )
    pty = pty[pty.index("void UnixDerivationBuilderImpl::runChild(") :]
    start = pty.index("pid_t child = fork();")
    supervisor = pty[start : pty.index("\n#endif", start)]
    supervisor = supervisor.replace("int status;", "challenge();\nint status;")
    supervisor = supervisor.replace("fork()", "workerFork()")
    state = re.search(r"^    bool supervised = false;$", pty, re.MULTILINE)
    policy = re.search(
        r'    if \(pledge\("stdio exec", nullptr\) == -1\)\n'
        r'\s+throw SysError\("restricting OpenBSD builder launcher"\);',
        pty,
    )
    if state is None or policy is None:
        raise ValueError("builder source is missing the OpenBSD launcher or supervisor")
    policy = policy.group().replace("pledge(", "policyPledge(")
    start = pty.index("    } catch (...) {\n        handleChildException(sendException);")
    catch = pty[start : pty.index("\n}", start)]
    descriptors = Path("unix/file-descriptor.cc").read_text()
    start = descriptors.index("void unix::closeExtraFDs()")
    descriptors = descriptors[start : descriptors.index("\nvoid closeOnExec(", start)]
    descriptors = descriptors.replace("closefrom(", "descriptorClosefrom(")

    Path("nix/util").mkdir(parents=True)
    Path("nix/util/error.hh").write_text("""#pragma once
#include <stdexcept>
namespace nix {
using Error = std::runtime_error;
using SysError = std::runtime_error;
}
""")
    for name in ["sysv-ipc.cc", "sysv-ipc.hh"]:
        code = added_file(sandbox, "openbsd/build/" + name)
        if name.endswith(".cc"):
            code = "extern int policyUnveil(const char *, const char *);\n" + code
            code = code.replace("unveil(", "policyUnveil(")
        Path(name).write_text(code)
    source = template.replace("// SUPERVISOR", supervisor)
    source = source.replace("// IPC_CALLER", caller)
    source = source.replace("// IPC_TRANSACTION", transaction)
    source = source.replace("// CHILD_CATCH", catch)
    source = source.replace("// SUPERVISION_STATE", state.group())
    source = source.replace("// LAUNCHER_POLICY", policy)
    source = source.replace("// CLOSE_EXTRA_FDS", descriptors)
    source = source.replace('if (unveil("/", "")', 'if (policyUnveil("/", "")')
    source = source.replace("|| unveil(nullptr, nullptr)", "|| policyUnveil(nullptr, nullptr)")
    Path("helper-policies.cc").write_text(source)


def cleanup(template, code, base):
    start = code.index("void ChrootOpenBSDDerivationBuilder::cleanupBuild(bool force)")
    code = code[start : code.index("\n} // namespace nix", start)]
    start = base.index("void UnixDerivationBuilderImpl::cleanupBuild(bool force)")
    base = base[start : base.index("\nStorePath UnixDerivationBuilderImpl::makeFallbackPath(", start)]
    return template.replace("// BASE_CLEANUP", base).replace("// OPENBSD_CLEANUP", code)


def flags(template, code):
    start = code.index("void ChrootOpenBSDDerivationBuilder::recoverChroot()")
    recovery = code[start : code.index("void ChrootOpenBSDDerivationBuilder::cleanupBuild(", start)]
    start = code.index("static void clearBuildFileFlags(")
    code = code[start : code.index("void ChrootOpenBSDDerivationBuilder::stopBuildUser(", start)]
    code = code.replace("chflagsat(", "probeChflagsat(")
    return template.replace("// FILE_FLAGS", code).replace("// RECOVERY", recovery)


def kill_user(template):
    code = Path("unix/processes.cc").read_text()
    start = code.index("void killUser(uid_t uid)")
    code = code[start : code.index("\n//////////////////////////////////////////////////////////////////////", start)]
    code = code.replace("if (kill(-1, SIGKILL)", "if (probeKill(-1, SIGKILL)")
    code = code.replace("pledge(", "probePledge(")
    return template.replace("// KILL_USER", code)


if __name__ == "__main__":
    templates, patch = map(Path, sys.argv[1:])
    sandbox = patch.read_text()
    builder = added_file(sandbox, "openbsd/build/openbsd-derivation-builder.cc")
    unix = Path("unix/build/unix-derivation-builder.cc").read_text()
    policies((templates / "helper-policies.cc").read_text(), sandbox, builder, unix)
    Path("build-dir-cleanup.cc").write_text(cleanup((templates / "build-dir-cleanup.cc").read_text(), builder, unix))
    Path("file-flags.cc").write_text(flags((templates / "file-flags.cc").read_text(), builder))
    Path("kill-user.cc").write_text(kill_user((templates / "kill-user.cc").read_text()))
