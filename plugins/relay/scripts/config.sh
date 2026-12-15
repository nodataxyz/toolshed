# toolshed's settings, from one file the user edits: ~/.config/toolshed/config.
# shellcheck shell=bash
#
# Sourced by a script, then `load_settings` fills SETTINGS[<key>] for every key of
# SETTING_SPECS. A preference takes the environment's TOOLSHED_<key>, else the file's
# value, else its default; a limit takes the file's value, else its default, and never
# the environment (it warns when TOOLSHED_<key> is set).
#
# The file holds one KEY=value per line; blank lines and lines starting with # are
# skipped. The value is the rest of the line as written: no quotes, no expansion, it is
# never sourced or run. A malformed line, an unknown or repeated key, or a value not of
# its key's kind stops the script, naming the line. No file: the defaults.
# The file's path comes from the user database, never from $HOME or $XDG_CONFIG_HOME,
# so no command can point a script at another file; a file another user can write is
# refused.
#
# A plugin is installed alone, so relay and modes each carry this file:
# plugins/relay/scripts/config.sh and plugins/modes/scripts/config.sh stay identical
# (plugins/relay/tests/settings.sh checks it). Every key is listed in the README.

# <key> → "<scope> <kind> <default>"; scope is preference or limit.
# shellcheck disable=SC2034  # read by the callers
declare -grA SETTING_SPECS=(
  [OPENCODE_DEFAULT_MODEL]="preference model google/gemini-4-neon"
  [OPENCODE_CHUNK_TIMEOUT_MINUTES]="preference count 120"
  [OPENCODE_AUTO_PROVIDER]="limit provider google"
  [OPENCODE_AUTO_MAX_USD]="limit usd 2"
  [OPENCODE_APPROVAL_MAX_USD]="limit usd 5"
  [SPAWN_FIND_MAX_DEPTH]="preference count 5"
  [SPAWN_FIND_PRUNED_NAMES]="preference globs .* node_modules go R target"
  [REVIVE_DEFAULT_DAYS]="preference count 3"
  [SCRATCH_ROOT]="preference path $HOME/scratch"
  [GO_DEVELOPMENT_BRANCH_NAMES]="preference branches staging develop dev"
)

# <kind> → the pattern its values match.
declare -grA SETTING_KIND_PATTERNS=(
  [count]='^[1-9][0-9]{0,4}$'                              # a whole number from 1
  [usd]='^[0-9]{1,4}$'                                     # whole USD, 0 allowed
  [model]='^[A-Za-z0-9._-]+/[A-Za-z0-9._:/@-]+$'           # provider/model, as opencode lists it
  [provider]='^[A-Za-z0-9._-]+$'                           # a provider, as in provider/model
  [path]='^/[^[:cntrl:]]*$'                                # an absolute path
  [globs]='^[A-Za-z0-9._*?-]+( [A-Za-z0-9._*?-]+)*$'      # find -name patterns, space-separated
  [branches]='^[A-Za-z0-9._/-]+( [A-Za-z0-9._/-]+)*$'      # branch names, space-separated
)

declare -gA SETTINGS=()

# Prints an error about the settings and exits 1.
settings_fail() { echo "${0##*/}: $1 (toolshed settings: see its README)" >&2; exit 1; }

# Prints the settings file's path, built from the home folder in the user database.
settings_file() {
  local user home
  user=$(id -un) || settings_fail "cannot tell the current user"
  home=$(getent passwd "$user" | cut -d: -f6)
  [[ $home == /* ]] || settings_fail "no home folder for $user in the user database"
  printf '%s/.config/toolshed/config\n' "$home"
}

# Fails unless <value> is of <key>'s kind; <where> names its source in the message.
check_setting() {
  local key=$1 value=$2 where=$3 scope kind default
  read -r scope kind default <<<"${SETTING_SPECS[$key]}"
  [[ $value =~ ${SETTING_KIND_PATTERNS[$kind]} ]] || settings_fail "$where: $key is not of kind $kind"
}

# Fills SETTINGS from the settings file, or <file> (for tests), the environment and the
# defaults; exits 1 on a bad file or value.
load_settings() {
  local file=${1:-} line number=0 key value scope kind default environment_name owner mode
  local -A file_values=()
  [[ -n $file ]] || file=$(settings_file) || exit
  if [[ -e $file || -L $file ]]; then
    [[ -f $file && -r $file ]] || settings_fail "$file is not a readable file"
    read -r owner mode < <(stat -L -c '%u %a' -- "$file")
    ((owner == UID && (8#$mode & 8#022) == 0)) ||
      settings_fail "$file must be yours and writable by you only (chmod go-w)"
    while IFS= read -r line || [[ -n $line ]]; do
      number=$((number + 1))
      [[ $line =~ ^[[:space:]]*(#|$) ]] && continue
      [[ $line =~ ^([A-Z][A-Z0-9_]*)=(.*)$ ]] || settings_fail "$file:$number: not a KEY=value line"
      key=${BASH_REMATCH[1]} value=${BASH_REMATCH[2]}
      [[ -v SETTING_SPECS[$key] ]] || settings_fail "$file:$number: unknown key $key"
      [[ ! -v file_values[$key] ]] || settings_fail "$file:$number: $key is set twice"
      check_setting "$key" "$value" "$file:$number"
      file_values[$key]=$value
    done <"$file"
  fi
  for key in "${!SETTING_SPECS[@]}"; do
    read -r scope kind default <<<"${SETTING_SPECS[$key]}"
    environment_name=TOOLSHED_$key
    if [[ $scope == preference && -v $environment_name ]]; then
      check_setting "$key" "${!environment_name}" "\$$environment_name"
      SETTINGS[$key]=${!environment_name}
    else
      [[ $scope != limit || ! -v $environment_name ]] ||
        echo "${0##*/}: $environment_name ignored: limits come only from $file" >&2
      SETTINGS[$key]=${file_values[$key]-$default}
    fi
  done
}
