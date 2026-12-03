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
  local manuals=()
  local needs_mas=0

  : >"${brewfile_path}"

  local taps
  taps="$(jq -r '.apps[] | select(.brewTap != null) | .brewTap' "${CATALOG_PATH}" | sort -u)"
  if [[ -n "${taps}" ]]; then
    while IFS= read -r tap; do
      [[ -z "${tap}" ]] && continue
      printf 'tap "%s"\n' "${tap}" >>"${brewfile_path}"
    done <<<"${taps}"
  fi

  if jq -e '.apps[] | select(.masId != null)' "${CATALOG_PATH}" >/dev/null 2>&1; then
    needs_mas=1
    printf 'brew "mas"\n' >>"${brewfile_path}"
  fi

  while IFS= read -r row; do
    local name brew_id brew_kind run_cmd mas_id manual_note
    name="$(jq -r '.name' <<<"${row}")"
    brew_id="$(jq -r '.brew // empty' <<<"${row}")"
    brew_kind="$(jq -r '.brewKind // empty' <<<"${row}")"
    run_cmd="$(jq -r '.run // empty' <<<"${row}")"
    mas_id="$(jq -r '.masId // empty' <<<"${row}")"
    manual_note="$(jq -r '.manualNote // empty' <<<"${row}")"

    if [[ -n "${manual_note}" ]]; then
      manuals+=("${name}: ${manual_note}")
      continue
    fi

    if [[ -n "${run_cmd}" ]]; then
      skipped+=("${name}")
      continue
    fi

    if [[ -n "${mas_id}" ]]; then
      printf 'mas "%s", id: %s\n' "${name}" "${mas_id}" >>"${brewfile_path}"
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

  if ((${#manuals[@]} > 0)); then
    step 'Manual installs required:'
    for line in "${manuals[@]}"; do
      printf ' - %s\n' "${line}"
    done
  fi

  if ((needs_mas == 1)); then
    step 'App Store apps need you signed in to the Mac App Store (mas).'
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
