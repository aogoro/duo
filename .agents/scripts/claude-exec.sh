#!/usr/bin/env bash
# Универсальный wrapper для claude -p (аналог codex-exec.sh)
# Usage: claude-exec.sh <working-dir> <prompt-file> <output-file> [--model MODEL] [--effort LEVEL] [--timeout SECONDS]
#
# set -e действует только до запуска claude. Watchdog-секция управляет exit вручную.
set -euo pipefail

WORKDIR="${1:?Usage: claude-exec.sh <working-dir> <prompt-file> <output-file> [options]}"
PROMPT_FILE="${2:?}"
OUTPUT_FILE="${3:?}"
shift 3

MODEL="claude-opus-4-7"
EFFORT="xhigh"
TIMEOUT=600

while [[ $# -gt 0 ]]; do
  case "$1" in
    --model)   MODEL="$2"; shift 2 ;;
    --effort)  EFFORT="$2"; shift 2 ;;
    --timeout) TIMEOUT="$2"; shift 2 ;;
    *) echo "ERROR: unknown option: $1"; exit 1 ;;
  esac
done

# Валидация
[[ -d "$WORKDIR" ]]     || { echo "ERROR: directory not found: $WORKDIR"; exit 1; }
[[ -f "$PROMPT_FILE" ]] || { echo "ERROR: prompt file not found: $PROMPT_FILE"; exit 1; }
if ! [[ "$TIMEOUT" =~ ^[1-9][0-9]*$ ]]; then
  echo "ERROR: --timeout must be a positive integer, got: $TIMEOUT"; exit 1
fi

mkdir -p "$(dirname "$OUTPUT_FILE")"

# Снимаем nesting detection — без этого claude -p выдаёт
# "Cannot be launched inside another Claude Code session".
# unset в дочернем процессе не затрагивает родительский (Claude Code).
unset CLAUDECODE CLAUDE_CODE_ENTRYPOINT CLAUDE_AGENT_SDK_VERSION CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING

# Определяем путь к claude (не хардкодим)
CLAUDE_BIN="$(command -v claude)" || { echo "ERROR: claude not found in PATH"; exit 1; }

# --- Watchdog секция: отключаем errexit, управляем exit вручную ---
set +e

${PROXY:+HTTPS_PROXY=$PROXY} "$CLAUDE_BIN" -p \
  --model "$MODEL" \
  --effort "$EFFORT" \
  --no-session-persistence \
  --tools "Read,Grep,Glob" \
  --permission-mode bypassPermissions \
  --add-dir "$WORKDIR" \
  < "$PROMPT_FILE" \
  > "$OUTPUT_FILE" &
CLAUDE_PID=$!

# Watchdog: TERM → 5s → KILL. При срабатывании пишет marker файл.
(
  sleep "$TIMEOUT"
  if kill -0 "$CLAUDE_PID" 2>/dev/null; then
    echo "ERROR: claude timed out after ${TIMEOUT}s, sending TERM" >&2
    kill -TERM "$CLAUDE_PID" 2>/dev/null
    sleep 5
    if kill -0 "$CLAUDE_PID" 2>/dev/null; then
      echo "ERROR: claude did not exit after TERM, sending KILL" >&2
      kill -KILL "$CLAUDE_PID" 2>/dev/null
    fi
    # Marker: сигнал что это timeout, а не обычный non-zero exit
    touch "${OUTPUT_FILE}.timeout"
  fi
) &
WATCHDOG_PID=$!

wait "$CLAUDE_PID" 2>/dev/null
EXIT_CODE=$?

# Cleanup watchdog
kill "$WATCHDOG_PID" 2>/dev/null || true
wait "$WATCHDOG_PID" 2>/dev/null || true

# Детерминированный exit code для timeout: 124 (совместимо с GNU timeout)
if [[ -f "${OUTPUT_FILE}.timeout" ]]; then
  rm -f "${OUTPUT_FILE}.timeout"
  exit 124
fi

exit "$EXIT_CODE"
