{
  description = "Zua: a small Lua-inspired language, compiler and bytecode VM in MoonBit";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    moonbit.url = "github:moonbit-community/moonbit-overlay";
    moonbit.inputs.nixpkgs.follows = "nixpkgs";
  };

  # `nix develop` provides everything the Makefile needs. zua-docs builds its
  # playground runtime from this shell too, so both use one pinned toolchain.
  outputs = { nixpkgs, moonbit, ... }: {
    devShells = nixpkgs.lib.mapAttrs (system: toolchains:
      let pkgs = nixpkgs.legacyPackages.${system};
      in {
        default = pkgs.mkShell {
          packages = [ toolchains.latest pkgs.gnumake pkgs.python3 ];
        };
      }) moonbit.packages;
  };
}
