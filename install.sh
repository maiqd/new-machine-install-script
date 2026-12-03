#!/usr/bin/env bash
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CATALOG_PATH="${SCRIPT_DIR}/apps.json"
FAILED=()
SKIP_PROMPT=0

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

parse_args() {
  while (($# > 0)); do
    case "$1" in
      --yes|-y)
        SKIP_PROMPT=1
        ;;
      -h|--help)
        printf 'Usage: ./install.sh [--yes]\n'
        printf '  --yes, -y   Skip the interactive app checklist\n'
        exit 0
        ;;
      *)
        printf 'Unknown argument: %s\n' "$1" >&2
        printf 'Usage: ./install.sh [--yes]\n' >&2
        exit 1
        ;;
    esac
    shift
  done
}

# Writes selected app names to the given file (one per line).
# Returns 0 on confirm, 1 on cancel, 2 on empty selection.
select_apps_interactively() {
  local names_file="$1"
  local -a names=()
  local -a selected=()
  local index=0
  local window_top=0
  local i
  local key
  local rows
  local window_height
  local window_bottom
  local marker
  local cursor
  local line

  while IFS= read -r name; do
    [[ -z "${name}" ]] && continue
    names+=("${name}")
    selected+=(1)
  done < <(jq -r '.apps[] | select((.brew != null) or (.masId != null) or (.manualNote != null)) | .name' "${CATALOG_PATH}")

  if ((${#names[@]} == 0)); then
    : >"${names_file}"
    return 2
  fi

  tput civis 2>/dev/null || true
  trap 'tput cnorm 2>/dev/null || true' RETURN

  while true; do
    rows="$(tput lines 2>/dev/null || echo 24)"
    window_height=$((rows - 5))
    if ((window_height < 5)); then
      window_height=5
    fi

    if ((index < window_top)); then
      window_top=${index}
    fi
    if ((index >= window_top + window_height)); then
      window_top=$((index - window_height + 1))
    fi

    clear
    printf 'Select apps to install\n'
    printf 'Up/Down move  Space toggle  A all  N none  Enter confirm  Q cancel\n\n'

    window_bottom=$((window_top + window_height - 1))
    if ((window_bottom >= ${#names[@]})); then
      window_bottom=$((${#names[@]} - 1))
    fi

    for ((i = window_top; i <= window_bottom; i++)); do
      if ((selected[i])); then
        marker='[x]'
      else
        marker='[ ]'
      fi
      if ((i == index)); then
        cursor='>'
      else
        cursor=' '
      fi
      line="${cursor} ${marker} ${names[i]}"
      if ((i == index)); then
        printf '\033[36m%s\033[0m\n' "${line}"
      else
        printf '%s\n' "${line}"
      fi
    done

    # macOS /bin/bash is 3.2 and rejects fractional read -t values, which broke
    # arrow keys (ESC [ A/B) and left "[B" in the terminal buffer.
    IFS= read -rsn1 key || true
    case "${key}" in
      $'\x1b')
        IFS= read -rsn1 key || true
        if [[ "${key}" != '[' ]]; then
          clear
          return 1
        fi
        IFS= read -rsn1 key || true
        case "${key}" in
          A)
            if ((index > 0)); then
              index=$((index - 1))
            fi
            ;;
          B)
            if ((index < ${#names[@]} - 1)); then
              index=$((index + 1))
            fi
            ;;
          *)
            clear
            return 1
            ;;
        esac
        ;;
      ' ')
        if ((selected[index])); then
          selected[index]=0
        else
          selected[index]=1
        fi
        ;;
      a|A)
        for ((i = 0; i < ${#selected[@]}; i++)); do
          selected[i]=1
        done
        ;;
      n|N)
        for ((i = 0; i < ${#selected[@]}; i++)); do
          selected[i]=0
        done
        ;;
      q|Q)
        clear
        return 1
        ;;
      ''|$'\n'|$'\r')
        : >"${names_file}"
        local any=0
        for ((i = 0; i < ${#names[@]}; i++)); do
          if ((selected[i])); then
            printf '%s\n' "${names[i]}" >>"${names_file}"
            any=1
          fi
        done
        clear
        if ((any == 0)); then
          return 2
        fi
        return 0
        ;;
    esac
  done
}

write_filtered_catalog() {
  local names_file="$1"
  local out_path="$2"

  jq -n --slurpfile catalog "${CATALOG_PATH}" --rawfile names "${names_file}" '
    ($names | split("\n") | map(select(length > 0))) as $selected
    | {apps: [$catalog[0].apps[] | select(.name as $n | $selected | index($n))]}
  ' >"${out_path}"
}

write_brewfile() {
  local brewfile_path="$1"
  local catalog_path="${2:-$CATALOG_PATH}"
  local skipped=()
  local manuals=()
  local needs_mas=0

  : >"${brewfile_path}"

  local taps
  taps="$(jq -r '.apps[] | select(.brewTap != null) | .brewTap' "${catalog_path}" | sort -u)"
  if [[ -n "${taps}" ]]; then
    while IFS= read -r tap; do
      [[ -z "${tap}" ]] && continue
      printf 'tap "%s"\n' "${tap}" >>"${brewfile_path}"
    done <<<"${taps}"
  fi

  if jq -e '.apps[] | select(.masId != null)' "${catalog_path}" >/dev/null 2>&1; then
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
  done < <(jq -c '.apps[]' "${catalog_path}")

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
  parse_args "$@"
  require_macos

  if [[ ! -f "${CATALOG_PATH}" ]]; then
    printf 'Catalog not found: %s\n' "${CATALOG_PATH}" >&2
    exit 1
  fi

  ensure_brew_path
  install_homebrew_if_needed
  ensure_jq

  local active_catalog="${CATALOG_PATH}"
  local names_file=""
  local filtered_catalog=""

  if ((SKIP_PROMPT == 0)); then
    names_file="$(mktemp -t selected-apps.XXXXXX)"
    filtered_catalog="$(mktemp -t filtered-apps.XXXXXX)"
    local select_status

    select_apps_interactively "${names_file}"
    select_status=$?

    if ((select_status == 1)); then
      printf 'Cancelled. No apps installed.\n'
      rm -f "${names_file}" "${filtered_catalog}"
      exit 0
    fi

    if ((select_status == 2)); then
      printf 'No apps selected. Nothing to install.\n'
      rm -f "${names_file}" "${filtered_catalog}"
      exit 0
    fi

    write_filtered_catalog "${names_file}" "${filtered_catalog}"
    active_catalog="${filtered_catalog}"
    rm -f "${names_file}"
  else
    filtered_catalog="$(mktemp -t filtered-apps.XXXXXX)"
    jq '{apps: [.apps[] | select((.brew != null) or (.masId != null) or (.manualNote != null))]}' \
      "${CATALOG_PATH}" >"${filtered_catalog}"
    active_catalog="${filtered_catalog}"
  fi

  local selected_count
  selected_count="$(jq '.apps | length' "${active_catalog}")"
  printf 'Installing %s selected app(s)...\n' "${selected_count}"

  local brewfile
  brewfile="$(mktemp -t brewfile.XXXXXX)"
  write_brewfile "${brewfile}" "${active_catalog}"

  if [[ ! -s "${brewfile}" ]]; then
    # Manual-only selections still "succeed" after printing notes.
    if jq -e '.apps[] | select(.manualNote != null)' "${active_catalog}" >/dev/null 2>&1; then
      rm -f "${brewfile}" "${filtered_catalog}"
      printf '\nAll installs completed.\n'
      exit 0
    fi
    printf 'No Homebrew packages found in selection.\n' >&2
    rm -f "${brewfile}" "${filtered_catalog}"
    exit 1
  fi

  step 'Installing packages with brew bundle...'
  if ! brew bundle install --no-upgrade --file "${brewfile}"; then
    fail_add 'brew bundle'
  fi

  rm -f "${brewfile}" "${filtered_catalog}"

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
