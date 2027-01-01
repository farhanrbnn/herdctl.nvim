#!/bin/sh
# Fake hc executable for backend tests. Reads fixture files from $FAKE_HC_DIR.

if [ -n "$FAKE_HC_LOG" ]; then
  {
    printf 'CALL'
    for a in "$@"; do
      encoded=$(printf '%s' "$a" | base64 | tr -d '\r\n')
      printf '\t%s' "$encoded"
    done
    printf '\n'
  } >> "$FAKE_HC_LOG"
fi

dir=${FAKE_HC_DIR:?FAKE_HC_DIR must be set}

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
    printf '{"error":{"kind":"fake_missing_fixture","message":"no fixture %s"}}\n' "$name" >&2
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
  server)
    sub=${1:-}
    if [ $# -gt 0 ]; then
      shift
    fi
    if [ "$sub" = "status" ]; then
      emit server_status
    else
      printf '{"error":{"kind":"invalid_params","message":"fake hc: unsupported server command"}}\n' >&2
      exit 2
    fi
    ;;
  machine)
    sub=${1:-}
    if [ $# -gt 0 ]; then
      shift
    fi
    if [ "$sub" = "ls" ]; then
      emit machine_ls
    elif [ "$sub" = "add" ]; then
      if [ -x "$dir/machine_add_cmd.sh" ]; then
        exec "$dir/machine_add_cmd.sh" "$@"
      fi
      emit machine_add
    else
      printf '{"error":{"kind":"invalid_params","message":"fake hc: unsupported machine command"}}\n' >&2
      exit 2
    fi
    ;;
  ls)
    name=ls
    for a in "$@"; do
      case "$a" in
        herdr.role=manager)
          name=ls_manager
          ;;
        herdr.role=worker)
          name=ls_worker
          ;;
      esac
    done
    if [ -x "$dir/ls_cmd.sh" ]; then
      exec "$dir/ls_cmd.sh" "$@"
    fi
    emit "$name"
    ;;
  get)
    if [ -x "$dir/get_cmd.sh" ]; then
      exec "$dir/get_cmd.sh" "$@"
    fi
    emit get
    ;;
  run)
    if [ -x "$dir/run_cmd.sh" ]; then
      exec "$dir/run_cmd.sh" "$@"
    fi
    emit run
    ;;
  exec)
    if [ -x "$dir/exec_cmd.sh" ]; then
      exec "$dir/exec_cmd.sh" "$@"
    fi
    emit exec
    ;;
  send)
    if [ -x "$dir/send_cmd.sh" ]; then
      exec "$dir/send_cmd.sh" "$@"
    fi
    emit send
    ;;
  kill|rm)
    emit "forbidden_$cmd"
    ;;
  *)
    printf '{"error":{"kind":"invalid_params","message":"fake hc: unsupported command %s"}}\n' "$cmd" >&2
    exit 2
    ;;
esac
