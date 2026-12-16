{ pkgs, pythonTarget }:
pkgs.treefmt.withConfig {
  runtimeInputs = with pkgs; [
    git
    nixfmt
    ruff
  ];
  settings = {
    tree-root-file = "flake.nix";
    walk = "git";
    on-unmatched = "info";
    formatter = {
      nix = {
        command = "nixfmt";
        includes = [ "*.nix" ];
      };
      imports = {
        command = "ruff";
        options = [
          "check"
          "--no-cache"
          "--select"
          "I"
          "--fix-only"
          "--target-version"
          pythonTarget
        ];
        includes = [ "*.py" ];
        priority = 1;
      };
      python = {
        command = "ruff";
        options = [
          "format"
          "--no-cache"
          "--target-version"
          pythonTarget
          "--line-length"
          "120"
        ];
        includes = [ "*.py" ];
        priority = 2;
      };
    };
  };
}
