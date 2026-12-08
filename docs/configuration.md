# Configure the native system

## Create a configuration

Inside the native VM or on a [supported image host](vm.md#hosts):

```sh
mkdir my-openbsd
cd my-openbsd
nix flake init -t github:iamanaws/nix-openbsd#native-system
```

Edit `configuration.nix` to choose packages, [networking](networking.md) and
[services](services.md). The template uses the reference disk layout. Set the
root [password file](installation.md#install-a-managed-system) at `/var/db/root.hash`
before activation, or configure your own wheel user with an SSH key. When
switching from the reference VM, replace its public root password.

Keep `flake.lock`. Run `nix flake update nix-openbsd` to update the project input.
In a Git checkout, add new configuration files before building.

Apply the configuration on OpenBSD:

```sh
doas nixos-rebuild switch --flake .#my-openbsd
```

With `/etc/nixos/configuration.nix`, run `doas nixos-rebuild switch`.

## Package profiles

Native systems include `rcctl` for service management and `man` for reading manual pages. The default profile also
provides `netstat`, `ping`, `route` and `traceroute`. To omit those four tools
from the system path, set `environment.defaultPackages` in `configuration.nix`.

```nix
{
  environment.defaultPackages = [ ];
}
```

The [minimal profile](../modules/profiles/minimal.nix) omits the default tools and manual pages.
You can import it by path or use the flake export `nix-openbsd.nixosModules.minimal`.
Both profiles include packages you add to `environment.systemPackages`.

## Programs that need writable, executable memory

Node.js 24 needs writable, executable memory for its JavaScript engine. On a
managed host, install the experimental package and opt in explicitly:

```nix
{ pkgs, ... }:
{
  environment.systemPackages = [ pkgs.nodejs ];
  security.wxneeded.enable = true;
}
```

The option adds `wxallowed` to the filesystems holding the Nix store and build
directory. Any user who can run a `WXNEEDED` executable there can use the
exception, including for a program they built. Store file permissions still
apply. [OpenBSD mount(8)](https://man.openbsd.org/mount.8#wxallowed)

On an existing managed installation, run `nixos-rebuild boot` and reboot to apply the
mount options. If you build Node locally from source for the first time, enable
the policy and reboot **before** adding the package. A cached Node or an
[opted-in remote builder](vm.md#temporary-builder) lets you do both in one rebuild.

## Build images

The template exports `native-system-image` (QCOW2) and `native-raw-image`
(`disk.img`) on the supported hosts. Set `rootSize` in `flake.nix` to choose the
root filesystem size; the template uses `"4g"`. This sets the size of a new
image. Existing disks retain their size. Choose a larger root for local builds
or many retained generations. Package evaluation can fetch additional sources
and compiler inputs beyond the initial image.

To install onto another disk, build the [installer USB](installation.md#install-a-managed-system).
The image variant is `system.build.images.raw-installer`.

For a new disk, generate a disk ID (DUID) on the build host:

```sh
od -An -N8 -tx1 /dev/urandom | tr -d ' \n'
```

For a plain root, use the same value for both devices. For an encrypted
installation, run the command twice. Use the first value for root (`.a`) and
the second for EFI (`.i`). The installer writes both IDs to the disklabels.

A plain layout looks like this:

```nix
{ lib, ... }:
{
  fileSystems."/".device = lib.mkForce "0123456789abcdef.a";
  fileSystems."/boot/efi".device = lib.mkForce "0123456789abcdef.i";
}
```

`lib.mkNativeImages` writes the same DUID into the image's disklabel. Root and
EFI mounts then follow that disk when device numbering changes. Keep the ID
when rebuilding images for that disk; disks attached together need distinct
IDs. When updating an installed system, use its existing DUID from `disklabel`.
The template keeps the reference VM's device paths until these settings are
uncommented.

In the reference VM, run `nixos-rebuild build --flake .#my-openbsd`. On the
image host, use the same configuration and lock file to copy the closure:

```sh
system_path=$(nix eval --raw .#nixosConfigurations.my-openbsd.config.system.build.toplevel.outPath)
nix copy --no-check-sigs \
  --from 'ssh://bestie@127.0.0.1:2222?remote-program=/run/current-system/sw/bin/nix-store' \
  "$system_path"
nix build .#native-raw-image -o result-raw
nix build .#native-system-image -o result-image
```

`--no-check-sigs` permits this copy of your own unsigned build. Image assembly
uses the copied closure or a binary cache; it does not build OpenBSD packages on
the host. macOS uses a matching Linux builder as described in the
[host requirements](vm.md#hosts). Before booting a raw copy, follow the
[random-seed instructions](vm.md#raw-disk-export).

For an existing configuration, `lib.mkNativeImages` takes the result of
`lib.mkNativeSystem`, a host `system` and an optional `rootSize` (default `"4g"`).
It returns `image`, `rawImage`, `installSet` and `rawInstaller`.
Set `rootSize = null` to size the root filesystem from its contents.
Installed disks use [offline expansion](vm.md#disk-expansion).

Images use the reference VM's serial console by default. For a keyboard and
display, uncomment this setting in `configuration.nix`, then rebuild the system
and images:

```nix
{ lib, ... }:
{
  boot.loader.stand-openbsd.console = lib.mkForce "pc0";
}
```

This selects the boot console and enables OpenBSD's standard virtual terminals
in [`/etc/ttys`](https://man.openbsd.org/OpenBSD-8.0/ttys.5). Use `"com0"` for
serial boot output and login. Console changes require a reboot. Boot selection
and rollback use each generation's console setting.

## Update

After the first boot, run from your configuration directory:

```sh
nixos-rebuild build --flake .#my-openbsd
```

As root:

```sh
nixos-rebuild dry-activate --flake .#my-openbsd
nixos-rebuild switch --flake .#my-openbsd
```

| Action | Effect |
| --- | --- |
| `build` | Builds the system without activation. |
| `dry-activate` | Checks and previews changes. |
| `test` | Applies for the current boot. |
| `switch` | Applies live changes and selects the generation for the next boot. |
| `boot` | Selects for the next boot without changing the running system. |

Activation requires root. Use `--store-path PATH` for an existing build.
For the reference demo, `nix build .#native-system` in the project checkout
produces a generation at `./result`.

To build and switch from another machine, use the SSH host that runs OpenBSD:

```sh
nix run --inputs-from . nix-openbsd#nixos-rebuild -- switch --flake .#my-openbsd \
  --build-host alice@my-openbsd --target-host alice@my-openbsd --sudo
```

`--build-host` runs the build on that host. `--target-host` copies the result
and runs the selected action there. Either host defaults to the local machine. Use
`--store-path ./result` with just `--target-host` to deploy an existing
build. Importing an unsigned build requires a trusted Nix user on the
receiving machine. `--sudo` uses `doas` for activation.

A service change takes effect with `nixos-rebuild switch`. The switcher starts
new services, stops removed services and applies changes in rc.d order.
It leaves manually stopped daemons stopped. Changes to packages and ordinary
files under `/etc` take effect during activation.

| Change | What `switch` does |
| --- | --- |
| SSH configuration | Checks the new file with `sshd -t` and reloads the listener. Existing sessions stay connected. |
| Cron and maintenance jobs | Checks the schedules when `cronctl` is available and reloads cron. Existing `@reboot` jobs run only at boot. |
| `ntpd`, `httpd`, `relayd` and `smtpd` | Checks the new configuration before restarting the daemon. |
| nginx | Checks the configuration with `nginx -t`, then reloads when `services.nginx.enableReload` is enabled or restarts otherwise. |
| DNS | Updates resolvd’s input file. Checks the unwind configuration before reloading it. |
| Networking | Applies address and route changes, loads PF rules and replaces managed IPsec flows. |
| Logging and rotation | Restarts syslogd when its configuration changes. Checks rotation rules with `newsyslog -n` while syslogd keeps running. |
| Doas | Checks rules with `doas -C` and updates the privileged wrappers. |
| Other rc services | Restarts a running daemon when its command, flags or configuration changes. Reruns changed one-shot services. |

`switch` applies service changes immediately. A new kernel, init, boot console
or automatic mount configuration takes effect when you reboot. For changes
that cannot be applied safely to the running system, such as raising
`kern.securelevel`, `switch` stops before activation or a boot entry update.
Use `nixos-rebuild boot` with the same configuration, then reboot.

Log files and [service directories](services.md#service-directories) are prepared
at boot and activation without truncating existing contents.

## Rollback and recovery

As root:

```sh
nixos-rebuild list-generations
nixos-rebuild switch --rollback
```

Use `nixos-rebuild boot --rollback` for rollback at the next reboot.
To choose a specific generation, replace `--rollback` with
`--store-path /nix/var/nix/profiles/system-N-link`.
After a temporary `test`, return to the selected profile with:

```sh
nixos-rebuild test --store-path /nix/var/nix/profiles/system
```

For `switch` and `boot`, a successful build is selected in the system profile
before activation starts. If activation fails, the profile can point to the
new generation while the old one is still running. Failed live updates
attempt to restore the previous configuration and services.
Logs are in `/var/log/openbsd-system.log`. Rollback restores packages and
configuration, not application data.

If a selection cannot boot, choose a retained generation at the VM's `boot>`
prompt, using its store path:

```text
set init /nix/store/GENERATION/bin/activate-init-native
boot /nix/store/GENERATION/kernel
```

This affects one boot. After login, select it permanently with
`nixos-rebuild boot --store-path /nix/var/nix/profiles/system-N-link`.
Boot files live in `/boot/nixos/N.conf`; record a working generation's path
before testing boot changes.
