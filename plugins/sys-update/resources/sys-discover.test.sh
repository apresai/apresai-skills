#!/usr/bin/env bash
# Hermetic unit tests for sys-discover.sh.
# Runs entirely inside mktemp sandboxes with shimmed package managers (zero network).

set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
sut="$here/sys-discover.sh"
fails=0

pass() { printf 'ok: %s\n' "$1"; }
fail() { printf 'FAIL: %s: %s\n' "$1" "$2"; fails=$((fails + 1)); }

assert_contains() {
  local name="$1" hay="$2" needle="$3"
  if printf '%s\n' "$hay" | grep -qF -- "$needle"; then
    pass "$name"
  else
    fail "$name" "missing '$needle' in output"
  fi
}

assert_no_empty_fields() {
  local name="$1" out="$2"
  local bad=""
  bad=$(printf '%s\n' "$out" | awk '
    NF == 0 { print "blank line at " NR }
    /^\t|\t$|\t\t/ { print "empty tab cell at line " NR ": " $0 }
  ')
  if [[ -n "$bad" ]]; then
    fail "$name" "$bad"
  else
    pass "$name"
  fi
}

assert_summary_math() {
  local name="$1" out="$2"
  local sum
  sum=$(printf '%s\n' "$out" | grep '^SUMMARY	' | tail -n 1 || true)
  if [[ -z "$sum" ]]; then
    fail "$name" "missing SUMMARY record"
    return
  fi
  if SUM_LINE="$sum" python3 -c '
import os, sys
kv = dict(p.split("=", 1) for p in os.environ["SUM_LINE"].split("\t", 1)[1].split())
t = int(kv["targets"]) == int(kv["safe_targets"]) + int(kv["skipped_targets"])
o = int(kv["outdated"]) == int(kv["outdated_safe"]) + int(kv["outdated_skipped"]) + int(kv["outdated_deferred"])
sys.exit(0 if (t and o) else 1)
'; then
    pass "$name"
  else
    fail "$name" "counter mismatch in: $sum"
  fi
}

make_base_bin() {
  local bdir="$1"
  mkdir -p "$bdir"
  local util p
  for util in bash sh awk sed grep tr head tail cut sort wc cat printf uname basename dirname realpath; do
    p=$(command -v "$util" 2>/dev/null || true)
    [[ -n "$p" && -x "$p" ]] && ln -sf "$p" "$bdir/$util"
  done
  local py3
  py3=$(command -v python3 2>/dev/null || true)
  [[ -n "$py3" ]] && ln -sf "$py3" "$bdir/python3"
}

# --- Case 1: Bad flag exits 2 ------------------------------------------------
out=$(bash "$sut" --not-a-flag 2>&1)
rc=$?
if [[ "$rc" -eq 2 ]]; then
  pass "unknown-flag-exits-2"
else
  fail "unknown-flag-exits-2" "expected exit 2, got $rc ($out)"
fi

# --- Case 2: Full multi-ecosystem sandbox (macOS + Warp active) --------------
sb=$(mktemp -d)
trap 'rm -rf "$sb"' EXIT
make_base_bin "$sb/bin"
mkdir -p "$sb/home" "$sb/gobin" "$sb/cargo" "$sb/gemdir/specifications" "$sb/usergem/specifications" "$sb/pybin"

# Mock brew: outdated formula, pinned formula, safe cask, active host cask (warp), flutter cask
cat > "$sb/bin/brew" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  --version) echo "Homebrew 5.0.0" ;;
  --prefix) echo "$sb/homebrew" ;;
  list)
    if [[ "$*" == *"--versions"* ]]; then
      exit 1
    fi
    printf 'flutter\nwarp\ngcloud-cli\n'
    ;;
  outdated)
    cat <<'JSON'
{
  "formulae": [
    {"name": "ripgrep", "installed_versions": ["14.1.0"], "current_version": "14.1.1", "pinned": false},
    {"name": "node@20", "installed_versions": ["20.11.0"], "current_version": "20.12.0", "pinned": true}
  ],
  "casks": [
    {"name": "warp", "installed_versions": ["0.1.0"], "current_version": "0.2.0"},
    {"name": "gcloud-cli", "installed_versions": ["592.0.0"], "current_version": "593.0.0"}
  ]
}
JSON
    ;;
esac
EOF
chmod +x "$sb/bin/brew"

# Mock flutter (installed via brew cask)
cat > "$sb/bin/flutter" <<'EOF'
#!/usr/bin/env bash
echo "Flutter 3.50.0"
EOF
chmod +x "$sb/bin/flutter"

# Mock go + 6 binaries in $sb/gobin covering every classification branch
for gbin in gopls localcli dirtypod localfile replaced privtool; do
  printf '#!/bin/sh\nexit 0\n' > "$sb/gobin/$gbin"
  chmod +x "$sb/gobin/$gbin"
done

cat > "$sb/bin/go" <<EOF
#!/usr/bin/env bash
case "\${1:-}" in
  version)
    if [[ "\${2:-}" == "-m" ]]; then
      target=\$(basename "\${3:-}")
      case "\$target" in
        gopls)
          printf 'gopls: go1.24.0\n\tpath\tgolang.org/x/tools/gopls\n\tmod\tgolang.org/x/tools/gopls\tv0.24.0\th1:abc\n' ;;
        localcli)
          printf 'localcli: go1.24.0\n\tpath\tgithub.com/acme/ccamp/cli\n\tmod\tgithub.com/acme/ccamp/cli\t(devel)\n' ;;
        dirtypod)
          printf 'dirtypod: go1.24.0\n\tpath\tgithub.com/acme/podcaster/cmd/pod\n\tmod\tgithub.com/acme/podcaster\tv0.1.0+dirty\n' ;;
        localfile)
          printf 'localfile: go1.24.0\n\tpath\tcommand-line-arguments\n\tmod\tcommand-line-arguments\t(devel)\n' ;;
        replaced)
          printf 'replaced: go1.24.0\n\tpath\texample.com/tool/cmd/tool\n\tmod\texample.com/tool\tv1.2.0\n\t=>\t../local-tool\t(devel)\n' ;;
        privtool)
          printf 'privtool: go1.24.0\n\tpath\tgithub.com/corp-internal/sec/cmd/sec\n\tmod\tgithub.com/corp-internal/sec\tv1.4.2\n' ;;
      esac
    else
      echo "go version go1.24.0 darwin/arm64"
    fi
    ;;
  env)
    case "\${2:-}" in
      GOBIN) echo "$sb/gobin" ;;
      GOPATH) echo "$sb/go" ;;
      GOPRIVATE) echo "github.com/corp-internal/*" ;;
    esac
    ;;
esac
EOF
chmod +x "$sb/bin/go"

# Mock cargo + cargo-binstall + .crates2.json
cat > "$sb/bin/cargo-binstall" <<'EOF'
#!/usr/bin/env bash
echo "cargo-binstall 1.27.0"
EOF
chmod +x "$sb/bin/cargo-binstall"

cat > "$sb/bin/cargo" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  --version) echo "cargo 1.100.0" ;;
  install)
    cat <<'LIST'
cargo-nextest v0.9.152:
    cargo-nextest
diesel_cli v2.4.0:
    diesel
cargo-bundle v0.5.1 (https://github.com/burtonageo/cargo-bundle?rev=ae4c76e9#ae4c76e9):
    cargo-bundle
local-crate v0.1.0 (/Users/dev/local-crate):
    local-crate
LIST
    ;;
esac
EOF
chmod +x "$sb/bin/cargo"

cat > "$sb/cargo/.crates2.json" <<'EOF'
{
  "installs": {
    "cargo-nextest 0.9.137 (registry+https://github.com/rust-lang/crates.io-index)": {
      "features": [],
      "no_default_features": false
    },
    "diesel_cli 2.3.10 (registry+https://github.com/rust-lang/crates.io-index)": {
      "features": ["postgres"],
      "no_default_features": true
    }
  }
}
EOF

# Mock gem: bundler in writable gemdir, rdoc only in read-only Cellar
touch "$sb/gemdir/specifications/bundler-4.0.23.gemspec"
cat > "$sb/bin/gem" <<EOF
#!/usr/bin/env bash
case "\${1:-}" in
  --version) echo "4.0.23" ;;
  env)
    case "\${2:-}" in
      gemdir) echo "$sb/gemdir" ;;
      user_gemhome) echo "$sb/usergem" ;;
    esac
    ;;
  outdated)
    printf 'bundler (4.0.23 < 4.0.24)\nrdoc (7.0.4 < 8.1.0)\n'
    ;;
esac
EOF
chmod +x "$sb/bin/gem"

# Mock pnpm warning about Node.js fallback shim
cat > "$sb/bin/pnpm" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then
  echo "pnpm is running through Node.js because the script that installs its native binary was skipped." >&2
  echo "12.18.0"
fi
EOF
chmod +x "$sb/bin/pnpm"

# Mock Python interpreter in $sb/pybin with PEP 668 + upper-bound constraint on tenacity
mkdir -p "$sb/usite/pkg" "$sb/stdlib"
touch "$sb/stdlib/EXTERNALLY-MANAGED"
cat > "$sb/pybin/python3.15" <<EOF
#!/usr/bin/env bash
if [[ "\${1:-}" == "-m" && "\${2:-}" == "pip" ]]; then
  echo '[{"name": "tenacity", "version": "9.1.4", "latest_version": "9.2.1"}, {"name": "PyJWT", "version": "2.11.0", "latest_version": "2.15.1"}]'
  exit 0
fi
if [[ "\${1:-}" == "-c" ]]; then
  code="\${2:-}"
  if printf '%s' "\$code" | grep -q "EXTERNALLY-MANAGED"; then
    printf '$sb/pybin/python3.15\t3.15\t$sb/usite\tyes\tpep668\tyes\n'
    exit 0
  fi
  # Simulate importlib.metadata with google-genai requiring tenacity<9.2.0,>=8.2.3
  exec "$sb/bin/python3" -c '
import json, os, re

class FakeDist:
    def __init__(self, name, ver, reqs):
        self.metadata = {"Name": name}
        self.version = ver
        self.requires = reqs

dists = [
    FakeDist("google-genai", "3.3.0", ["tenacity<9.2.0,>=8.2.3", "pydantic>=2.0"]),
    FakeDist("tenacity", "9.1.4", []),
    FakeDist("PyJWT", "2.11.0", ["cryptography>=41.0; extra == \"crypto\""]),
]

def norm(name):
    return re.sub(r"[-_.]+", "-", name).lower()

def parse_ver(v):
    return tuple(int(x) for x in re.findall(r"\d+", v))

outdated = json.loads(os.environ["OUTDATED_JSON"])
constraints = {}
for dist in dists:
    for req in dist.requires:
        if ";" in req:
            req_part, marker = req.split(";", 1)
            if "extra" in marker:
                continue
        else:
            req_part = req
        m = re.match(r"^\s*([A-Za-z0-9_.-]+)\s*(\[[^\]]*\])?\s*(.*)$", req_part)
        if m and any(op in m.group(3) for op in ("<", "==", "~=")):
            constraints.setdefault(norm(m.group(1)), []).append((dist.metadata["Name"], dist.version, m.group(3).strip()))

for item in outdated:
    pkg, cur, lat = item["name"], item["version"], item["latest_version"]
    blockers = []
    for req_by, _, spec in constraints.get(norm(pkg), []):
        for clause in spec.split(","):
            clause = clause.strip()
            m_lt = re.match(r"^<\s*([0-9][0-9A-Za-z_.-]*)$", clause)
            if m_lt and parse_ver(lat) >= parse_ver(m_lt.group(1)):
                blockers.append(f"{req_by}({pkg}{spec})")
    if blockers:
        print(f"{pkg}\t{cur}\t{lat}\tSKIP_CONSTRAINED\tconstrained-by:" + ",".join(blockers))
    else:
        print(f"{pkg}\t{cur}\t{lat}\tSAFE\tverify-with-pip-check")
'
fi
EOF
chmod +x "$sb/pybin/python3.15"

full_out=$(
  env -i \
    HOME="$sb/home" \
    PATH="$sb/bin" \
    GOBIN="$sb/gobin" \
    GOPRIVATE="github.com/corp-internal/*" \
    CARGO_HOME="$sb/cargo" \
    SYS_UPDATE_PY_DIRS="$sb/pybin" \
    SYS_UPDATE_UNAME_S="Darwin" \
    SYS_UPDATE_UNAME_M="arm64" \
    TERM_PROGRAM="WarpTerminal" \
    bash "$sut"
)
rc=$?
if [[ "$rc" -eq 0 ]]; then
  pass "darwin-sandbox-exit-0"
else
  fail "darwin-sandbox-exit-0" "got exit $rc"
fi

assert_no_empty_fields "darwin-no-empty-fields" "$full_out"
assert_summary_math "darwin-summary-math" "$full_out"

# Active host terminal cask deferred, non-active cask safe, pinned formula skipped
assert_contains "brew-defer-active-warp" "$full_out" $'OUTDATED\tsystem\tbrew-cask\twarp\t0.1.0\t0.2.0\tDEFER_ACTIVE_APP'
assert_contains "brew-safe-gcloud-cask" "$full_out" $'OUTDATED\tsystem\tbrew-cask\tgcloud-cli\t592.0.0\t593.0.0\tSAFE'
assert_contains "brew-skip-pinned-formula" "$full_out" $'OUTDATED\tsystem\tbrew-formula\tnode@20\t20.11.0\t20.12.0\tSKIP_PINNED'

# Go binary safety classifications
assert_contains "go-safe-semver" "$full_out" $'TARGET\tgo\tgo-install\tgopls\tv0.24.0\tSAFE\tinstall:golang.org/x/tools/gopls@latest'
assert_contains "go-skip-devel" "$full_out" $'TARGET\tgo\tgo-install\tlocalcli\t(devel)\tSKIP_LOCAL_DEVEL'
assert_contains "go-skip-dirty" "$full_out" $'TARGET\tgo\tgo-install\tdirtypod\tv0.1.0+dirty\tSKIP_DIRTY_BUILD'
assert_contains "go-skip-local-file" "$full_out" $'TARGET\tgo\tgo-install\tlocalfile\t(devel)\tSKIP_LOCAL_BUILD'
assert_contains "go-skip-replace" "$full_out" $'TARGET\tgo\tgo-install\treplaced\tv1.2.0\tSKIP_REPLACE_MOD'
assert_contains "go-skip-goprivate" "$full_out" $'TARGET\tgo\tgo-install\tprivtool\tv1.4.2\tSKIP_GOPRIVATE'

# Cargo: live version from `cargo install --list` + custom features from `.crates2.json`
assert_contains "cargo-binstall-default-feats" "$full_out" $'TARGET\trust\tcargo\tcargo-nextest\t0.9.152\tSAFE\tcargo-binstall:default-features'
assert_contains "cargo-custom-feats-preserved" "$full_out" $'TARGET\trust\tcargo\tdiesel_cli\t2.4.0\tSAFE\tcargo-install:--no-default-features --features=postgres'
assert_contains "cargo-skip-git-pinned" "$full_out" $'TARGET\trust\tcargo\tcargo-bundle\t0.5.1\tSKIP_GIT_PINNED'
assert_contains "cargo-skip-path-local" "$full_out" $'TARGET\trust\tcargo\tlocal-crate\t0.1.0\tSKIP_PATH_LOCAL'

# Ruby: writable site gem safe, Cellar-only bundled gem skipped
assert_contains "gem-safe-site-gem" "$full_out" $'OUTDATED\truby\tgem\tbundler\t4.0.23\t4.0.24\tSAFE\tgem-update-explicit:bundler'
assert_contains "gem-skip-bundled-rdoc" "$full_out" $'OUTDATED\truby\tgem\trdoc\t7.0.4\t8.1.0\tSKIP_BUNDLED'

# Python: PEP 668 + upper-bound constraint trap
assert_contains "py-pep668-trap" "$full_out" $'TRAP\tpython\tpep668-3.15'
assert_contains "py-skip-constrained-tenacity" "$full_out" $'OUTDATED\tpython\tpip-user-3.15\ttenacity\t9.1.4\t9.2.1\tSKIP_CONSTRAINED'
assert_contains "py-safe-unconstrained-pyjwt" "$full_out" $'OUTDATED\tpython\tpip-user-3.15\tPyJWT\t2.11.0\t2.15.1\tSAFE'

# Flutter cask detection + pnpm shim trap
assert_contains "flutter-cask-detected" "$full_out" "managed-by-brew-cask:use-brew-upgrade-cask-flutter"
assert_contains "brew-cask-metadata-trap" "$full_out" $'TRAP\tsystem\tbrew-cask-metadata-error'
assert_contains "pnpm-node-shim-trap" "$full_out" $'TRAP\tjavascript\tpnpm-node-shim'

# --- Case 3: Linux + --offline mode ------------------------------------------
lsb=$(mktemp -d)
make_base_bin "$lsb/bin"
cat > "$lsb/bin/apt-get" <<'EOF'
#!/usr/bin/env bash
echo "apt 2.7.14"
EOF
cat > "$lsb/bin/flatpak" <<'EOF'
#!/usr/bin/env bash
echo "Flatpak 1.15.6"
EOF
chmod +x "$lsb/bin/apt-get" "$lsb/bin/flatpak"

linux_out=$(
  env -i \
    HOME="$lsb" \
    PATH="$lsb/bin" \
    SYS_UPDATE_PY_DIRS="$lsb/none" \
    SYS_UPDATE_UNAME_S="Linux" \
    SYS_UPDATE_UNAME_M="x86_64" \
    bash "$sut" --offline
)
assert_no_empty_fields "linux-offline-no-empty-fields" "$linux_out"
assert_summary_math "linux-offline-summary-math" "$linux_out"
assert_contains "linux-apt-sudo-note" "$linux_out" $'MANAGER\tsystem\tapt-get\t'"$lsb/bin/apt-get"$'\t2.7.14\trequires-sudo-for-upgrade'
assert_contains "linux-flatpak-detected" "$linux_out" $'MANAGER\tsystem\tflatpak\t'"$lsb/bin/flatpak"$'\t1.15.6\tlinux-system-packages'
rm -rf "$lsb"

exit "$fails"
