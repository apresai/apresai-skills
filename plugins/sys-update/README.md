# sys-update: System & Global Ecosystem Updater

Discover and safely update every OS package manager, language toolchain, SDK,
and global CLI tool installed on a macOS or Linux machine.

`sys-update` pairs a deterministic Bash 3.2 discovery and classification script
(`resources/sys-discover.sh`, backed by a 28-assertion hermetic test suite in
`resources/sys-discover.test.sh`) with an ordered execution workflow across
system and developer ecosystems.

## Commands

| Command | What it does |
|---|---|
| `/sys-update` | Discover all installed managers, upgrade every `SAFE` package/tool in dependency order, verify health (`pip check`, Go module stamps), clean caches (`brew cleanup`, `gem cleanup`), and report Updated, Deferred, and Skipped items. |
| `/sys-update --check` | Read-only audit (`--dry-run`): run full discovery and outdated queries, classify every item as `SAFE`, `DEFER_ACTIVE_APP`, or `SKIP_*`, and print the exact upgrade plan without modifying the machine. |
| `/sys-update --offline` | Instant local inventory and safety classification with zero network calls. |
| `/sys-update <ecosystem...>` | Restrict discovery/upgrades to specific ecosystems (`system`, `python`, `go`, `rust`, `javascript`, `ruby`, `dart`, `dotnet`, `php`, `cli-plugins`, `toolchains`). |

The skill also auto-triggers when you ask in natural language to update all
packages, CLIs, or toolchains on your laptop or workstation.

## Ecosystems Covered

- **System / OS:** Homebrew (`brew` formulae and casks), Mac App Store (`mas`),
  `apt-get`, `dnf`, `pacman`, `zypper`, `apk`, `snap`, `flatpak`, `nix`
- **Python:** `uv` (`uv tool` and `uv python`), `pipx`, and per-minor `pip --user`
  site-packages across all installed Python 3.x interpreters
- **Go:** Global binaries in `$GOBIN` / `$(go env GOPATH)/bin` inspected via
  `go version -m`
- **Rust:** `rustup` toolchains and `cargo` binaries (`cargo install --list`
  merged with `.crates2.json` feature flags, accelerated with `cargo-binstall`
  when installed)
- **JavaScript / TypeScript:** `npm -g`, `pnpm` (globals + `self-update`),
  `yarn` (1.x globals vs Berry detection), `bun` (`bun upgrade` + globals)
- **Ruby:** `gem` (writable site and user gems, filtering read-only Cellar/system
  bundled defaults)
- **Mobile, Cloud & Polyglot:** `flutter` (cask vs standalone git clone),
  `dart pub global`, `dotnet tool -g`, `composer global`, `gh extension`,
  `mise`, `asdf`

## Traps Caught Automatically (Mined from Live Sessions)

1. **Active terminal/IDE crash (`DEFER_ACTIVE_APP`):** `brew upgrade --greedy`
   upgrades GUI apps that self-update, including the terminal or IDE hosting the
   agent (`warp`, `warp@preview`, `ghostty`, `iterm2`, `cursor`,
   `visual-studio-code`, `zed`), killing the session mid-run. `sys-discover.sh`
   detects the host app from `TERM_PROGRAM` / `__CFBundleIdentifier` and defers
   its cask to a copy-pasteable post-session command.
2. **Python multi-minor blind spot, PEP 668, and `pip list --outdated` upper
   bounds (`SKIP_CONSTRAINED`):** Machines with Homebrew Python 3.15, 3.14, and
   macOS `/usr/bin/python3` keep separate `--user` site-packages trees; checking
   only `pip3` misses sibling minors. Worse, `pip list --user --outdated` ignores
   installed `Requires-Dist` upper bounds: with `google-genai 3.3.0` installed
   (`tenacity<9.2.0,>=8.2.3`), `pip list --outdated` still reports
   `tenacity 9.1.4 -> 9.2.1`. `sys-discover.sh` evaluates installed upper bounds
   via `importlib.metadata` and marks constrained packages `SKIP_CONSTRAINED`.
3. **Go `$GOBIN` local binary clobbering (`SKIP_LOCAL_DEVEL`, `SKIP_DIRTY_BUILD`):**
   `$GOBIN` routinely mixes published tools (`gopls`, `staticcheck`,
   `oapi-codegen`) with unpublished local builds (`(devel)`, `+dirty`,
   `command-line-arguments` single-file builds, `=>` local `replace` directives,
   and `GOPRIVATE` tools). `sys-discover.sh` inspects every binary with
   `go version -m` and only marks clean tagged public modules `SAFE`.
4. **Cargo `.crates2.json` version skew vs feature loss:** `cargo-binstall`
   updates `~/.cargo/.crates.toml` (shown by `cargo install --list`) without
   updating version numbers in `~/.cargo/.crates2.json`, while `.crates2.json`
   is the only place Cargo records `--no-default-features` and `--features`.
   `sys-discover.sh` reads live versions and git/path sources from
   `cargo install --list`, enriches feature flags from `.crates2.json`, skips
   git/path-pinned crates, uses `cargo-binstall` for default-feature registry
   crates, and preserves custom feature flags via `cargo install --locked`.
5. **Homebrew Ruby 4.0 `rdoc_plugin.rb` failure and duplicate-constant storm
   (`SKIP_BUNDLED`):** Bare `gem update` walks Homebrew Cellar's read-only
   bundled gems, fails with exit 1 on `0444 plugins/rdoc_plugin.rb`, and aborts
   chained `&& gem cleanup`. Forcing `gem update --user-install rdoc` writes a
   second `rdoc_plugin.rb` stub that loads both `rdoc` copies and emits 8
   `already initialized constant RDoc::...` warnings on every `gem` run (plus a
   `LoadError` if uninstalled without removing the plugin stub). `sys-discover.sh`
   checks `.gemspec` presence in writable `gemdir` / `user_gemhome` and marks
   Cellar-only default gems `SKIP_BUNDLED`.

## Installation

```
/plugin marketplace add apresai/apresai-skills
/plugin install sys-update@apresai-skills
```
