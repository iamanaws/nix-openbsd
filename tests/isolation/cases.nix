[
  {
    name = "helper-policies";
    prefix = "";
    result = "focusedHelperUnveilAndPledgeCompatibility";
    timeout = 15;
    cases = [
      "pty-success"
      "pty-exit"
      "pty-signal"
      "pty-output"
      "pty-interrupt"
      "pty-paths"
      "pty-lock"
      "pty-fds"
      "pty-pledge-drain"
      "ipc-cleanup"
      "ipc-paths"
      "ipc-lock"
      "ipc-fds"
      "unveil-lock-only"
      "unveil-empty"
      "unveil-fds"
      "unveil-fork"
      "pty-fail-rule"
      "pty-fail-lock"
      "pty-prelocked"
      "pty-highfd"
      "ipc-fail-rule"
      "ipc-fail-lock"
      "ipc-prelocked"
      "ipc-highfd"
      "ipc-flags-failure"
      "unveil-mutations"
      "unveil-inherited-rule"
      "drain-pledged"
      "drain-attributes"
      "launcher-success"
      "launcher-missing"
      "launcher-open"
      "launcher-socket"
      "launcher-fork"
      "launcher-denied"
      "launcher-format"
      "launcher-interpreter"
      "launcher-too-large"
      "launcher-pledge-failure"
      "launcher-payload"
      "launcher-script"
      "launcher-exit"
      "launcher-signal"
      "launcher-output"
      "pty-fork-failure"
      "pty-builtin"
      "fds-ordinary"
      "fds-soft-limit"
      "fds-hard-limit"
      "fds-empty"
      "fds-chroot"
      "fds-exec"
      "fds-interrupted"
      "fds-closed-stdin"
    ];
  }
  {
    name = "build-dir-cleanup";
    prefix = "cleanup-";
    result = "focusedFailedBuildDirectoryCleanup";
    timeout = 15;
    cases = [
      "keep"
      "symlink-file"
      "symlink-directory"
      "symlink-original"
      "replaced-directory"
      "regular-file"
      "missing"
      "dangling"
      "force"
      "disabled"
      "builtin"
      "unopened"
      "stop-first"
      "stop-failure"
    ];
  }
  {
    name = "file-flags";
    prefix = "flags-";
    result = "focusedBuildFileFlags";
    timeout = 15;
    cases = [
      "immutable"
      "append"
      "nodump"
      "directory-immutable"
      "directory-append"
      "symlink"
      "symlink-directory"
      "dangling"
      "fifo"
      "hardlinks"
      "foreign-input"
      "inactive"
      "root-symlink"
      "clear-error"
      "recover-current-user"
      "recover-other-user"
      "recover-busy"
      "recover-parent-owner"
      "recover-parent-mode"
      "recover-root-owner"
      "recover-root-mode"
      "recover-unknown-group"
      "recover-shared-group"
      "recover-root-symlink"
      "recover-parent-symlink"
      "recover-stop-error"
      "recover-clear-error"
      "recover-missing-parent"
      "recover-missing-root"
      "recover-incomplete"
    ];
  }
  {
    name = "kill-user";
    prefix = "kill-user-";
    result = "focusedProcessKillHelper";
    timeout = 20;
    cases = [
      "ordinary"
      "empty"
      "detached"
      "stopped"
      "high-fds"
      "open"
      "socket"
      "pledge-failure"
      "interrupted"
      "kill-error"
    ];
  }
]
