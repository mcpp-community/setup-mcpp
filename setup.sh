#!/usr/bin/env bash
# setup.sh: the steps of action.yml. One script serves Linux, macOS and
# Windows (Git Bash on the hosted runners).
#
#   setup.sh resolve   versions and digests that name the cache
#   setup.sh install   xlings, then mcpp (or the candidate of a run), then the requested toolchains
#
# Inputs arrive as SETUP_MCPP_* environment variables (action.yml).
set -euo pipefail

version="${SETUP_MCPP_VERSION:-latest}"
version="${version#v}"

# The run of mcpp-community/mcpp that keeps the newest candidate of a branch, or nothing. The branch is
# that repository's own: a fork may have one of the same name, and what it built is not mcpp's.
newest_run_of() {
  BRANCH="$1" gh api --method GET repos/mcpp-community/mcpp/actions/artifacts -f name=release-openkal -f per_page=100 \
    --jq '[.artifacts[] | select((.expired | not) and .workflow_run.head_branch == env.BRANCH and .workflow_run.head_repository_id == .workflow_run.repository_id)] | sort_by(.created_at) | last | .workflow_run.id // empty'
}
if [ -n "${SETUP_MCPP_CANDIDATE:-}" ]; then
  run="$(newest_run_of "$SETUP_MCPP_CANDIDATE")"
  if [ -n "$run" ]; then version="run:$run"; fi
  echo "setup-mcpp: mcpp's branch $SETUP_MCPP_CANDIDATE keeps ${run:+the candidate of run }${run:-no candidate}: mcpp $version"
fi

candidate=
case "$version" in
  run:*) candidate="${version#run:}"
         case "$candidate" in '' | *[!0-9]*) echo "::error::setup-mcpp: '$version' names no run: write run:<its number>"; exit 1 ;; esac ;;
esac
xlings_version="${SETUP_MCPP_XLINGS_VERSION:-latest}"
xlings_version="${xlings_version#v}"
mirror="${SETUP_MCPP_MIRROR:-GLOBAL}"
toolchains="${SETUP_MCPP_TOOLCHAINS:-}"

case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN*) windows=1; home="$USERPROFILE"; exe=.exe ;;
  *)                        windows=0; home="$HOME";        exe=   ;;
esac
# Git Bash converts a POSIX path in an argument for a native program (curl,
# xlings, mcpp); a workflow may turn that off for its own steps, and this
# script's paths (mktemp's /tmp/...) then reach curl unconverted and cannot be
# written. The conversion is this script's convention, whatever the caller's.
if [ "$windows" = 1 ]; then unset MSYS_NO_PATHCONV MSYS2_ARG_CONV_EXCL; fi
bin="$home/.xlings/subos/current/bin"
xlings="$bin/xlings$exe"
workspace="${GITHUB_WORKSPACE:-$PWD}"

out() { echo "$1=$2" >> "$GITHUB_OUTPUT"; }
log() { echo "setup-mcpp: $*"; }
die() { echo "::error::setup-mcpp: $*"; exit 1; }

# Highest release tag (vYYYY.M.D.N) of a GitHub repository. `git ls-remote`
# needs no API token and is not rate limited.
latest_tag() {
  git ls-remote --tags --refs "https://github.com/$1" \
    | sed -n 's#.*refs/tags/v\([0-9][0-9.]*\)$#\1#p' \
    | sort -t. -k1,1n -k2,2n -k3,3n -k4,4n | tail -1
}

# Runs "$@" up to three times, thirty seconds apart.
retry() {
  local n
  for n in 1 2 3; do
    "$@" && return 0
    [ "$n" = 3 ] || { log "attempt $n failed; retrying"; sleep 30; }
  done
  return 1
}

# THE MCPP A CHECKOUT DECLARES (mcpp#1115 W2a). A checkout whose xlings project file (xlings.toml,
# or the .xlings.json xlings writes it from) names mcpp has mcpp in the project's environment: in the
# checkout a shim answers with the release the file names, installed in the project, and an mcpp
# installed in the home is not that environment. The release the file names, or empty; a
# .xlings.json with `"projectScope": false` declares tools without making its directory a project.
declared_mcpp() {
  local toml="$workspace/xlings.toml" json="$workspace/.xlings.json"
  if [ -f "$toml" ]; then
    awk '
      /^[[:space:]]*\[/ { deps = ($1 == "[dependencies]"); next }
      deps && /^[[:space:]]*"?(xim:)?mcpp"?[[:space:]]*=/ {
        v = $0; sub(/^[^=]*=[[:space:]]*/, "", v)
        if (v ~ /^\{/) {
          if (!match(v, /version[[:space:]]*=[[:space:]]*"[^"]*"/)) exit
          v = substr(v, RSTART, RLENGTH); sub(/^[^"]*"/, "", v)
        } else sub(/^"/, "", v)
        sub(/".*$/, "", v); print v; exit
      }' "$toml"
  elif [ -f "$json" ] && ! grep -Eq '"projectScope"[[:space:]]*:[[:space:]]*false' "$json"; then
    grep -Eo '"(xim:)?mcpp"[[:space:]]*:[[:space:]]*"[^"]*"' "$json" | head -1 | sed -E 's/.*"([^"]*)"$/\1/'
  fi
}

resolve() {
  local mv="$version" xv="$xlings_version" declared
  declared="$(declared_mcpp)"
  [ -z "$candidate" ] || mv="run-$candidate"
  [ -z "$declared" ] || [ "$mv" != latest ] || mv="$declared"
  [ "$mv" != latest ] || mv="$(latest_tag mcpp-community/mcpp)"
  [ "$xv" != latest ] || xv="$(latest_tag openxlings/xlings)"
  [ -n "$mv" ] && [ -n "$xv" ] || die "cannot resolve the latest release tags"
  out mcpp "$mv"
  out xlings "$xv"
  # The toolchain list belongs to the cache: a cache saved before a line was
  # added would never gain that toolchain.
  out toolchains "$(printf '%s' "$toolchains" | git hash-object --stdin | cut -c1-12)"
}

install_xlings() {
  if [ -x "$xlings" ]; then
    local have
    have="$("$xlings" --version 2>/dev/null | head -1 | awk '{print $2}')"
    if [ "$xlings_version" = latest ] || [ "$have" = "$xlings_version" ]; then
      log "xlings $have present"
      return 0
    fi
  fi
  local tmp script
  tmp="$(mktemp -d)"
  if [ "$xlings_version" = latest ]; then export XLINGS_VERSION=; else export XLINGS_VERSION="$xlings_version"; fi
  export XLINGS_NON_INTERACTIVE=1
  if [ "$windows" = 1 ]; then
    script="$tmp/quick_install.ps1"
    retry curl -fsSL -o "$script" https://raw.githubusercontent.com/openxlings/xlings/main/tools/other/quick_install.ps1
    retry pwsh -NoProfile -ExecutionPolicy Bypass -File "$(cygpath -w "$script")"
  else
    script="$tmp/quick_install.sh"
    retry curl -fsSL -o "$script" https://raw.githubusercontent.com/openxlings/xlings/main/tools/other/quick_install.sh
    retry bash "$script" < /dev/null
  fi
  [ -x "$xlings" ] || die "xlings is not at $xlings after installation"
}

# The index is refreshed before every attempt but the first of a pinned
# version; the third attempt reads the CN mirror (GitCode), the fourth fetches
# the index with git. The requested mirror is restored afterwards.
install_mcpp() {
  local spec=mcpp attempt
  [ "$version" = latest ] || spec="mcpp@$version"
  "$xlings" config --mirror "$mirror" > /dev/null
  for attempt in 1 2 3 4; do
    case "$attempt" in
      1) [ "$version" != latest ] || "$xlings" update || true ;;
      2) "$xlings" update || true ;;
      3) "$xlings" config --mirror CN > /dev/null; "$xlings" update || true ;;
      4) XLINGS_INDEX_SOURCE=git "$xlings" update || true ;;
    esac
    if "$xlings" install "$spec" -y -u -g; then
      "$xlings" config --mirror "$mirror" > /dev/null
      return 0
    fi
    sleep $((attempt * 15))
  done
  "$xlings" config --mirror "$mirror" > /dev/null
  die "xlings could not install $spec"
}

# The project's environment made in the checkout: `xlings install` there installs what its file
# declares, mcpp among it, with the same attempts as install_mcpp. xlings brings a .xlings.json
# forward to xlings.toml as it does so (the file it reads from then on).
install_project() {
  local attempt
  for attempt in 1 2 3; do
    [ "$attempt" = 1 ] || "$xlings" update || true
    if (cd "$workspace" && "$xlings" install -y); then return 0; fi
    sleep $((attempt * 15))
  done
  die "xlings could not set up the project in $workspace"
}

# The mirror reaches mcpp's own registry through `mcpp self config --mirror`.
# From mcpp 2026.12.20.1 an mcpp installed through xlings reuses that xlings as
# its provider (docs/25 §5), the mirror is the xlings' and mcpp refuses to set
# it (`provider-not-owned`): install_mcpp has set it there already, so that
# refusal, and only that one, is the mirror being in place. Any other failure
# stops the action.
set_mcpp_mirror() {
  local out
  if out="$("$1" self config --mirror "$mirror" 2>&1)"; then
    [ -z "$out" ] || printf '%s\n' "$out"
    return 0
  fi
  case "$out" in
    *provider-not-owned*) log "the mirror is $mirror in the xlings that is mcpp's provider" ;;
    *) printf '%s\n' "$out" >&2; die "mcpp self config --mirror $mirror failed" ;;
  esac
}

# A CANDIDATE is the openkal bundle a CI run of mcpp-community/mcpp built, which its release publishes
# unchanged: what a release would break in a repository is found while it can still be corrected. No
# index lists it, so it is unpacked and placed on PATH, before the xlings that would have installed it and
# that the workflow may use for other tools. The run keeps the artifact for some days.
install_candidate() {
  local dir="${RUNNER_TEMP:-/tmp}/setup-mcpp-run-$candidate" n bundle
  [ "$windows" = 0 ] || dir="$(cygpath -u "$dir")"
  for n in 1 2 3; do
    rm -rf "$dir"
    gh run download "$candidate" -R mcpp-community/mcpp -n release-openkal -D "$dir" && break
    [ "$n" != 3 ] || die "run $candidate of mcpp-community/mcpp gave no artifact release-openkal"
    sleep $((n * 15))
  done
  bundle="$(find "$dir" -maxdepth 1 -name 'mcpp-[0-9]*-openkal-bundle.tar.gz')"
  [ -f "$bundle" ] || die "the artifact of run $candidate holds no openkal bundle"
  tar -xzf "$bundle" -C "$dir"
  rm -f "$dir"/*.tar.gz "$dir"/*.okb
  bin="${bundle%.tar.gz}/bin"
  [ -x "$bin/mcpp$exe" ] || die "the bundle of run $candidate holds no mcpp$exe"
}

# A directory of programs, before those that are on PATH, for this script and for the steps that follow.
on_path() {
  export PATH="$1:$PATH"
  if [ "$windows" = 1 ]; then cygpath -w "$1"; else echo "$1"; fi >> "$GITHUB_PATH"
}

install() {
  local declared=
  [ -n "$candidate" ] || declared="$(declared_mcpp)"
  if [ -n "$declared" ]; then
    [ "$version" = latest ] || [ "$version" = "$declared" ] \
      || die "the checkout declares mcpp $declared in its xlings project file, and the version input asks for $version: state one release"
    version="$declared"
    log "the checkout declares mcpp $declared: it is installed in the project and in the home"
  fi
  install_xlings
  on_path "$bin"
  if [ -n "$candidate" ]; then install_candidate; on_path "$bin"; else install_mcpp; fi
  [ -z "$declared" ] || install_project

  local mcpp="$bin/mcpp$exe" have
  have="$("$mcpp" --version | head -1 | awk '{print $2}')"
  [ -n "$candidate" ] || [ "$version" = latest ] || [ "$have" = "$version" ] \
    || die "mcpp $version was requested, $have is active"
  if [ -n "$declared" ]; then
    local there
    there="$(cd "$workspace" && "$mcpp" --version | head -1 | awk '{print $2}')"
    [ "$there" = "$declared" ] || die "the checkout declares mcpp $declared, and $there is active in it"
  fi
  set_mcpp_mirror "$mcpp"

  local line
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%%#*}"
    # shellcheck disable=SC2086  # each line is one argument list
    set -- $line
    [ "$#" -gt 0 ] || continue
    log "mcpp toolchain install $*"
    retry "$mcpp" toolchain install "$@"
  done <<< "$toolchains"

  out version "$have"
  log "mcpp $have ready"
}

case "${1:-}" in
  resolve) resolve ;;
  install) install ;;
  *) die "usage: setup.sh resolve|install" ;;
esac
