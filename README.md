# dotfiles

Personal toolchain + config as one home-manager flake, set up via
`install.sh`. Public; no secrets.

## Install

```sh
git clone git@github.com:jeremywmoore/dotfiles.git ~/dotfiles
cd ~/dotfiles && ./install.sh
```

`install.sh`:

1. Installs Determinate Nix if `nix` isn't on PATH.
2. Starts `nix-daemon` if it's not running (containers without systemd).
3. Removes the `nix profile` entry that older installs made from this flake.
4. Runs `home-manager switch`, which installs the tools, links `home/`
   into `$HOME`, and starts the Rex server.
5. Turns on systemd lingering, so the Rex server keeps running after
   logout.
6. Sets the default login shell to `zsh` if it isn't already. This comes
   last, so a login before the switch finishes gets the old shell instead
   of a zsh with no config.

Idempotent — re-run safely after edits.

The config reads `$USER`, `$HOME`, the current system, and
`$DOTFILES_DIR` (the checkout) at evaluation time, so one config serves
every host. That needs `--impure`; `install.sh` and `just apply` pass it.

## Day-to-day

```sh
just            # show available recipes
just apply      # apply home.nix / flake.nix edits
just upgrade    # bump pins (flake.lock), apply, offer to restart amp/rex
just restart    # offer to restart running amp/rex
just packages   # list every tool with its resolved version
just rollback   # activate the previous home-manager generation
just edit       # open home.nix in $EDITOR
```

Edit `home/<...>` files in place — home-manager links them to the
checkout, not the store, so `$HOME` edits are repo edits and need no
switch. A new file under `home/` needs `just apply` (and `git add`, since
flakes only see tracked files). Commit when ready. The starship prompt
shows a yellow `●` when there are uncommitted changes here.

## Layout

```
.
├── README.md
├── install.sh
├── justfile
├── flake.nix          # inputs + homeConfigurations.default
├── flake.lock
├── home.nix           # packages, home/ links, services
└── home/              # mirror of $HOME, linked in by home.nix
    ├── .zshrc
    └── .config/
        ├── jj/config.toml
        ├── starship.toml
        └── zellij/config.kdl  # unused while zellij is disabled
```

## What's installed

- **`claude-code`**, **`amp-cli`** (`amp`) — in nixpkgs, marked unfree,
  allowed via `allowUnfreePredicate` scoped to those two packages.
- **`jj-domino`**, **`interactive-nix-search`** — pulled from their
  upstream flakes, not nixpkgs.
- **`rex`** — prebuilt flake from the vendor's `preview` channel (no
  `stable` channel yet). Keeps its own nixpkgs pin rather than following
  ours. Installed by its home-manager module; see below.
- nixpkgs: `jujutsu` (jj), `just`, `tmux`, `starship`, `delta`,
  `jq`.

## Rex server

On Linux, `services.rex` runs the Rex server as the `rex` systemd user
service. Hosts without a systemd user manager (most containers) get the
unit but don't start it. The module's SSH guard means home-manager owns
`~/.ssh/config`, so add hosts in `programs.ssh` rather than editing the
file.

`install.sh` turns on lingering, so the server keeps running after
logout.

`just apply` never restarts a running server, because a restart ends every
session. `just upgrade` asks before restarting it (or run
`systemctl --user restart rex`). Logs:
`journalctl --user -u rex`.

## Amp runner

On Linux, the `amp` systemd user service runs `amp --no-tui`, a headless
runner that serves threads started from ampcode.com in `/opt/ngrok` (the
default for new threads) and this checkout. Pick one per thread with
`--runner-dir`; edit `ampRunnerDirs` in `home.nix` to change the list.
Its runner ID is the hostname, so `--executor runner:$(hostname)` targets
it. Run `amp login` once first. Amp's self-updater is turned off in
`~/.config/amp/settings.json`, so updates come from `just upgrade`.
Serve more ad hoc with `amp runner dirs add`.

Like Rex, `just apply` never restarts a running runner, since that ends
its threads. `just upgrade` asks before restarting it too. Logs:
`journalctl --user -u amp`.

## Why this exists

Migrated off chezmoi + mise after running into layered cache-staleness
between mise's PATH manipulation, direnv-instant (per-directory env
cache), and VS Code Remote (frozen captured shell env). Nix's
content-addressed store paths and `flake.lock`-driven invalidation behave
correctly across all three. Full context:
<https://gist.github.com/jeremywmoore/6c5a3349d1fa79ab474343c9f0feeab9>
