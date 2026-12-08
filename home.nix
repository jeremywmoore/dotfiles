{ config, lib, pkgs, inputs, ... }:
let
  inherit (pkgs.stdenv.hostPlatform) system;

  # Links point at the checkout, not the store, so edits in $HOME are repo
  # edits and take effect without a switch.
  dotfiles = builtins.getEnv "DOTFILES_DIR";

  # Sends URLs to the opener daemon on the laptop through ~/.opener.sock,
  # which the opener-bridge service below serves. See
  # https://github.com/superbrothers/opener.
  xdg-open = pkgs.writeShellApplication {
    name = "xdg-open";
    runtimeInputs = [ pkgs.socat ];
    text = ''
      # opener-bridge owns the socket. Never remove it here: a failed send
      # can be a blip in the Rex forward, and deleting a live socket would
      # strand the bridge until it restarts.
      sock="$HOME/.opener.sock"
      if [ -S "$sock" ] && printf '%s\n' "$*" | socat - "UNIX-CONNECT:$sock" 2>/dev/null; then
        exit 0
      fi
      printf 'opener: could not reach the laptop (is opener-bridge running and the Rex forward up?). Open this by hand: %s\n' "$*" >&2
      exit 1
    '';
  };
  # Directories the Amp runner serves. It starts in the first one that
  # exists, which is the default for new threads, and adds the rest once
  # it's listening. Missing ones are skipped, so hosts without /opt/ngrok
  # still get a runner.
  ampRunnerDirs = [ "/opt/ngrok" dotfiles ];
  amp-runner = pkgs.writeShellApplication {
    name = "amp-runner";
    runtimeInputs = [ pkgs.amp-cli pkgs.coreutils ];
    text = ''
      runner_id="$1"
      dirs=()
      for d in ${lib.escapeShellArgs ampRunnerDirs}; do
        [ -d "$d" ] && dirs+=("$(realpath "$d")")
      done
      if [ ''${#dirs[@]} -eq 0 ]; then
        echo "amp-runner: none of ${lib.concatStringsSep " " ampRunnerDirs} exist" >&2
        exit 1
      fi
      cd "''${dirs[0]}"
      extra=("''${dirs[@]:1}")

      # `dirs add` fails until the runner's control socket is up, and
      # errors on the runner's own directory, hence the retry and the slice.
      if [ ''${#extra[@]} -gt 0 ]; then
        (
          for _ in $(seq 60); do
            amp runner dirs add --runner-id "$runner_id" "''${extra[@]}" >/dev/null 2>&1 && exit 0
            sleep 1
          done
          echo "amp-runner: could not add ''${extra[*]}; run amp runner dirs add by hand" >&2
        ) &
      fi

      exec amp --no-tui --runner-id "$runner_id" --no-notifications --no-color
    '';
  };

  homeSrc = ./home;
  homeFiles = map
    (f: lib.removePrefix "${toString homeSrc}/" (toString f))
    (lib.filesystem.listFilesRecursive homeSrc);
in
{
  assertions = [{
    assertion = dotfiles != "";
    message = "Set DOTFILES_DIR to the checkout. install.sh and `just apply` set it.";
  }];

  home.username = builtins.getEnv "USER";
  home.homeDirectory = builtins.getEnv "HOME";
  home.stateVersion = "26.05";

  programs.home-manager.enable = true;

  home.packages = with pkgs; [
    amp-cli          # amp
    claude-code
    delta            # syntax-highlighting pager for diffs
    jq
    jujutsu          # jj
    just
    tmux
    # zellij         # disabled; sessions are moving to rex
    starship
    inputs.jj-domino.packages.${system}.default
    inputs.interactive-nix-search.packages.${system}.default
  ] ++ lib.optionals pkgs.stdenv.hostPlatform.isLinux [
    xdg-open
  ];

  # force replaces the plain symlinks that older installs made.
  home.file = lib.genAttrs homeFiles (f: {
    source = config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/${f}";
    force = true;
  });

  programs.rex.enable = true;
  # The server is a systemd user service. On macOS the Rex app runs it.
  services.rex.enable = pkgs.stdenv.hostPlatform.isLinux;

  # Bridges ~/.opener.sock (what xdg-open writes to) to a TCP port that a
  # Rex reverse forward carries to the opener daemon on the laptop:
  #   rex -S <devbox> forward new -s opener -R 127.0.0.1:62222:127.0.0.1:62222
  # The laptop runs a second opener with `network: tcp` and
  # `address: 127.0.0.1:62222`. An `ssh -R` of the socket would fight Rex's
  # own SSH connection over it, so ssh config must not forward it.
  systemd.user.services.opener-bridge = lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
    Unit.Description = "opener socket bridge to the Rex reverse forward";
    Service = {
      ExecStart = "${pkgs.socat}/bin/socat UNIX-LISTEN:%h/.opener.sock,fork,unlink-early,mode=600 TCP:127.0.0.1:62222";
      Restart = "always";
      RestartSec = 2;
      # socat exits 143 on SIGTERM; a normal stop is not a failure.
      SuccessExitStatus = 143;
    };
    Install.WantedBy = [ "default.target" ];
  };

  # Headless Amp: `amp --no-tui` serves threads that ampcode.com starts on
  # this machine, in the directories listed in ampRunnerDirs above. Serve
  # more ad hoc with `amp runner dirs add`; the runner remembers them across
  # restarts. Needs a prior `amp login`.
  systemd.user.services.amp = lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
    Unit = {
      Description = "Amp headless runner";
      After = [ "network-online.target" ];
      # A restart ends every thread the runner is serving, so a switch
      # leaves a running one alone (like rex). Restart it by hand after an
      # upgrade.
      X-SwitchMethod = "keep-old";
    };
    Service = {
      # %H is the hostname, so `--executor runner:<host>` targets this box
      # instead of the random UUID Amp picks by default.
      ExecStart = "${amp-runner}/bin/amp-runner %H";
      # Threads run shell commands, so give them the user's tools rather
      # than systemd's bare PATH.
      Environment = [
        "PATH=%h/.nix-profile/bin:/nix/var/nix/profiles/default/bin:/usr/local/bin:/usr/bin:/bin"
        "BROWSER=xdg-open"
      ];
      Restart = "on-failure";
      RestartSec = 5;
    };
    Install.WantedBy = [ "default.target" ];
  };

  # Amp's self-updater can't replace a store path, and an update outside
  # Nix would drift from flake.lock, so turn it off (this also stops the
  # runner's auto-update). Amp writes settings.json itself (`amp mcp add`
  # and friends, sometimes with secrets), so pin this one key instead of
  # linking the file from this public repo.
  home.activation.ampDisableUpdates = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    run ${pkgs.writeShellApplication {
      name = "amp-disable-updates";
      runtimeInputs = [ pkgs.jq pkgs.coreutils ];
      text = ''
        settings="$HOME/.config/amp/settings.json"
        mkdir -p "$(dirname "$settings")"
        [ -s "$settings" ] || echo '{}' > "$settings"
        if [ "$(jq -r '."amp.updates.mode"' "$settings")" != disabled ]; then
          jq '."amp.updates.mode" = "disabled"' "$settings" > "$settings.tmp"
          mv "$settings.tmp" "$settings"
        fi
      '';
    }}/bin/amp-disable-updates
  '';

  # The Rex SSH guard needs this. home-manager then owns ~/.ssh/config.
  programs.ssh = {
    enable = true;
    enableDefaultConfig = false;
  };
}
