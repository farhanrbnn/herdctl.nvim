#!/bin/sh
# Fake gh executable for backend tests. Reads fixtures from $FAKE_GH_DIR.

if [ -n "$FAKE_GH_LOG" ]; then
  {
    printf 'CALL'
    for a in "$@"; do
      encoded=$(printf '%s' "$a" | base64 | tr -d '\r\n')
      printf '\t%s' "$encoded"
    done
    printf '\n'
  } >> "$FAKE_GH_LOG"
fi

dir=${FAKE_GH_DIR:?FAKE_GH_DIR must be set}

emit() {
  name=$1
  if [ -f "$dir/$name.err" ]; then
    cat "$dir/$name.err" >&2
  fi
  if [ -f "$dir/$name.code" ]; then
    exit "$(cat "$dir/$name.code")"
  fi
  if [ -f "$dir/$name.err" ]; then
    exit 1
  fi
  if [ ! -f "$dir/$name.json" ]; then
    printf 'fake gh: no fixture %s\n' "$name" >&2
    exit 1
  fi
  cat "$dir/$name.json"
  exit 0
}

cmd=${1:-}
if [ $# -gt 0 ]; then
  shift
fi

case "$cmd" in
  pr)
    action=${1:-}
    if [ $# -gt 0 ]; then
      shift
    fi
    if [ "$action" = "list" ]; then
      if [ -x "$dir/gh_list_cmd.sh" ]; then
        exec "$dir/gh_list_cmd.sh" "$@"
      fi
      emit gh_pr_list
    elif [ "$action" = "view" ]; then
      if [ -x "$dir/gh_view_cmd.sh" ]; then
        exec "$dir/gh_view_cmd.sh" "$@"
      fi
      emit gh_pr_view
    else
      printf 'fake gh: unsupported pr action %s\n' "$action" >&2
      exit 2
    fi
    ;;
  *)
    printf 'fake gh: unsupported command %s\n' "$cmd" >&2
    exit 2
    ;;
esac
