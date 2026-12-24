# toolshed's settings, from one file the user edits: ~/.config/toolshed/config.
# shellcheck shell=bash
#
# Sourced by a script, then `load_settings <key>...` fills SETTINGS[<key>] for the keys
# the script uses. A preference takes the environment's TOOLSHED_<key>, else the file's
# value, else its default; a limit takes the file's value, else its default, and never
# the environment (it warns when TOOLSHED_<key> is set).
#
# The file holds one KEY=value per line; blank lines and lines starting with # are
# skipped. The value is the rest of the line as written: no quotes, no expansion, it is
# never sourced or run. A malformed line or an unknown or repeated key stops any script
# that reads the file; a value not of its key's kind stops the scripts using that key.
# Both name the line. No file: the defaults.
# The file's path comes from the user database, never from $HOME or $XDG_CONFIG_HOME,
# so no command can point a script at another file; a file another user can write is
# refused.
#
# A plugin is installed alone, so relay and modes each carry this file:
# plugins/relay/scripts/config.sh and plugins/modes/scripts/config.sh stay identical
# (plugins/relay/tests/settings.sh checks it). Every key is listed in the README.

# <key> → "<scope> <kind> <default>"; scope is preference or limit. A default's leading
# ~ is $HOME, read only when a script asks for that key.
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
  [REMOTE_CONTROL_SERVICES]="preference units claude-remote-control@*"
  [SCRATCH_ROOT]="preference path ~/scratch"
  [GO_DEVELOPMENT_BRANCH_NAMES]="preference branches staging develop dev"
)

# <kind> → the pattern its values match.
declare -grA SETTING_KIND_PATTERNS=(
  [count]='^[1-9][0-9]{0,3}$'                              # a whole number, 1 to 9999
  [usd]='^(0|[1-9][0-9]{0,3})$'                            # whole USD, 0 to 9999
  [model]='^[A-Za-z0-9._-]+/[A-Za-z0-9._:/@-]+$'           # provider/model, as opencode lists it
  [provider]='^[A-Za-z0-9._-]+$'                           # a provider, as in provider/model
  [path]='^/[^[:cntrl:]]*$'                                # an absolute path
  [globs]='^[A-Za-z0-9._*?-]+( [A-Za-z0-9._*?-]+)*$'      # find -name patterns, space-separated
  [units]='^[A-Za-z0-9._@*?-]+( [A-Za-z0-9._@*?-]+)*$'        # systemd unit patterns, space-separated
  [branches]='^[A-Za-z0-9._/-]+( [A-Za-z0-9._/-]+)*$'      # branch names, space-separated
)

declare -gA SETTINGS=()

# Prints an error about the settings and exits 1.
settings_fail() { echo "${0##*/}: $1 (toolshed settings: see its README)" >&2; exit 1; }

# Prints the settings file's path, built from the home folder in the user database.
settings_file() {
  local home
  IFS=: read -r _ _ _ _ _ home _ < <(getent passwd "$UID")
  [[ $home == /* ]] || settings_fail "no home folder for user $UID in the user database"
  printf '%s/.config/toolshed/config\n' "$home"
}

# Fails unless <value> matches <kind>; <where> names its source in the message.
check_setting() {
  local kind=$1 key=$2 value=$3 where=$4
  [[ $value =~ ${SETTING_KIND_PATTERNS[$kind]} ]] || settings_fail "$where: $key is not of kind $kind"
}

# Fills SETTINGS[<key>] for each key named, from the settings file (or, for tests, the
# one --file names), the environment and the defaults. Every line of the file must be a
# known key; only the named keys' values are checked, so a bad value stops only the
# scripts that use it. Exits 1 on a bad file or value.
load_settings() {
  local file='' line number=0 key value scope kind default environment_name owner mode
  local checked=0
  local -A file_values=() file_lines=()
  if [[ ${1:-} == --file ]]; then file=$2; shift 2; else file=$(settings_file) || exit; fi
  if [[ -e $file || -L $file ]]; then
    [[ -f $file && -r $file ]] || settings_fail "$file is not a readable file"
    # The file and its folder, so no other user can swap the file either.
    while read -r owner mode; do
      ((owner == UID && (8#$mode & 8#022) == 0)) ||
        settings_fail "$file and its folder must be yours and writable by you only (chmod go-w)"
      checked=$((checked + 1))
    done < <(stat -L -c '%u %a' -- "$file" "${file%/*}")
    ((checked == 2)) || settings_fail "cannot read the owner and mode of $file and its folder"
    while IFS= read -r line || [[ -n $line ]]; do
      number=$((number + 1))
      [[ $line =~ ^[[:space:]]*(#|$) ]] && continue
      [[ $line =~ ^([A-Z][A-Z0-9_]*)=(.*)$ ]] || settings_fail "$file:$number: not a KEY=value line"
      key=${BASH_REMATCH[1]} value=${BASH_REMATCH[2]}
      [[ -v SETTING_SPECS[$key] ]] || settings_fail "$file:$number: unknown key $key"
      [[ ! -v file_values[$key] ]] || settings_fail "$file:$number: $key is set twice"
      file_values[$key]=$value
      file_lines[$key]=$number
    done <"$file"
  fi
  for key in "$@"; do
    [[ -v SETTING_SPECS[$key] ]] || settings_fail "no setting named $key"
    read -r scope kind default <<<"${SETTING_SPECS[$key]}"
    environment_name=TOOLSHED_$key
    if [[ $scope == preference && -v $environment_name ]]; then
      value=${!environment_name}
      check_setting "$kind" "$key" "$value" "\$$environment_name"
    elif [[ -v file_values[$key] ]]; then
      value=${file_values[$key]}
      check_setting "$kind" "$key" "$value" "$file:${file_lines[$key]}"
    elif [[ $default == '~'* ]]; then
      value=$HOME${default#\~}
    else
      value=$default
    fi
    [[ $scope != limit || ! -v $environment_name ]] ||
      echo "${0##*/}: $environment_name ignored: limits come only from $file" >&2
    SETTINGS[$key]=$value
  done
}
