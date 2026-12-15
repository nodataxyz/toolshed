#!/usr/bin/env bash
# Create a scratch topic folder, $SCRATCH_ROOT/<name> (a setting, ~/scratch by default),
# with a README.md (purpose, issue), and start Claude with Remote Control in it through
# spawn.sh, answering its trust prompt: the folder was created a moment ago and holds
# only that README. A folder that already exists is never touched, so never trusted
# this way.
#
#   scratch.sh <name> <<'PURPOSE'
#   <one line, optional>
#   PURPOSE
#
# The purpose comes on stdin (its first line), so any text is safe to pass.
# Exit 64: bad usage or name; 5 (the session name is taken, as spawn.sh) or
# EXIT_FOLDER_EXISTS: nothing done; else spawn.sh's code, or 1 for an error.
set -euo pipefail
LC_ALL=C   # [a-z] is ASCII in the name check; not exported, so spawn keeps the locale

# shellcheck source=SCRIPTDIR/../../../scripts/config.sh
source "$(dirname "$(realpath "$0")")/../../../scripts/config.sh"
load_settings
readonly SCRATCH_ROOT=${SETTINGS[SCRATCH_ROOT]}
readonly EXIT_NAME_TAKEN=5 EXIT_FOLDER_EXISTS=6
# Seconds to wait for the purpose on stdin before going on without one.
readonly PURPOSE_READ_SECONDS=5
spawn_script=$(dirname "$(realpath "$0")")/../../spawn/scripts/spawn.sh
readonly spawn_script

(($# == 1)) || { echo "usage: ${0##*/} <name>, the purpose on stdin" >&2; exit 64; }
name=$1
# No '.': spawn would turn it into '_', and the session would not match the folder.
[[ $name =~ ^[a-z0-9][a-z0-9_-]{0,63}$ ]] || {
  echo "Not a scratch name: 1 to 64 ASCII lowercase letters, digits, '_' or '-'," \
    "starting with a letter or digit." >&2
  exit 64
}
scratch_folder=$SCRATCH_ROOT/$name

if tmux has-session -t "=$name" 2>/dev/null; then
  echo "A tmux session is already named $name: nothing done; pick another name." >&2
  exit "$EXIT_NAME_TAKEN"
fi
mkdir -p "$SCRATCH_ROOT"
# mkdir fails on anything already there, a dangling link included.
if ! mkdir "$scratch_folder" 2>/dev/null; then
  if [[ -e $scratch_folder || -L $scratch_folder ]]; then
    echo "$scratch_folder exists: nothing done (/spawn opens it, and asks before trusting)." >&2
    exit "$EXIT_FOLDER_EXISTS"
  fi
  mkdir "$scratch_folder"   # shows mkdir's own error and exits
fi

purpose=""
[[ -t 0 ]] || IFS= read -r -t "$PURPOSE_READ_SECONDS" purpose || true
printf '# %s\n\nPurpose: %s\n\nIssue: none (link it here if one is opened).\n' \
  "$name" "${purpose:-to fill (one line).}" >"$scratch_folder/README.md"
echo "Created $scratch_folder."

exec "$spawn_script" start "$scratch_folder" --trust
