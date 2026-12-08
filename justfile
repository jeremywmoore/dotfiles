_dotfiles := justfile_directory()

# Show available recipes
default:
    @just --list

# Bump input pins (flake.lock), apply, and offer to restart services
upgrade: bump apply restart

# Offer to restart running services that `apply` leaves on the old version
restart:
    #!/usr/bin/env bash
    set -euo pipefail
    # Rex goes last: restarting it can end the session this runs in.
    # systemd still finishes the restart if this shell dies.
    for unit in amp rex; do
        systemctl --user is-active --quiet "$unit" 2>/dev/null || continue
        [ -t 0 ] || { echo "$unit: not restarted (no terminal to ask)."; continue; }
        read -rp "Restart $unit? It ends every running $unit session. [y/N] " answer
        if [[ $answer == [yY]* ]]; then
            systemctl --user restart "$unit"
        else
            echo "$unit: kept running. Restart later with: systemctl --user restart $unit"
        fi
    done

# Bump input pins only (no rebuild yet)
bump:
    nix flake update --flake {{ _dotfiles }}

# Apply current flake.nix selection without bumping pins
apply:
    DOTFILES_DIR={{ _dotfiles }} home-manager switch --impure --flake {{ _dotfiles }}#default

# Bump only one input (e.g. `just bump-input nixpkgs`)
bump-input input:
    nix flake update --flake {{ _dotfiles }} {{ input }}

# Show home-manager generations, newest first
list:
    home-manager generations

# Show every installed tool with its resolved name-version
packages:
    @for b in ~/.nix-profile/bin/*; do realpath "$b"; done \
        | sed 's|/bin/.*||' \
        | sort -u \
        | sed 's|^/nix/store/[a-z0-9]\{32\}-||'

# Show what changed between current and previous generation
diff:
    nix store diff-closures \
        "$(home-manager generations | sed -n 2p | awk '{print $7}')" \
        "$(home-manager generations | sed -n 1p | awk '{print $7}')"

# Roll back to the previous generation
rollback:
    "$(home-manager generations | sed -n 2p | awk '{print $7}')/activate"

# Verify the flake evaluates cleanly
check:
    DOTFILES_DIR={{ _dotfiles }} nix build --impure --no-link \
        '{{ _dotfiles }}#homeConfigurations.default.activationPackage'

# Open home.nix in $EDITOR
edit:
    ${EDITOR:-vi} {{ _dotfiles }}/home.nix

# Drop old generations and unreferenced store paths
gc:
    home-manager expire-generations now
    nix-collect-garbage
