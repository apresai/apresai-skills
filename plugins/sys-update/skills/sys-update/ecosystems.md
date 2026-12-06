# Per-Ecosystem Upgrade, Verification, and Cleanup Reference

Use these exact patterns after running `resources/sys-discover.sh`. Only run
commands for tools listed in `MANAGER` records.

## 1. System & OS Package Managers

### Homebrew (`brew`)

First update metadata (`brew update`), then upgrade **only** the `SAFE` items
from `OUTDATED`:

```bash
brew update
# Safe formulae (if any OUTDATED brew-formula SAFE rows exist):
brew upgrade <safe-formula-1> <safe-formula-2>
# Safe casks (if any OUTDATED brew-cask SAFE rows exist):
brew upgrade --cask <safe-cask-1> <safe-cask-2>
brew cleanup
```

- If `OUTDATED` has **zero** `DEFER_ACTIVE_APP` rows and you only want standard
  formula upgrades, `brew upgrade` (without `--cask` or `--greedy`) upgrades all
  unpinned formulae safely. Never pass `--greedy` to `brew upgrade`: that is
  what pulls in auto-updating GUI apps like `warp`, `cursor`, `zed`, and
  `visual-studio-code` and kills the host window.
- Leave `SKIP_PINNED` formulae untouched (`brew pin` was deliberate).

### Mac App Store (`mas`)

```bash
mas upgrade
```

Note: `mas upgrade` updates all outdated Mac App Store apps. Check that none of
the `OUTDATED system mas` entries is the active terminal/editor before running;
if one is, upgrade specific non-active app IDs via `mas upgrade <app_id...>`.

### Linux (`apt-get`, `dnf`, `pacman`, `zypper`, `apk`, `snap`, `flatpak`, `nix`)

Check privilege availability first for root-managed package managers:

```bash
sudo -n true 2>/dev/null && echo "SUDO_OK" || echo "SUDO_INTERACTIVE_REQUIRED"
```

If `SUDO_OK`:
- Debian/Ubuntu: `sudo DEBIAN_FRONTEND=noninteractive apt-get update && sudo DEBIAN_FRONTEND=noninteractive apt-get upgrade -y && sudo apt-get autoremove -y`
- Fedora/RHEL: `sudo dnf upgrade --refresh -y`
- Arch: `sudo pacman -Syu --noconfirm`
- openSUSE: `sudo zypper --non-interactive update`
- Alpine: `sudo apk update && sudo apk upgrade`
- Snap: `sudo snap refresh`

If `SUDO_INTERACTIVE_REQUIRED`:
- In `--check` mode or non-TTY agent shells, inspect upgradable packages
  read-only (`apt list --upgradable 2>/dev/null`, `dnf check-update`,
  `pacman -Qu`, `flatpak remote-ls --updates`) and put the `sudo` command under
  **Deferred** so the user can run it interactively.

User-space Linux managers (no `sudo` needed when installed per-user):
- Flatpak: `flatpak update --user -y` (and `flatpak update --system -y` if `SUDO_OK` or polkit permits)
- Nix: `nix profile upgrade --all` (or `nix-env -u '*'` on legacy channels)

## 2. Polyglot Toolchain Managers (`mise`, `asdf`)

```bash
# mise
mise upgrade

# asdf
asdf plugin update --all
```

Do not automatically switch a user's pinned global major runtime in `asdf`
(`~/.tool-versions`); updating plugins refreshes available versions without
breaking major pins.

## 3. Python (`uv`, `pipx`, and Multi-Interpreter `pip --user`)

### `uv` and `pipx`

```bash
# Upgrade isolated CLI tools managed by uv + uv-managed CPython installations
uv tool upgrade --all
uv python upgrade

# Upgrade isolated CLI tools managed by pipx
pipx upgrade-all
```

### Per-interpreter `pip --user` (`pip-user-3.X`)

Iterate over each `MANAGER python pip-user-<ver> <python_bin> ... <notes>` that
has `OUTDATED ... SAFE` packages:

```bash
# If notes starts with "pep668:":
"<python_bin>" -m pip install --user --break-system-packages --upgrade <safe-pkg-1> <safe-pkg-2>

# If notes starts with "writable:":
"<python_bin>" -m pip install --user --upgrade <safe-pkg-1> <safe-pkg-2>

# Mandatory post-upgrade verification on every touched interpreter:
"<python_bin>" -m pip check
```

- Never pass `SKIP_CONSTRAINED` packages to `pip install --upgrade`.
- If `<python_bin> -m pip check` reports a newly introduced conflict despite the
  pre-check (for example from a transitive dependency bump), pin the conflicting
  dependency back to the satisfied range so `pip check` exits 0 before moving on.

## 4. Rust (`rustup` and `cargo`)

Always update toolchains **before** Cargo binaries:

```bash
rustup update
```

Then process `TARGET rust cargo <crate> <ver> SAFE <detail>` records:

- When `<detail>` is `cargo-binstall:default-features`: batch all such crates
  into a single fast prebuilt-binary update:
  ```bash
  cargo binstall --no-confirm <crate-1> <crate-2> ...
  ```
- When `<detail>` starts with `cargo-install:`: preserve the exact flags from
  `.crates2.json`. First check whether a newer version exists on crates.io so
  you do not spend minutes recompiling an already-current crate from source:
  ```bash
  cargo search <crate> --limit 1
  # Only if crates.io version > installed <ver>:
  #   if detail is "cargo-install:default-features":
  cargo install --locked <crate>
  #   if detail has flags (e.g. "cargo-install:--no-default-features --features=postgres"):
  cargo install --locked --no-default-features --features=postgres <crate>
  ```
- Leave `SKIP_GIT_PINNED` and `SKIP_PATH_LOCAL` crates untouched and list them
  in **Skipped**.

## 5. Go (`$GOBIN` / `$(go env GOPATH)/bin`)

For each `TARGET go go-install <bin> <ver> SAFE install:<pkg>@latest` record:

```bash
go install <pkg>@latest
```

`go install <pkg>@latest` queries the Go module proxy, skips download/rebuild
overhead quickly when the module cache already holds the latest version, and
rebuilds the binary with the current `go` compiler toolchain (useful after
`brew upgrade go` so global Go tools pick up stdlib security fixes). Verify
updated versions afterward with:

```bash
go version -m "<gobin>/<bin>" | awk 'NR==1{b=$1} $1=="mod"{print b, $2"@"$3}'
```

Never run `go install` on `SKIP_LOCAL_DEVEL`, `SKIP_DIRTY_BUILD`,
`SKIP_LOCAL_BUILD`, `SKIP_REPLACE_MOD`, `SKIP_PSEUDO_VER`, or `SKIP_GOPRIVATE`.

## 6. JavaScript / TypeScript (`npm`, `pnpm`, `yarn`, `bun`)

- **npm**: If `OUTDATED javascript npm` has `SAFE` rows, run:
  ```bash
  npm update -g <safe-pkg-1> <safe-pkg-2>
  ```
  (Passing explicit `SAFE` package names avoids touching `SKIP_BUNDLED`
  `corepack` or accidentally upgrading `npm` across an incompatible Node engine
  boundary unless `npm` itself is listed and compatible.)
  Note: `npm update -g` respects semver ranges; if an `OUTDATED` global CLI tool
  has `wanted != latest` (major bump available), mention the major version in
  the report or run `npm install -g <pkg>@latest` when the user asked to move
  everything to latest.
- **pnpm**:
  ```bash
  pnpm update -g
  pnpm self-update
  ```
  Note: if `TRAP javascript pnpm-node-shim` fired, mention in the report that
  `pnpm` is running via its Node.js fallback shim because build scripts were
  skipped when it was installed.
- **yarn**:
  - Only when `MANAGER` notes `yarn-classic-global` (Yarn 1.x):
    `yarn global upgrade`
  - When `MANAGER` notes `yarn-berry-no-global-subcommand` (Yarn 2+): skip
    (`yarn global` was removed in Berry).
- **bun**:
  ```bash
  bun upgrade
  bun update -g
  ```
  (`bun update -g` is a no-op or exits non-zero if `~/.bun/install/global` has 0
  packages; check `bun pm ls -g` first and skip `bun update -g` when `(0 installed)`.)

## 7. Ruby (`gem`)

Collect all `OUTDATED ruby gem <name> ... SAFE` names:

```bash
# Only if at least one SAFE gem is outdated:
gem update <safe-gem-1> <safe-gem-2> ...

# Always run cleanup as an independent command (not gated behind &&):
gem cleanup
```

- Never pass `SKIP_BUNDLED` gems (`rdoc`, `irb`, `minitest`,
  `repl_type_completor`, etc. when they reside only in Homebrew Cellar or
  `/System/Library`).
- If you see `already initialized constant RDoc::` warnings on `gem` stderr, a
  prior `--user-install rdoc` left a duplicate `rdoc` gem and `plugins/rdoc_plugin.rb`
  stub behind; diagnose with `gem list -d rdoc` before updating.

## 8. Mobile, Cloud & CLI Extensions

- **Flutter / Dart**:
  - If `MANAGER dart flutter` notes `managed-by-brew-cask`, Flutter was already
    handled in Step 1 via `brew upgrade --cask flutter`. Only run
    `flutter upgrade` when the note says `standalone-flutter-upgrade`.
  - For Dart global pub tools (`dart pub global list`), upgrade each non-path
    hosted package with `dart pub global activate <pkg>`.
- **.NET global tools**:
  ```bash
  dotnet tool list -g
  # For each installed package ID:
  dotnet tool update -g <package-id>
  ```
- **PHP Composer**:
  ```bash
  composer global update
  ```
- **GitHub CLI extensions**:
  ```bash
  # Check `gh extension list`; if non-empty:
  gh extension upgrade --all
  ```
