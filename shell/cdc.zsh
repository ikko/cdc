# cdc – change directory to the Current one: zsh glue. Source it from ~/.zshrc (after compinit for completion),
# or: eval "$(cdc-scan init zsh)".
# All logic (lookup, cache, history, completion) is in cdc-scan (scanner/, Rust); this file only changes directory,
# keeps this shell's history cursor ($_CDC_TS) and logs plain `cd` from a precmd hook. Full help: cdc -h

typeset -g _CDC_DIR=${${(%):-%x}:A:h}   # @init: `cdc-scan init` puts its own directory here
# engine: $CDC_SCAN, else installed next to this file, else the dev build
typeset -g _CDC_SCAN
if [[ -n ${CDC_SCAN-} ]]; then _CDC_SCAN=$CDC_SCAN
else for _CDC_SCAN in $_CDC_DIR/cdc-scan $_CDC_DIR/../scanner/target/release/cdc-scan ''; do [[ -x $_CDC_SCAN ]] && break; done; fi
[[ -x $_CDC_SCAN ]] || print -u2 "cdc: cdc-scan not found (run install.sh, or set CDC_SCAN)"
# man page: installed next to this file, else in the checkout. A trailing ':' keeps man's default search path.
() {
  local m
  for m in $_CDC_DIR/man $_CDC_DIR/../man; do
    [[ -r $m/man1/cdc.1 ]] || continue
    [[ ":${MANPATH-}:" == *":$m:"* ]] || export MANPATH="$m:${MANPATH-}"; break
  done
}
typeset -g _CDC_LAST=${_CDC_LAST-$PWD} _CDC_TS=${_CDC_TS-}   # last dir recorded by this shell; history cursor

_cdc() { CDC_PWD=$PWD CDC_TS=$_CDC_TS command $_CDC_SCAN "$@"; }

_cdc_prompt() { # precmd hook: log directory changes made by plain `cd` (cdc sets _CDC_LAST itself)
  [[ $PWD == "$_CDC_LAST" ]] && return 0
  _CDC_LAST=$PWD; _CDC_TS=; _cdc hist-add "$PWD"
}

cdc() {
  emulate -L zsh
  local o m s p t
  case $1 in
    -h|--help) _cdc help; return;;
    -l) _cdc list "${@:2}"; return;;
    -i) _cdc ignores; return;;
    -u) # update from where install.sh installed it, load the new glue here, then go on with the rest
        [[ -r $_CDC_DIR/install.sh ]] || { print -u2 "cdc: -u: not installed by install.sh (a package: update with its manager)"; return 1; }
        _CDC_RELOAD=1 command bash $_CDC_DIR/install.sh --update --prefix $_CDC_DIR || return
        . $_CDC_DIR/cdc.zsh || return; shift; (( ! $# )) || cdc "$@"; return;;
    -H) o=$(_cdc hist "${@:2}") || return
        zmodload -F zsh/datetime b:strftime
        while IFS=$'\t' read -r m s p; do strftime -s t '%F %R' $s; print -r -- "$m $t  $p"; done <<<$o; return;;
  esac
  # pick: history newest first, then the cache. `command -v` searches PATH now; $commands is the table zsh filled
  # earlier, so an fzf installed since would be missed until rehash
  if (( ! $# )) && command -v fzf >/dev/null; then
    p=$(_cdc pick | fzf --height=40% --reverse --prompt='cdc> ') && [[ -n $p ]] || return 1
    builtin cd -- "$p" && _cdc hist-add "$PWD" && _CDC_LAST=$PWD && _CDC_TS=; return
  fi
  o=$(_cdc go "$@") || return   # "<cursor>\t<dir>"; Ctrl-C here leaves $PWD untouched
  builtin cd -- "${o#*$'\t'}" || return
  _CDC_TS=${o%%$'\t'*}; _CDC_LAST=$PWD
}

_cdc_complete() {
  local out rc
  out=$(_cdc complete "${(@)words[2,CURRENT-1]}" "$PREFIX"); rc=$?
  if (( rc == 3 )); then _path_files -/; return; fi   # the word may be <from>: complete directories
  local -a names; names=(${(f)out})
  compadd -a names
}
(( $+functions[compdef] )) && compdef _cdc_complete cdc

if [[ -o interactive ]]; then   # log plain `cd` too (add-zsh-hook registers once)
  autoload -Uz add-zsh-hook && add-zsh-hook precmd _cdc_prompt
fi
