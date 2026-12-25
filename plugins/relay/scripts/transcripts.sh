# Claude's transcripts, ~/.claude/projects/<entry>/<session id>.jsonl: a session's file,
# and the folder it resumes in. Sourced by revive, reload and restart.
# shellcheck shell=bash
#
# A transcript's folder is the one Claude resumes it in: the cwd that names its projects
# entry, not a later cwd (they follow cd), so a moved folder shows once its entry is
# renamed and its cwds rewritten, or once the session is resumed there.

readonly PROJECTS_DIR=$HOME/.claude/projects

# Prints the transcript file of session <session id>; fails before its first entry.
transcript_of() {
  local transcripts=("$PROJECTS_DIR"/*/"$1.jsonl")
  [[ -e ${transcripts[0]} ]] && echo "${transcripts[0]}"
}

# Prints the folder of transcript <file>: the last of its cwds that names its projects
# entry (as Claude does, each character but a letter or digit made a -) and exists.
# With none naming it (the entry renamed by a move, or named in a way this misses), the
# first cwd, which may be gone. Fails when it has no cwd, or when the cwds naming the
# entry are all gone: a deleted folder, not a moved one.
transcript_folder() {
  local LC_ALL=C.UTF-8 # set before the expansions below: a - per character
  local entry cwd first='' named='' existing=''
  entry=$(basename "$(dirname "$1")")
  while IFS= read -r cwd; do
    if [[ -z $first ]]; then first=$cwd; fi
    if [[ ${cwd//[^A-Za-z0-9]/-} == "$entry" ]]; then
      named=$cwd
      if [[ -d $cwd ]]; then existing=$cwd; fi
    fi
  done < <(grep -o '"cwd":"[^"]*"' "$1" | cut -d'"' -f4 | uniq)
  if [[ -n $existing ]]; then echo "$existing"
  elif [[ -n $first && -z $named ]]; then echo "$first"
  else return 1
  fi
}
