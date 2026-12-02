#!/usr/bin/env bash
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CATALOG_PATH="${SCRIPT_DIR}/apps.json"
FAILED=()

step() {
  printf '\n==> %s\n' "$1"
}

fail_add() {
  FAILED+=("$1")
  printf 'Failed: %s\n' "$1" >&2
}

require_macos() {
  if [[ "$(uname -s)" != "Darwin" ]]; then
    printf 'This script only runs on macOS.\n' >&2
    exit 1
  fi
}

ensure_brew_path() {
  if [[ -x /opt/homebrew/bin/brew ]]; then
    eval "$(/opt/homebrew/bin/brew shellenv)"
    return
  fi

  if [[ -x /usr/local/bin/brew ]]; then
    eval "$(/usr/local/bin/brew shellenv)"
  fi
}

install_homebrew_if_needed() {
  if command -v brew >/dev/null 2>&1; then
    return
  fi

  step 'Installing Homebrew...'
  NONINTERACTIVE=1 /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
  ensure_brew_path

  if ! command -v brew >/dev/null 2>&1; then
    printf 'Homebrew install finished but brew is not on PATH.\n' >&2
    exit 1
  fi
}

ensure_jq() {
  if command -v jq >/dev/null 2>&1; then
    return
  fi

  step 'Installing jq...'
  brew install jq
}

write_brewfile() {
  local brewfile_path="$1"
  local skipped=()

  : >"${brewfile_path}"

  while IFS= read -r row; do
    local name brew_id brew_kind run_cmd
    name="$(jq -r '.name' <<<"${row}")"
    brew_id="$(jq -r '.brew // empty' <<<"${row}")"
    brew_kind="$(jq -r '.brewKind // empty' <<<"${row}")"
    run_cmd="$(jq -r '.run // empty' <<<"${row}")"

    if [[ -n "${run_cmd}" ]]; then
      skipped+=("${name}")
      continue
    fi

    if [[ -z "${brew_id}" ]]; then
      skipped+=("${name}")
      continue
    fi

    case "${brew_kind}" in
      formula)
        printf 'brew "%s"\n' "${brew_id}" >>"${brewfile_path}"
        ;;
      cask)
        printf 'cask "%s"\n' "${brew_id}" >>"${brewfile_path}"
        ;;
      *)
        skipped+=("${name}")
        ;;
    esac
  done < <(jq -c '.apps[]' "${CATALOG_PATH}")

  if ((${#skipped[@]} > 0)); then
    step 'Skipping Windows-only or unsupported apps on Mac:'
    for name in "${skipped[@]}"; do
      printf ' - %s\n' "${name}"
    done
  fi
}

main() {
  require_macos

  if [[ ! -f "${CATALOG_PATH}" ]]; then
    printf 'Catalog not found: %s\n' "${CATALOG_PATH}" >&2
    exit 1
  fi

  ensure_brew_path
  install_homebrew_if_needed
  ensure_jq

  local brewfile
  brewfile="$(mktemp -t brewfile.XXXXXX)"
  write_brewfile "${brewfile}"

  if [[ ! -s "${brewfile}" ]]; then
    printf 'No Homebrew packages found in catalog.\n' >&2
    rm -f "${brewfile}"
    exit 1
  fi

  step 'Installing packages with brew bundle...'
  if ! brew bundle install --no-upgrade --file "${brewfile}"; then
    fail_add 'brew bundle'
  fi

  rm -f "${brewfile}"

  if ((${#FAILED[@]} > 0)); then
    printf '\nFailed installs:\n' >&2
    for name in "${FAILED[@]}"; do
      printf ' - %s\n' "${name}" >&2
    done
    exit 1
  fi

  printf '\nAll installs completed.\n'
  printf 'Note: nvm needs the shell snippet Homebrew prints before it works in new terminals.\n'
}

main "$@"
