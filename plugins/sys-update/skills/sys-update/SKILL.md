---
name: sys-update
description: >-
  Discover, audit, and safely update all global packages, OS package managers,
  language toolchains, SDKs, and developer CLI tools installed on a macOS or
  Linux machine. Triggers whenever the user asks to update or upgrade their
  laptop, workstation, box, or system packages; asks to "update everything
  installed", "upgrade brew/pip/go/rust/npm/gem", "check what global tools or
  packages are outdated", "update my dev environment or toolchains", or invokes
  `/sys-update`. Covers Homebrew formulae and casks, Mac App Store (`mas`),
  Linux package managers (`apt`, `dnf`, `pacman`, `zypper`, `apk`, `snap`,
  `flatpak`, `nix`), Python (`uv tool`, `uv python`, `pipx`, and multi-version
  `pip --user`), Go `$GOBIN` binaries, Rust (`rustup`, `cargo`,
  `cargo-binstall`), JavaScript (`npm -g`, `pnpm`, `yarn`, `bun`), Ruby `gem`,
  Flutter/Dart (`dart pub global`), `.NET` global tools, PHP `composer global`,
  `gh` extensions, `mise`, and `asdf`. Do NOT use for updating a single git
  repository's project lockfile (`package-lock.json`, `go.mod`, `Cargo.lock`,
  `pyproject.toml` inside a repo); use `/chad-review` for project-scoped
  dependency freshness.
allowed-tools: Bash, Read
---

# sys-update: System & Global Ecosystem Updater

Discover every OS package manager, language runtime, and global tool ecosystem
installed on the current machine, classify what is safe to upgrade versus what
would break a running session or clobber local work, and execute upgrades
cleanly.

**Scope boundary:** `sys-update` operates on **machine-wide and user-global**
installations (`brew`, `pip --user`, `uv tool`, `pipx`, `$GOBIN`, `~/.cargo`,
`npm -g`, `gem`, OS packages). It never edits a project's `package.json`,
`go.mod`, `Cargo.toml`, or `.venv`.

## Invocation

```
/sys-update                       # discover, upgrade all SAFE targets, verify, clean up, report
/sys-update --check               # read-only audit and upgrade plan (alias: --dry-run)
/sys-update --offline             # fast local inventory and safety classification (no network)
/sys-update <ecosystem...>        # restrict updates to named ecosystems (system, python, go, rust, javascript, ruby, dart, dotnet, php, cli-plugins, toolchains)
```

If the user asks what is outdated or asks for a dry run / plan without mutating
anything, treat it as `--check`.

## Step 1: Deterministic Discovery (always run first)

Do not improvise `which` loops or ad-hoc `pip list` calls in prose. Run
`resources/sys-discover.sh` first so every installed ecosystem, sibling Python
interpreter, `$GOBIN` binary, Cargo metadata file, and safety hazard is
inventoried in one pass.

Locate and execute `resources/sys-discover.sh`:

```bash
DISCOVER="${CLAUDE_PLUGIN_ROOT:+$CLAUDE_PLUGIN_ROOT/resources/sys-discover.sh}"
if [ -z "$DISCOVER" ] || [ ! -f "$DISCOVER" ]; then
  # Resolve relative to SKILL.md (works for symlinks in ~/.claude/skills, ~/.codex/skills, ~/.warp/skills, or direct repo reads)
  SKILL_DIR="$(cd "$(dirname "<ABSOLUTE_PATH_TO_THIS_SKILL_MD>")" && pwd -P)"
  DISCOVER="$SKILL_DIR/../../resources/sys-discover.sh"
fi
bash "$DISCOVER"           # or: bash "$DISCOVER" --offline
```

`sys-discover.sh` emits tab-separated records with non-empty fields (`-` for
empty values):

- `HOST <os> <arch> <active_host_casks>`: OS, architecture, and any currently
  running host terminal/IDE casks detected from environment variables.
- `MANAGER <ecosystem> <tool> <binary_path> <version> <notes>`: every active
  package or toolchain manager found on the machine.
- `TARGET <ecosystem> <tool> <package> <current> <action> <detail>`: installed
  global tools (`uv-tool`, `pipx`, `go-install`, `cargo`) pre-classified as
  `SAFE` or `SKIP_*`.
- `OUTDATED <ecosystem> <tool> <package> <current> <latest> <action> <detail>`:
  confirmed outdated packages (`brew`, `mas`, `pip-user-*`, `rustup`, `npm`,
  `gem`) pre-classified as `SAFE`, `DEFER_ACTIVE_APP`, `SKIP_PINNED`,
  `SKIP_CONSTRAINED`, or `SKIP_BUNDLED`.
- `TRAP <ecosystem> <trap_id> <detail>`: concrete hazards detected on this host.
- `SUMMARY ...`: exact counts across managers, ecosystems, targets, and outdated
  items.

If running in `--check` / `--dry-run` mode, stop after Step 1 (plus any
read-only secondary checks in `ecosystems.md` if needed) and present the
structured audit report in Step 4 without mutating the machine.

## Step 2: The Six Non-Negotiable Safety Rules

Every one of these rules exists because the naive command caused real breakage
on a developer machine:

1. **Never upgrade the active terminal or IDE cask (`DEFER_ACTIVE_APP`).**
   Running `brew upgrade` or `brew upgrade --greedy` when `warp`, `warp@preview`,
   `ghostty`, `iterm2`, `wezterm`, `kitty`, `alacritty`, `visual-studio-code`,
   `cursor`, or `zed` is outdated and hosting the current shell kills or
   corrupts the session mid-run. Upgrade `SAFE` formulae and `SAFE` casks
   explicitly by name (`brew upgrade <formulae...>` and
   `brew upgrade --cask <safe-casks...>`), and list `DEFER_ACTIVE_APP` casks in
   the final report as a one-liner the user can run when ready to restart.

2. **Check every Python minor's `--user` site, respect PEP 668, and honor
   `SKIP_CONSTRAINED`.**
   A single macOS or Linux machine frequently has multiple Python minors
   (`/opt/homebrew/bin/python3.15`, `python3.14`, `/usr/bin/python3`), each with
   its own user site-packages directory (`~/Library/Python/X.Y` or
   `~/.local/lib/pythonX.Y`). Checking only `pip3` misses sibling minors.
   Furthermore, `pip list --user --outdated` lists the latest PyPI version
   without checking installed dependency upper bounds: when `google-genai 3.3.0`
   requires `tenacity<9.2.0,>=8.2.3`, `pip list --outdated` still flags
   `tenacity 9.1.4 -> 9.2.1`, and upgrading it breaks `google-genai`.
   `sys-discover.sh` inspects `importlib.metadata` upper bounds (`<`, `<=`,
   `==`, `~=`) and marks blocked packages `SKIP_CONSTRAINED`. Never force-upgrade
   `SKIP_CONSTRAINED` packages, pass `--user --break-system-packages` only when
   PEP 668 is present on that interpreter, and always run
   `<python> -m pip check` afterward.

3. **Never run `go install ...@latest` on local, dirty, or private `$GOBIN`
   binaries (`SKIP_*`).**
   Go has no `go upgrade-all`. `sys-discover.sh` runs `go version -m` on every
   binary in `$GOBIN` / `$(go env GOPATH)/bin`. Only binaries marked `SAFE`
   (clean semver module tags outside `GOPRIVATE`) may be passed to
   `go install <pkg>@latest`. Skip `(devel)` builds (`SKIP_LOCAL_DEVEL`),
   `+dirty` builds (`SKIP_DIRTY_BUILD`), `go build file.go` binaries
   (`SKIP_LOCAL_BUILD`), local `replace` directives (`SKIP_REPLACE_MOD`),
   untagged `v0.0.0-...` pseudo-versions (`SKIP_PSEUDO_VER`), and `GOPRIVATE`
   modules (`SKIP_GOPRIVATE`) so local unpublished binaries are never clobbered.

4. **Update `rustup` before `cargo`, preserve `.crates2.json` features, and
   skip git/path pins.**
   `cargo-binstall` updates `~/.cargo/.crates.toml` (read by
   `cargo install --list`) without updating version strings in
   `~/.cargo/.crates2.json`, whereas `.crates2.json` is the only file that
   records `features` and `no_default_features`. `sys-discover.sh` merges both:
   skip `SKIP_GIT_PINNED` and `SKIP_PATH_LOCAL` crates so custom forks/tags are
   preserved; use `cargo binstall --no-confirm <crate>` when the detail says
   `cargo-binstall:default-features`; and use
   `cargo install --locked <flags> <crate>` whenever custom
   `--no-default-features` or `--features=...` flags are present so database or
   backend features (such as `diesel_cli` with `--features=postgres`) are not
   silently dropped.

5. **Never run bare `gem update` and never `--user-install` Homebrew Cellar
   default gems (`SKIP_BUNDLED`).**
   Homebrew Ruby splits `GEM PATHS` across writable
   `/opt/homebrew/lib/ruby/gems/<ver>`, `~/.gem/ruby/<ver>`, and read-only
   `/opt/homebrew/Cellar/ruby/<ver>/lib/ruby/gems/<ver>` (where
   `plugins/rdoc_plugin.rb` is mode `0444`). Bare `gem update` walks Cellar
   bundled gems, hits `0444 rdoc_plugin.rb`, exits 1 mid-run, and skips chained
   `&& gem cleanup`. Workarounds using `gem update --user-install rdoc` are
   worse: RubyGems writes a second `rdoc_plugin.rb` stub that loads both `rdoc`
   versions and spews 8 `already initialized constant RDoc::...` warnings on
   every future `gem` invocation (and a `LoadError` if uninstalled without
   removing the plugin stub). Update only `SAFE` writable gems explicitly by
   name (`gem update <gem1> <gem2> ...`), leave `SKIP_BUNDLED` default gems to
   `brew upgrade ruby`, and run `gem cleanup` as a separate command.

6. **Respect cross-manager ownership and privilege boundaries.**
   - When `flutter` manager notes say `managed-by-brew-cask`, upgrade Flutter
     via `brew upgrade --cask flutter`, never `flutter upgrade`.
   - Skip `corepack` in `npm update -g` when bundled with Node (`SKIP_BUNDLED`).
   - On Linux, `apt-get`, `dnf`, `pacman`, `zypper`, and `apk` require root.
     Test `sudo -n true` first; if passwordless sudo is unavailable in a
     non-interactive shell, do not hang waiting on a password prompt. Run all
     user-space updates (`flatpak update --user -y`, `uv`, `pipx`, `rustup`,
     `cargo`, `go`, `npm`) and give the user the exact `sudo` one-liner to run.

## Step 3: Execute Upgrades in Dependency Order

Read `ecosystems.md` alongside this skill for the exact per-ecosystem upgrade,
verification, and cleanup commands. Execute only ecosystems present in
`MANAGER` records (and matching any ecosystem filter the user passed), in this
order so updated compilers and runtimes are in place before language tools
build against them:

1. **System & OS packages** (`brew` safe formulae + safe casks, `mas`, Linux
   package managers, `nix`) + `brew cleanup`.
2. **Polyglot toolchain managers** (`mise`, `asdf`).
3. **Python** (`uv tool upgrade --all`, `uv python upgrade`, `pipx upgrade-all`,
   then `SAFE` `pip-user-*` packages per Python minor followed by
   `<python> -m pip check`).
4. **Rust** (`rustup update`, then `SAFE` `cargo` targets via `cargo-binstall`
   or `cargo install --locked` with preserved feature flags).
5. **Go** (`go install <pkg>@latest` for `SAFE` `$GOBIN` targets, then verify
   resulting versions with `go version -m`).
6. **JavaScript / TypeScript** (`npm update -g` for `SAFE` packages,
   `pnpm update -g` + `pnpm self-update`, `yarn global upgrade` on Yarn 1.x,
   `bun upgrade` + `bun update -g`).
7. **Ruby** (`gem update <SAFE-gems...>` when non-empty; separate `gem cleanup`).
8. **Mobile, Cloud & CLI Extensions** (`dart pub global activate` for outdated
   global packages, `dotnet tool update -g`, `composer global update`,
   `gh extension upgrade --all`).

Group independent read-only checks together, keep shell output unpaginated, and
send brief status updates every few steps on machines with many ecosystems.

## Step 4: Report Structure

Close with a concise, scannable report organized into three sections (omit any
empty section beyond Updated/Checked):

1. **Updated (or Outdated Plan in `--check` mode):** grouped by ecosystem,
   showing `package (old -> new)` where versions changed and noting ecosystems
   verified already current.
2. **Deferred (Active Session):** active terminal/IDE casks or root-requiring
   OS commands deferred to avoid killing the session or hanging on `sudo`, with
   the exact copy-pasteable command to run when ready.
3. **Skipped (Protected / Constrained / Bundled):** every `SKIP_*` item (`go`
   `(devel)`/`+dirty`/`GOPRIVATE` builds, git/path-pinned `cargo` crates,
   upper-bound-constrained `pip --user` libraries, Homebrew Cellar bundled
   `gem` defaults, pinned `brew` formulae) with the one-line reason it was left
   alone.
