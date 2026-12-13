# NixBSD fixes for review

The three patches below apply independently to [NixBSD `fa821ab`](https://github.com/nix-community/nixbsd/tree/fa821ab6c2a09dfb0411cbe52df25fe878b0f8b4).
The local adapters remain active in nix-openbsd.

| Patch | Change | Adapter to retire after updating the pin |
| --- | --- | --- |
| [version-revision.patch](version-revision.patch) | Substitute known installer revisions and preserve unknown ones. | Version wrapper in [nixpkgs.nix](../../modules/system/nixpkgs.nix). |
| [rc-dev-db.patch](rc-dev-db.patch) | Create `/var/run`; leave `dev.db` to `dev_mkdb` on OpenBSD. | Rc substitution in [openbsd.nix](../../modules/system/openbsd.nix). |
| [rc-start-failure.patch](rc-start-failure.patch) | Return startup errors before `postStart` on OpenBSD. | Network `rc_start` override in [openbsd.nix](../../modules/system/openbsd.nix). |

With Nix, Git, Bash and Python 3, run from the project root:

```sh
python3 tests/upstream/nixbsd.py
```

Checks patch a temporary source copy and test both BSD version substitutions,
directory creation and startup status. Each fails before patching and passes
afterward. They build no packages or modify repository files.

Before retiring adapters, validate FreeBSD evaluation and OpenBSD boot,
service startup and shutdown with the updated pin. Submit patches separately.

## Candidates for later NixBSD work

Compare the [OpenBSD fork](https://github.com/iamanaws/nixbsd/tree/openbsd)
with upstream before moving any of these. Keep the OpenBSD changes scoped
to that platform and check FreeBSD base, extra, netboot and a jail at each step.

With Nixpkgs `7d4b60cc1654` and `aa994752b268`, the FreeBSD base, extra,
netboot and a simple nginx jail evaluated successfully. Two examples failed
on both pins. FreeBSD lacks `xfce4-session` for `graphical`, and the Immich
example in `freebsd-jails` still uses the removed `pgvecto-rs` extension.
Test a minimal jail separately and boot FreeBSD before upstreaming.

| Area | Candidate and regression check |
| --- | --- |
| [Activation](../../modules/system/nixpkgs.nix) | Use the configured root device, including DUIDs, for fsck and remount. Check that fsck runs once and mount helpers are on PATH. |
| [Login and accounts](../../modules/system/openbsd.nix) | Follow the selected serial or video console for getty. Preserve locked accounts, install shells before building the password database and propagate wrapper failures. |
| [Startup](../../overlays/nixbsd.nix) | Exercise missing netstart and PF rules, optional daemons and recovery tools, and OpenBSD's sysctl flags. |
| [Networking](../../modules/system/openbsd.nix) | Check MTU, IPv6 address priority, default routes, duplicate address detection and dhcpcd process matching before starting services. |
| [Images](../../vm/native.nix) | Derive device ownership from the target release, avoid extra disk copies and test sparse images. Isolate the OpenBSD disklabel changes from FreeBSD image tools. |
| Trust store | Test the standard certificate path in a temporary builder with a real TLS client. |

Keep release and errata selection, the native bootstrap, deployment policy
and the [extended VM fixtures](../../tests/nixbsd/README.md) in nix-openbsd.
