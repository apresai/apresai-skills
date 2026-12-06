#!/usr/bin/env bash
# sys-discover.sh: deterministic system-wide package manager and global tool discovery.
#
# WHY THIS IS A SCRIPT
# Asking a model in prose to "update all packages on this machine" produces two
# predictable classes of failure, both observed in live sessions:
#   1. Blind spots: checking `pip3` (Python 3.15) while missing outdated `--user`
#      packages under sibling `/opt/homebrew/bin/python3.14`; checking `brew` while
#      missing `uv tool`, `pipx`, `$GOBIN` Go binaries, `.crates2.json` Cargo tools,
#      `pnpm`, `bun`, `gem`, `dart pub global`, `dotnet tool -g`, or `gh extension`.
#   2. Self-inflicted breakage from naive upgrade commands:
#      - `brew upgrade --greedy` killing the active terminal/IDE (`warp`, `ghostty`,
#        `iterm2`, `cursor`, `visual-studio-code`, `zed`) mid-run.
#      - `pip list --user --outdated` reporting `tenacity 9.1.4 -> 9.2.1` when
#        installed `google-genai 3.3.0` requires `tenacity<9.2.0,>=8.2.3`.
#      - `go install <pkg>@latest` clobbering `(devel)`, `+dirty`, `replace`,
#        `command-line-arguments`, or `GOPRIVATE` binaries in `$GOBIN`.
#      - `cargo install` overwriting `git+` rev/tag-pinned crates or dropping
#        custom `--features` / `--no-default-features` recorded in `.crates2.json`.
#      - Bare `gem update` walking Homebrew Cellar's read-only bundled `rdoc`
#        (`0444 plugins/rdoc_plugin.rb`), aborting with exit 1 before `gem cleanup`,
#        and `--user-install rdoc` writing a second `rdoc_plugin.rb` that causes
#        every subsequent `gem` command to emit 8 constant-redefinition warnings.
#
# Everything mechanical belongs here so the skill's execution phase acts on
# pre-classified `SAFE`, `DEFER`, and `SKIP*` records rather than improvising.
#
# USAGE
#   bash sys-discover.sh              # full inventory + live outdated queries
#   bash sys-discover.sh --offline    # fast local inventory + classification only
#
# OUTPUT CONTRACT
# Tab-separated records on stdout. NO RECORD CARRIES AN EMPTY FIELD (`-` is used
# whenever a field has no value, because tab is an IFS whitespace character in
# Bash and `IFS=$'\t' read` collapses consecutive tabs).
#
#   HOST      <os>  <arch>  <active_host_casks>
#   MANAGER   <ecosystem>  <tool>  <binary_path>  <version>  <notes>
#   TARGET    <ecosystem>  <tool>  <package>  <current>  <action>  <detail>
#   OUTDATED  <ecosystem>  <tool>  <package>  <current>  <latest>  <action>  <detail>
#   TRAP      <ecosystem>  <trap_id>  <detail>
#   SUMMARY   managers=N ecosystems=M targets=T safe_targets=S skipped_targets=K outdated=O outdated_safe=OS outdated_skipped=OK outdated_deferred=OD
#
# BASH 3.2 COMPATIBLE (macOS /bin/bash is 3.2.57: no associative arrays, no mapfile).
# EXIT: 0 when discovery completed; 2 on bad arguments.

set -uo pipefail

offline=0
for arg in "$@"; do
  case "$arg" in
    --offline) offline=1 ;;
    -h|--help)
      printf 'Usage: %s [--offline]\n' "$0"
      exit 0
      ;;
    *)
      printf 'sys-discover: unknown argument: %s\n' "$arg" >&2
      exit 2
      ;;
  esac
done

n_managers=0
n_targets=0
n_safe_targets=0
n_skipped_targets=0
n_outdated=0
n_outdated_safe=0
n_outdated_skipped=0
n_outdated_deferred=0
ecosystems=""

note_eco() {
  case " $ecosystems " in
    *" $1 "*) ;;
    *) ecosystems="${ecosystems:+$ecosystems }$1" ;;
  esac
}

clean_field() {
  local v="${1:-}"
  v="${v//$'\t'/ }"
  v="${v//$'\r'/}"
  v="${v//$'\n'/ }"
  while [[ "$v" == " "* ]]; do v="${v# }"; done
  while [[ "$v" == *" " ]]; do v="${v% }"; done
  [[ -z "$v" ]] && v="-"
  printf '%s' "$v"
}

emit() {
  local out="" part first=1
  for part in "$@"; do
    part=$(clean_field "$part")
    if [[ "$first" -eq 1 ]]; then
      out="$part"
      first=0
    else
      out="$out	$part"
    fi
  done
  printf '%s\n' "$out"
}

record_manager() {
  local eco="$1" tool="$2" bin="$3" ver="$4" notes="$5"
  note_eco "$eco"
  n_managers=$((n_managers + 1))
  emit "MANAGER" "$eco" "$tool" "$bin" "$ver" "$notes"
}

record_target() {
  local eco="$1" tool="$2" pkg="$3" cur="$4" act="$5" detail="$6"
  n_targets=$((n_targets + 1))
  case "$act" in
    SAFE*) n_safe_targets=$((n_safe_targets + 1)) ;;
    SKIP*) n_skipped_targets=$((n_skipped_targets + 1)) ;;
  esac
  emit "TARGET" "$eco" "$tool" "$pkg" "$cur" "$act" "$detail"
}

record_outdated() {
  local eco="$1" tool="$2" pkg="$3" cur="$4" lat="$5" act="$6" detail="$7"
  n_outdated=$((n_outdated + 1))
  case "$act" in
    SAFE*)  n_outdated_safe=$((n_outdated_safe + 1)) ;;
    DEFER*) n_outdated_deferred=$((n_outdated_deferred + 1)) ;;
    SKIP*)  n_outdated_skipped=$((n_outdated_skipped + 1)) ;;
  esac
  emit "OUTDATED" "$eco" "$tool" "$pkg" "$cur" "$lat" "$act" "$detail"
}

# --- Host & Active Terminal/IDE Detection ------------------------------------
os_name="${SYS_UPDATE_UNAME_S:-$(uname -s 2>/dev/null || echo unknown)}"
arch_name="${SYS_UPDATE_UNAME_M:-$(uname -m 2>/dev/null || echo unknown)}"

active_casks=""
add_active_cask() {
  case ",$active_casks," in
    *,"$1",*) ;;
    *) active_casks="${active_casks:+$active_casks,}$1" ;;
  esac
}

tp="${TERM_PROGRAM:-}"
cfb="${__CFBundleIdentifier:-}"
case "$tp" in
  WarpTerminal) add_active_cask "warp"; add_active_cask "warp@preview" ;;
  iTerm.app) add_active_cask "iterm2" ;;
  ghostty) add_active_cask "ghostty" ;;
  WezTerm) add_active_cask "wezterm" ;;
  vscode) add_active_cask "visual-studio-code"; add_active_cask "cursor"; add_active_cask "windsurf"; add_active_cask "antigravity-ide" ;;
  zed) add_active_cask "zed" ;;
esac
case "$cfb" in
  dev.warp.*) add_active_cask "warp"; add_active_cask "warp@preview" ;;
  com.googlecode.iterm2) add_active_cask "iterm2" ;;
  com.mitchellh.ghostty) add_active_cask "ghostty" ;;
  com.github.wez.wezterm) add_active_cask "wezterm" ;;
  net.kovidgoyal.kitty) add_active_cask "kitty" ;;
  org.alacritty) add_active_cask "alacritty" ;;
  com.microsoft.VSCode*) add_active_cask "visual-studio-code" ;;
  com.todesktop.*) add_active_cask "cursor" ;;
  dev.zed.Zed*) add_active_cask "zed" ;;
esac
[[ -n "${WARP_IS_LOCAL_SHELL_SESSION:-}${WARP_HONOR_PS1:-}" ]] && { add_active_cask "warp"; add_active_cask "warp@preview"; }
[[ -n "${KITTY_PID:-}" ]] && add_active_cask "kitty"
[[ -n "${ALACRITTY_LOG:-}${ALACRITTY_SOCKET:-}" ]] && add_active_cask "alacritty"

is_active_cask() {
  case ",$active_casks," in
    *,"$1",*) return 0 ;;
    *) return 1 ;;
  esac
}

emit "HOST" "$os_name" "$arch_name" "${active_casks:--}"

# --- Homebrew (macOS / Linuxbrew) --------------------------------------------
brew_casks_list=""
if command -v brew >/dev/null 2>&1; then
  brew_bin=$(command -v brew)
  brew_ver=$(brew --version 2>/dev/null | head -n 1 | awk '{print $2}')
  brew_prefix=$(brew --prefix 2>/dev/null || true)
  brew_casks_err=$(brew list --cask --versions >/dev/null 2>&1 && echo "ok" || echo "err")
  brew_casks_list=$(
    {
      brew list --cask -1 2>/dev/null || true
      [[ -n "$brew_prefix" && -d "$brew_prefix/Caskroom" ]] && ls -1 "$brew_prefix/Caskroom" 2>/dev/null || true
    } | sort -u
  )
  record_manager "system" "brew" "$brew_bin" "${brew_ver:--}" "formulae+casks"
  if [[ "$brew_casks_err" == "err" ]]; then
    emit "TRAP" "system" "brew-cask-metadata-error" "brew list --cask --versions exited non-zero (corrupt Caskroom .metadata JSON); fell back to Caskroom directory scan"
  fi
  if [[ -n "$active_casks" ]]; then
    emit "TRAP" "system" "active-host-cask" "defer active terminal/IDE casks ($active_casks) during live session"
  fi
  if [[ "$offline" -eq 0 ]]; then
    brew_json=$(brew outdated --greedy --json=v2 2>/dev/null || true)
    if [[ -n "$brew_json" ]] && command -v python3 >/dev/null 2>&1; then
      while IFS=$'\t' read -r kind name cur lat pinned; do
        [[ -z "$name" ]] && continue
        if [[ "$pinned" == "true" ]]; then
          record_outdated "system" "brew-$kind" "$name" "$cur" "$lat" "SKIP_PINNED" "pinned-in-brew"
        elif [[ "$kind" == "cask" ]] && is_active_cask "$name"; then
          record_outdated "system" "brew-cask" "$name" "$cur" "$lat" "DEFER_ACTIVE_APP" "running-host-app:upgrade-manually-outside-session"
        else
          record_outdated "system" "brew-$kind" "$name" "$cur" "$lat" "SAFE" "brew-upgrade-$kind"
        fi
      done < <(BREW_JSON="$brew_json" python3 -c '
import json, os
data = json.loads(os.environ["BREW_JSON"])
for f in data.get("formulae", []):
    cur = ",".join(f.get("installed_versions", [])) or "-"
    lat = f.get("current_version") or "-"
    pin = "true" if f.get("pinned") else "false"
    print(f"formula\t{f['\''name'\'']}\t{cur}\t{lat}\t{pin}")
for c in data.get("casks", []):
    iv = c.get("installed_versions")
    cur = ",".join(iv) if isinstance(iv, list) else (str(iv) if iv else "-")
    lat = c.get("current_version") or "-"
    print(f"cask\t{c['\''name'\'']}\t{cur}\t{lat}\tfalse")
' 2>/dev/null || true)
    fi
  fi
fi

# --- macOS Mac App Store CLI (mas) -------------------------------------------
if [[ "$os_name" == "Darwin" ]] && command -v mas >/dev/null 2>&1; then
  mas_bin=$(command -v mas)
  mas_ver=$(mas version 2>/dev/null | head -n 1)
  record_manager "system" "mas" "$mas_bin" "${mas_ver:--}" "mac-app-store"
  if [[ "$offline" -eq 0 ]]; then
    while IFS= read -r line; do
      [[ -z "$line" ]] && continue
      app_id=$(printf '%s' "$line" | awk '{print $1}')
      ver_pair=$(printf '%s' "$line" | grep -oE '\([^()]+\)$' | tr -d '()' || true)
      cur=$(printf '%s' "$ver_pair" | awk -F' -> ' '{print $1}')
      lat=$(printf '%s' "$ver_pair" | awk -F' -> ' '{print $2}')
      name=$(printf '%s' "$line" | sed -E 's/^[0-9]+[[:space:]]+//; s/[[:space:]]+\([^()]+\)$//')
      record_outdated "system" "mas" "${name:-$app_id}" "${cur:--}" "${lat:--}" "SAFE" "mas-upgrade:$app_id"
    done < <(mas outdated 2>/dev/null || true)
  fi
fi

# --- Linux OS Package Managers -----------------------------------------------
if [[ "$os_name" == "Linux" ]]; then
  for ltool in apt-get dnf pacman zypper apk snap flatpak; do
    if command -v "$ltool" >/dev/null 2>&1; then
      lbin=$(command -v "$ltool")
      lver=$("$ltool" --version 2>/dev/null | head -n 1 | awk '{print $NF}')
      note="linux-system-packages"
      case "$ltool" in
        apt-get|dnf|pacman|zypper|apk) note="requires-sudo-for-upgrade" ;;
      esac
      record_manager "system" "$ltool" "$lbin" "${lver:--}" "$note"
    fi
  done
fi

if command -v nix >/dev/null 2>&1; then
  nix_bin=$(command -v nix)
  nix_ver=$(nix --version 2>/dev/null | awk '{print $NF}')
  record_manager "system" "nix" "$nix_bin" "${nix_ver:--}" "nix-profile"
fi

# --- Python: uv, pipx, and Multi-Interpreter User Site-Packages --------------
if command -v uv >/dev/null 2>&1; then
  uv_bin=$(command -v uv)
  uv_ver=$(uv --version 2>/dev/null | awk '{print $2}')
  record_manager "python" "uv" "$uv_bin" "${uv_ver:--}" "uv-tool+uv-python"
  while IFS= read -r line; do
    case "$line" in
      ""|"-"*|*"No tools installed"*) continue ;;
    esac
    pkg=$(printf '%s' "$line" | awk '{print $1}')
    ver=$(printf '%s' "$line" | awk '{print $2}')
    [[ -n "$pkg" ]] && record_target "python" "uv-tool" "$pkg" "${ver:--}" "SAFE" "uv-tool-upgrade"
  done < <(uv tool list 2>/dev/null || true)
fi

if command -v pipx >/dev/null 2>&1; then
  pipx_bin=$(command -v pipx)
  pipx_ver=$(pipx --version 2>/dev/null | head -n 1)
  record_manager "python" "pipx" "$pipx_bin" "${pipx_ver:--}" "isolated-cli-venvs"
  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    pkg=$(printf '%s' "$line" | awk '{print $1}')
    ver=$(printf '%s' "$line" | awk '{print $2}')
    [[ -n "$pkg" ]] && record_target "python" "pipx" "$pkg" "${ver:--}" "SAFE" "pipx-upgrade-all"
  done < <(pipx list --short 2>/dev/null || true)
fi

# Discover distinct Python 3 interpreters across PATH and standard dirs.
py_search_dirs="${SYS_UPDATE_PY_DIRS:-}"
if [[ -z "$py_search_dirs" ]]; then
  py_search_dirs="${PATH}:/opt/homebrew/bin:/usr/local/bin:/usr/bin"
fi

seen_py_keys=""
IFS=':'
for pdir in $py_search_dirs; do
  unset IFS
  [[ -d "$pdir" ]] || continue
  for candidate in "$pdir"/python3 "$pdir"/python3.[0-9] "$pdir"/python3.[0-9][0-9]; do
    [[ -x "$candidate" && ! -d "$candidate" ]] || continue
    py_info=$("$candidate" -c '
import os, site, sys, sysconfig
ver = f"{sys.version_info.major}.{sys.version_info.minor}"
real = os.path.realpath(sys.executable)
usite = site.getusersitepackages()
has_usite = "yes" if (usite and os.path.isdir(usite) and any(os.scandir(usite))) else "no"
stdlib = sysconfig.get_path("stdlib") or ""
pep668 = "pep668" if (
    os.path.exists(os.path.join(stdlib, "EXTERNALLY-MANAGED")) or
    os.path.exists(os.path.join(sys.prefix, "EXTERNALLY-MANAGED"))
) else "writable"
has_pip = "yes"
try:
    import pip  # noqa
except Exception:
    has_pip = "no"
print(f"{real}\t{ver}\t{usite}\t{has_usite}\t{pep668}\t{has_pip}")
' 2>/dev/null || true)
    [[ -z "$py_info" ]] && continue
    IFS=$'\t' read -r py_real py_ver py_usite py_has_usite py_pep668 py_has_pip <<<"$py_info"
    py_key="${py_ver}@${py_usite}"
    case " $seen_py_keys " in
      *" $py_key "*) continue ;;
    esac
    seen_py_keys="${seen_py_keys:+$seen_py_keys }$py_key"
    [[ "$py_has_pip" == "yes" ]] || continue
    if [[ "$py_has_usite" == "yes" ]]; then
      record_manager "python" "pip-user-$py_ver" "$candidate" "$py_ver" "$py_pep668:user-site=$py_usite"
      if [[ "$py_pep668" == "pep668" ]]; then
        emit "TRAP" "python" "pep668-$py_ver" "$candidate enforces PEP 668; pass --user --break-system-packages for user-site updates"
      fi
      if [[ "$offline" -eq 0 ]]; then
        outdated_json=$("$candidate" -m pip list --user --outdated --format=json 2>/dev/null || true)
        if [[ -n "$outdated_json" && "$outdated_json" != "[]" ]]; then
          while IFS=$'\t' read -r pkg cur lat act detail; do
            [[ -z "$pkg" ]] && continue
            if [[ "$act" == "SKIP_CONSTRAINED" ]]; then
              emit "TRAP" "python" "pip-upper-bound-$py_ver" "$pkg $cur -> $lat blocked by installed requirement ($detail)"
            fi
            record_outdated "python" "pip-user-$py_ver" "$pkg" "$cur" "$lat" "$act" "$detail"
          done < <(OUTDATED_JSON="$outdated_json" "$candidate" -c '
import importlib.metadata as md, json, os, re

def norm(name):
    return re.sub(r"[-_.]+", "-", name).lower()

def parse_ver(v):
    nums = [int(x) for x in re.findall(r"\d+", v)]
    return tuple(nums)

outdated = json.loads(os.environ["OUTDATED_JSON"])
# Collect upper-bound constraints (<, <=, ==, ~=) across all installed packages.
constraints = {}
seen_dists = set()
for dist in md.distributions():
    dname = dist.metadata["Name"] or ""
    dver = dist.version or ""
    if (norm(dname), dver) in seen_dists:
        continue
    seen_dists.add((norm(dname), dver))
    for req in (dist.requires or []):
        # Drop extras/environment markers we cannot evaluate without packaging,
        # except skip conditional extra-only requirements (`; extra == ...`).
        if ";" in req:
            req_part, marker = req.split(";", 1)
            if "extra" in marker:
                continue
        else:
            req_part = req
        m = re.match(r"^\s*([A-Za-z0-9_.-]+)\s*(\[[^\]]*\])?\s*(.*)$", req_part)
        if not m:
            continue
        dep, _, spec = m.group(1), m.group(2), m.group(3).strip()
        if any(op in spec for op in ("<", "==", "~=")):
            constraints.setdefault(norm(dep), []).append((dname, dver, spec))

for item in outdated:
    pkg = item["name"]
    cur = item["version"]
    lat = item["latest_version"]
    blockers = []
    for req_by, req_ver, spec in constraints.get(norm(pkg), []):
        blocked = False
        for clause in spec.split(","):
            clause = clause.strip()
            m_lt = re.match(r"^<\s*([0-9][0-9A-Za-z_.-]*)$", clause)
            m_le = re.match(r"^<=\s*([0-9][0-9A-Za-z_.-]*)$", clause)
            m_eq = re.match(r"^==\s*([0-9][0-9A-Za-z_.*-]*)$", clause)
            if m_lt and parse_ver(lat) >= parse_ver(m_lt.group(1)):
                blocked = True
            elif m_le and parse_ver(lat) > parse_ver(m_le.group(1)):
                blocked = True
            elif m_eq and not m_eq.group(1).endswith(".*") and parse_ver(lat) != parse_ver(m_eq.group(1)):
                blocked = True
            elif clause.startswith("~="):
                blocked = True
        if blocked:
            blockers.append(f"{req_by}({pkg}{spec})")
    if blockers:
        print(f"{pkg}\t{cur}\t{lat}\tSKIP_CONSTRAINED\tconstrained-by:" + ",".join(blockers))
    else:
        print(f"{pkg}\t{cur}\t{lat}\tSAFE\tverify-with-pip-check")
' 2>/dev/null || true)
        fi
      fi
    fi
  done
done
unset IFS

# --- Go Global Binaries ($GOBIN / $GOPATH/bin) -------------------------------
if command -v go >/dev/null 2>&1; then
  go_bin=$(command -v go)
  go_ver=$(go version 2>/dev/null | awk '{print $3}')
  gobin_dir="${GOBIN:-}"
  [[ -z "$gobin_dir" ]] && gobin_dir="$(go env GOBIN 2>/dev/null || true)"
  [[ -z "$gobin_dir" ]] && gobin_dir="$(go env GOPATH 2>/dev/null || echo "$HOME/go")/bin"
  goprivate_val="${GOPRIVATE:-$(go env GOPRIVATE 2>/dev/null || true)}"
  record_manager "go" "go" "$go_bin" "${go_ver:--}" "gobin=$gobin_dir"
  if [[ -d "$gobin_dir" ]]; then
    for bin in "$gobin_dir"/*; do
      [[ -f "$bin" && -x "$bin" ]] || continue
      bname=$(basename -- "$bin")
      meta=$(go version -m "$bin" 2>/dev/null || true)
      if [[ -z "$meta" ]]; then
        record_target "go" "go-install" "$bname" "-" "SKIP_NON_GO" "not-a-go-binary"
        continue
      fi
      parsed=$(printf '%s\n' "$meta" | awk '
        $1 == "path" { pkg = $2 }
        $1 == "mod"  { mod = $2; ver = $3 }
        $1 == "=>"   { rep = 1 }
        END {
          printf "%s\t%s\t%s\t%s\n", (pkg ? pkg : "-"), (mod ? mod : "-"), (ver ? ver : "-"), (rep ? "yes" : "no")
        }
      ')
      IFS=$'\t' read -r g_pkg g_mod g_ver g_rep <<<"$parsed"
      if [[ "$g_pkg" == "-" || "$g_mod" == "-" ]]; then
        record_target "go" "go-install" "$bname" "$g_ver" "SKIP_NO_MODULE" "missing-module-metadata"
      elif [[ "$g_pkg" == "command-line-arguments" ]]; then
        emit "TRAP" "go" "go-local-file-build" "$bname was built via go build <file.go> (command-line-arguments); cannot go install"
        record_target "go" "go-install" "$bname" "$g_ver" "SKIP_LOCAL_BUILD" "command-line-arguments"
      elif [[ "$g_ver" == "(devel)" ]]; then
        emit "TRAP" "go" "go-devel-binary" "$bname ($g_pkg) is a local (devel) build; skipping so local binary is not clobbered"
        record_target "go" "go-install" "$bname" "$g_ver" "SKIP_LOCAL_DEVEL" "pkg=$g_pkg"
      elif [[ "$g_ver" == *"+dirty"* ]]; then
        emit "TRAP" "go" "go-dirty-binary" "$bname ($g_pkg@$g_ver) has +dirty local modifications; skipping"
        record_target "go" "go-install" "$bname" "$g_ver" "SKIP_DIRTY_BUILD" "pkg=$g_pkg"
      elif [[ "$g_rep" == "yes" ]]; then
        record_target "go" "go-install" "$bname" "$g_ver" "SKIP_REPLACE_MOD" "local-replace-directive:$g_pkg"
      elif [[ "$g_ver" =~ ^v0\.0\.0-[0-9]{14}-[0-9a-f]+$ || "$g_ver" =~ -0\.[0-9]{14}-[0-9a-f]+$ ]]; then
        emit "TRAP" "go" "go-pseudo-version" "$bname ($g_pkg@$g_ver) uses an untagged commit pseudo-version; skipping automatic @latest"
        record_target "go" "go-install" "$bname" "$g_ver" "SKIP_PSEUDO_VER" "pkg=$g_pkg"
      else
        priv_match=0
        if [[ -n "$goprivate_val" ]]; then
          IFS=','
          for pat in $goprivate_val; do
            unset IFS
            [[ -z "$pat" ]] && continue
            # shellcheck disable=SC2254
            case "$g_mod" in
              $pat|$pat/*) priv_match=1; break ;;
            esac
          done
          unset IFS
        fi
        if [[ "$priv_match" -eq 1 ]]; then
          record_target "go" "go-install" "$bname" "$g_ver" "SKIP_GOPRIVATE" "private-module:$g_pkg"
        else
          record_target "go" "go-install" "$bname" "$g_ver" "SAFE" "install:${g_pkg}@latest"
        fi
      fi
    done
  fi
fi

# --- Rust: rustup & cargo (.crates2.json) ------------------------------------
if command -v rustup >/dev/null 2>&1; then
  rustup_bin=$(command -v rustup)
  rustup_ver=$(rustup --version 2>/dev/null | head -n 1 | awk '{print $2}')
  record_manager "rust" "rustup" "$rustup_bin" "${rustup_ver:--}" "toolchains"
  if [[ "$offline" -eq 0 ]]; then
    while IFS= read -r line; do
      case "$line" in
        *"Update available"*|*"update available"*)
          tc=$(printf '%s' "$line" | awk '{print $1}')
          pair=$(printf '%s' "$line" | sed -E 's/.*update available:[[:space:]]*//I')
          cur=$(printf '%s' "$pair" | awk -F' -> ' '{print $1}' | awk '{print $1}')
          lat=$(printf '%s' "$pair" | awk -F' -> ' '{print $2}' | awk '{print $1}')
          record_outdated "rust" "rustup" "$tc" "${cur:--}" "${lat:--}" "SAFE" "rustup-update"
          ;;
      esac
    done < <(rustup check 2>/dev/null || true)
  fi
fi

if command -v cargo >/dev/null 2>&1; then
  cargo_bin=$(command -v cargo)
  cargo_ver=$(cargo --version 2>/dev/null | awk '{print $2}')
  has_binstall="no"
  command -v cargo-binstall >/dev/null 2>&1 && has_binstall="yes"
  cargo_home="${CARGO_HOME:-$HOME/.cargo}"
  crates2="$cargo_home/.crates2.json"
  record_manager "rust" "cargo" "$cargo_bin" "${cargo_ver:--}" "binstall=$has_binstall;cargo_home=$cargo_home"
  if command -v rustup >/dev/null 2>&1; then
    case "$cargo_bin" in
      *homebrew*|*linuxbrew*|*/Cellar/rust/*)
        emit "TRAP" "rust" "brew-rust-shadows-rustup" "cargo resolves to Homebrew ($cargo_bin) ahead of $cargo_home/bin while rustup is also installed"
        ;;
    esac
  fi
  cargo_list=$(cargo install --list 2>/dev/null || true)
  if [[ -n "$cargo_list" ]] && command -v python3 >/dev/null 2>&1; then
    while IFS=$'\t' read -r cname cver cact cdetail; do
      [[ -z "$cname" ]] && continue
      if [[ "$cact" == "SKIP_GIT_PINNED" || "$cact" == "SKIP_PATH_LOCAL" ]]; then
        emit "TRAP" "rust" "cargo-non-registry" "$cname $cver installed from non-registry source ($cdetail); skipping crates.io overwrite"
      fi
      record_target "rust" "cargo" "$cname" "$cver" "$cact" "$cdetail"
    done < <(CARGO_LIST="$cargo_list" CRATES2="$crates2" HAS_BINSTALL="$has_binstall" python3 -c '
import json, os, re

binstall = os.environ["HAS_BINSTALL"] == "yes"
crates2_path = os.environ.get("CRATES2", "")
feat_map = {}
if crates2_path and os.path.isfile(crates2_path):
    try:
        c2 = json.loads(open(crates2_path).read())
        for key, info in c2.get("installs", {}).items():
            name = key.split(" ", 1)[0]
            feats = info.get("features") or []
            no_def = bool(info.get("no_default_features"))
            flags = []
            if no_def:
                flags.append("--no-default-features")
            if feats:
                flags.append("--features=" + ",".join(feats))
            feat_map[name] = " ".join(flags) if flags else "default-features"
    except Exception:
        pass

for line in os.environ["CARGO_LIST"].splitlines():
    if not line or line[0].isspace():
        continue
    # Format: crate_name v1.2.3:  OR  crate_name v1.2.3 (source):
    m = re.match(r"^(\S+)\s+v?(\S+?)(?:\s+\(([^)]+)\))?:$", line.strip())
    if not m:
        continue
    name, ver, src = m.group(1), m.group(2), (m.group(3) or "")
    flag_str = feat_map.get(name, "default-features")
    if src.startswith("http://") or src.startswith("https://") or src.startswith("git+") or src.startswith("ssh://"):
        print(f"{name}\t{ver}\tSKIP_GIT_PINNED\tgit:{src}")
    elif src.startswith("/") or src.startswith("path+"):
        print(f"{name}\t{ver}\tSKIP_PATH_LOCAL\tpath:{src}")
    else:
        has_custom_flags = (flag_str != "default-features")
        tool_hint = "cargo-binstall" if (binstall and not has_custom_flags) else "cargo-install"
        print(f"{name}\t{ver}\tSAFE\t{tool_hint}:{flag_str}")
' 2>/dev/null || true)
  fi
fi

# --- JavaScript / Node (npm, pnpm, yarn, bun) --------------------------------
if command -v npm >/dev/null 2>&1; then
  npm_bin=$(command -v npm)
  npm_ver=$(npm --version 2>/dev/null | head -n 1)
  record_manager "javascript" "npm" "$npm_bin" "${npm_ver:--}" "global-packages"
  if [[ "$offline" -eq 0 ]]; then
    npm_out=$(npm outdated -g --json 2>/dev/null || true)
    if [[ -n "$npm_out" && "$npm_out" != "{}" ]] && command -v python3 >/dev/null 2>&1; then
      while IFS=$'\t' read -r pkg cur lat act detail; do
        [[ -z "$pkg" ]] && continue
        record_outdated "javascript" "npm" "$pkg" "$cur" "$lat" "$act" "$detail"
      done < <(NPM_OUT="$npm_out" python3 -c '
import json, os
data = json.loads(os.environ["NPM_OUT"])
if isinstance(data, dict) and "error" not in data:
    for pkg, info in sorted(data.items()):
        if not isinstance(info, dict):
            continue
        cur = str(info.get("current") or "-")
        wanted = str(info.get("wanted") or "-")
        lat = str(info.get("latest") or "-")
        if pkg == "corepack":
            print(f"{pkg}\t{cur}\t{lat}\tSKIP_BUNDLED\tbundled-with-node")
        else:
            print(f"{pkg}\t{cur}\t{lat}\tSAFE\twanted={wanted}")
' 2>/dev/null || true)
    fi
  fi
fi

if command -v pnpm >/dev/null 2>&1; then
  pnpm_bin=$(command -v pnpm)
  pnpm_raw=$(pnpm --version 2>&1 || true)
  pnpm_ver=$(printf '%s\n' "$pnpm_raw" | tail -n 1)
  pnpm_note="global-packages+self-update"
  if printf '%s' "$pnpm_raw" | grep -qi "running through Node.js"; then
    pnpm_note="node-fallback-shim;global-packages+self-update"
    emit "TRAP" "javascript" "pnpm-node-shim" "pnpm is running via Node.js fallback because its native binary postinstall script was skipped"
  fi
  record_manager "javascript" "pnpm" "$pnpm_bin" "${pnpm_ver:--}" "$pnpm_note"
fi

if command -v yarn >/dev/null 2>&1; then
  yarn_bin=$(command -v yarn)
  yarn_ver=$(yarn --version 2>/dev/null | head -n 1)
  case "$yarn_ver" in
    1.*) record_manager "javascript" "yarn" "$yarn_bin" "$yarn_ver" "yarn-classic-global" ;;
    *)   record_manager "javascript" "yarn" "$yarn_bin" "${yarn_ver:--}" "yarn-berry-no-global-subcommand" ;;
  esac
fi

if command -v bun >/dev/null 2>&1; then
  bun_bin=$(command -v bun)
  bun_ver=$(bun --version 2>/dev/null | head -n 1)
  record_manager "javascript" "bun" "$bun_bin" "${bun_ver:--}" "bun-upgrade+bun-update-g"
fi

# --- Ruby Gems (Filtering Homebrew Cellar / System Bundled Gems) -------------
if command -v gem >/dev/null 2>&1; then
  gem_bin=$(command -v gem)
  gem_ver=$(gem --version 2>/dev/null | head -n 1)
  gem_dir=$(gem env gemdir 2>/dev/null || true)
  user_gemdir=$(gem env user_gemhome 2>/dev/null || true)
  record_manager "ruby" "gem" "$gem_bin" "${gem_ver:--}" "gemdir=${gem_dir:--}"
  emit "TRAP" "ruby" "gem-bundled-cellar" "never run bare gem update; skip Cellar/system-only bundled gems (like rdoc) and run gem cleanup separately"
  if [[ "$offline" -eq 0 ]]; then
    while IFS= read -r line; do
      [[ -z "$line" ]] && continue
      # Format: name (1.0.0 < 1.1.0)
      gname=$(printf '%s' "$line" | awk '{print $1}')
      vers=$(printf '%s' "$line" | sed -E 's/^[^()]+\(([^()]+)\).*/\1/')
      gcur=$(printf '%s' "$vers" | awk -F' < ' '{print $1}')
      glat=$(printf '%s' "$vers" | awk -F' < ' '{print $2}')
      [[ -z "$gname" ]] && continue
      # Check whether gem is installed in writable gemdir or user_gemhome vs Cellar/system only.
      in_writable=0
      for d in "$gem_dir" "$user_gemdir"; do
        [[ -z "$d" ]] && continue
        if compgen -G "$d/specifications/${gname}-[0-9]*.gemspec" >/dev/null 2>&1; then
          in_writable=1
          break
        fi
      done
      if [[ "$in_writable" -eq 0 ]]; then
        record_outdated "ruby" "gem" "$gname" "${gcur:--}" "${glat:--}" "SKIP_BUNDLED" "bundled-default-gem:managed-by-ruby-package"
      else
        record_outdated "ruby" "gem" "$gname" "${gcur:--}" "${glat:--}" "SAFE" "gem-update-explicit:$gname"
      fi
    done < <(gem outdated 2>/dev/null || true)
  fi
fi

# --- Mobile, Cloud & Polyglot Frameworks -------------------------------------
if command -v flutter >/dev/null 2>&1; then
  fl_bin=$(command -v flutter)
  fl_real=$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$fl_bin" 2>/dev/null || printf '%s' "$fl_bin")
  fl_note="standalone-flutter-upgrade"
  if printf '%s\n' "$brew_casks_list" | grep -qx "flutter" || [[ "$fl_real" == *"/Caskroom/flutter/"* || "$fl_real" == *"/homebrew/"* ]]; then
    fl_note="managed-by-brew-cask:use-brew-upgrade-cask-flutter"
  fi
  record_manager "dart" "flutter" "$fl_bin" "-" "$fl_note"
fi

if command -v dart >/dev/null 2>&1; then
  dart_bin=$(command -v dart)
  dart_ver=$(dart --version 2>&1 | awk '{for(i=1;i<=NF;i++) if($i=="version:") print $(i+1)}')
  record_manager "dart" "dart-pub" "$dart_bin" "${dart_ver:--}" "dart-pub-global"
fi

if command -v dotnet >/dev/null 2>&1; then
  dn_bin=$(command -v dotnet)
  dn_ver=$(dotnet --version 2>/dev/null | head -n 1)
  record_manager "dotnet" "dotnet-tool" "$dn_bin" "${dn_ver:--}" "dotnet-tool-list-g"
fi

if command -v composer >/dev/null 2>&1; then
  comp_bin=$(command -v composer)
  comp_ver=$(composer --version 2>/dev/null | awk '{print $3}')
  record_manager "php" "composer" "$comp_bin" "${comp_ver:--}" "composer-global"
fi

if command -v gh >/dev/null 2>&1; then
  gh_bin=$(command -v gh)
  gh_ver=$(gh --version 2>/dev/null | head -n 1 | awk '{print $3}')
  record_manager "cli-plugins" "gh-extension" "$gh_bin" "${gh_ver:--}" "gh-extension-upgrade-all"
fi

if command -v mise >/dev/null 2>&1; then
  mise_bin=$(command -v mise)
  mise_ver=$(mise --version 2>/dev/null | awk '{print $1}')
  record_manager "toolchains" "mise" "$mise_bin" "${mise_ver:--}" "mise-upgrade"
fi

if command -v asdf >/dev/null 2>&1; then
  asdf_bin=$(command -v asdf)
  asdf_ver=$(asdf --version 2>/dev/null | head -n 1 | awk '{print $1}')
  record_manager "toolchains" "asdf" "$asdf_bin" "${asdf_ver:--}" "asdf-plugin-update-all"
fi

eco_count=0
if [[ -n "$ecosystems" ]]; then
  for _e in $ecosystems; do
    eco_count=$((eco_count + 1))
  done
fi

emit "SUMMARY" "managers=$n_managers ecosystems=$eco_count targets=$n_targets safe_targets=$n_safe_targets skipped_targets=$n_skipped_targets outdated=$n_outdated outdated_safe=$n_outdated_safe outdated_skipped=$n_outdated_skipped outdated_deferred=$n_outdated_deferred"
exit 0
