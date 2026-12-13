# Standalone NixBSD checks

Use an x86_64 Linux host with KVM and a checkout of the NixBSD OpenBSD
branch. From the nix-openbsd root, run each VM separately.

```sh
bash ../nixbsd/scripts/smoke-test-openbsd-vm.sh
bash tests/nixbsd/run.sh ../nixbsd
nix build --impure -f tests/nixbsd --argstr nixbsd "$(realpath ../nixbsd)" auth
result/bin/test-openbsd-auth
```

The first command boots the base VM and checks that the Nix daemon runs a
build as an unprivileged user. The other checks extend that configuration
without loading nix-openbsd's system overlays.

- The Nix VM checks the local store and daemon, including a regular user,
  native C builds, PTYs, signed substitutions, Git, failure cleanup and GC.
  The server binds to host loopback. Only this VM allows HTTPS to the
  fixture at `10.0.2.2:18443` through PF. The test keys are public.
- The authentication VM checks SSH login and restart, `su`, password changes,
  and service credentials, environment, working directory and login limits.
  SSH forwarding uses loopback only.

Set `OPENBSD_VM_KEEP_TMP=1` to retain logs and `OPENBSD_VM_TIMEOUT` to change
the guest timeout in seconds. The extended Nix test defaults to 600 seconds,
the other tests to 300.
