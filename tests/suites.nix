# Keep the runner's catalogue independent of the flake and its native builds.
let
  fixture =
    runner: name: options:
    let
      configuration = ./${name};
    in
    {
      inherit runner name configuration;
      needsBase = true;
      target = { flake, ... }: (import configuration { inherit flake; }).all;
    }
    // options;
  guest = fixture "guest";
  network =
    name: description: links:
    fixture "network" name { inherit description links; };
  bootPhases = [
    "install"
    "a"
    "b"
  ];
  recoveryPhases = bootPhases ++ [
    "rollback"
    "recovery"
  ];
  service = name: description: {
    inherit name description;
    runner = "generation";
    needsBase = true;
    phases = recoveryPhases;
    scripts = [
      "service_checks.py"
      "${name}-check.py"
    ];
    target = { flake, ... }: (import ./generations/${name}-fixtures.nix { inherit flake; }).all;
  };
  native = name: description: flags: {
    inherit name description flags;
    runner = "native";
    allowToolchain = builtins.elem name [
      "native"
      "toolchain"
    ];
    group = if name == "native" then "extended" else "focused";
    timeout = 86400;
  };
  suites = [
    {
      name = "local";
      description = "Local unit tests and configuration evaluation";
      runner = "local";
    }
    (native "native" "Native bootstrap, toolchain, C++ and Nix validation (slow)" [ "--all" ])
    {
      name = "base";
      description = "Base VM service and network startup checks";
      runner = "base";
    }
    {
      name = "packages";
      description = "Native package consumers and package regression checks";
      runner = "packages";
      target = { pkgs, selectedChecks, ... }: pkgs.linkFarm "openbsd-package-test-results" selectedChecks;
    }
    {
      name = "go";
      description = "Native Go standard tests, cgo, shfmt and regular-user builds";
      runner = "guest";
      user = "bestie";
      target = { pkgs, ... }: (import ./go { inherit pkgs; }).all;
    }
    (network "dhcp" "Native DHCP leases, DNS updates, carrier recovery and reboot persistence" [
      "vio1"
    ])
    (network "slaac" "Native IPv6 SLAAC, lifetimes, DNS updates, static exclusions and recovery" [
      "vio1"
      "vio2"
    ])
    {
      name = "vm";
      description = "Fresh native VM, cache downloads and restart";
      runner = "vm";
      needsBase = true;
    }
    {
      name = "workflow";
      description = "Regular-user builds, personal configuration and live rollback";
      runner = "vm";
      needsBase = true;
      flags = [ "--system-workflow" ];
    }
    {
      name = "generations";
      description = "HTTP, cron, NTP, directories, failure recovery and boot recovery";
      runner = "generation";
      needsBase = true;
      phases = recoveryPhases;
      scripts = [
        "../assertions.sh"
        "live-check.sh"
        "cron-check.sh"
        "ntpd-check.sh"
        "ssh-check.sh"
        "routing-check.sh"
      ];
      target = { flake, ... }: (import ./generations/fixtures.nix { inherit flake; }).all;
    }
    (service "dns" "DNS updates, failure recovery, cache preservation and boot recovery")
    (service "logging" "Log delivery, rotation, live updates, failure recovery and boot recovery")
    (service "doas" "Native privilege management, authentication and configuration rollback")
    (service "mail" "Local delivery, cron output, persistent queues and configuration rollback")
    (service "maintenance" "OpenBSD daily, weekly and monthly scripts, reports and local configuration")
    {
      name = "cron-fallback";
      description = "Automatic cron reload, rollback and reboot without cronctl";
      runner = "generation";
      needsBase = true;
      phases = bootPhases;
      scripts = [ "cron-check.sh" ];
      target =
        { flake, ... }:
        (import ./generations/fixtures.nix {
          inherit flake;
          withCronctl = false;
        }).all;
    }
    (network "network" "Native IPv4/IPv6 forwarding, PF, BGP and IPsec recovery" [ "vio1" ])
    (guest "isolation" {
      description = "Nix sandbox filesystem/network isolation, compiler consumers and lifecycle cleanup";
      timeout = 7200;
      managedPhases = [
        "live"
        "boot-b"
        "boot-rollback"
      ];
    })
    (guest "sandbox-packages" {
      description = "Fresh Nixpkgs package builds and consumers through the sandboxed daemon";
      workflows = true;
      group = "extended";
      target =
        { flake, workflowsOnly, ... }: (import ./sandbox-packages { inherit flake workflowsOnly; }).all;
    })
    (guest "sandbox-nix" {
      description = "Fresh Nix internal builds followed by runtime, PTY, isolation and package checks";
      group = "extended";
      timeout = 86400;
    })
    (native "bootstrap" "Focused native bootstrap and package builds" [ ])
    (native "toolchain" "Focused LLVM, Clang and LLD checks (slow)" [ "--toolchain" ])
    (native "cxx" "Focused libc++ and libc++abi suites (slow)" [ "--cxx" ])
    (native "nix" "Focused native Nix CLI and daemon checks" [ "--nix" ])
  ];
  manifest = map (
    suite:
    (builtins.removeAttrs suite [
      "target"
      "configuration"
      "needsBase"
    ])
    // {
      fixtures =
        (if suite.needsBase or false then [ "base" ] else [ ])
        ++ (if suite ? target then [ suite.name ] else [ ]);
    }
  ) suites;
in
{
  inherit manifest;
  # These checks evaluate without building the suites' native fixtures.
  configurations = [
    ./base
    ./security
    ./mail
    ./maintenance
    ./vm/images.nix
  ]
  ++ map (suite: suite.configuration) (builtins.filter (suite: suite ? configuration) suites);
  manifestFile = pkgs: pkgs.writeText "suites.json" (builtins.toJSON manifest);
  targets =
    args:
    builtins.listToAttrs (
      map (suite: {
        inherit (suite) name;
        value = suite.target args;
      }) (builtins.filter (suite: suite ? target) suites)
    );
}
