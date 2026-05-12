#!/usr/bin/env bash
# Универсальный wrapper для codex exec
# Usage: codex-exec.sh <working-dir> <prompt-file> <output-file> [--schema FILE] [--model MODEL] [--sandbox MODE] [--timeout SECONDS]
#
# set -e действует только до запуска codex. Watchdog-секция управляет exit вручную.
set -euo pipefail

WORKDIR="${1:?Usage: codex-exec.sh <working-dir> <prompt-file> <output-file> [options]}"
PROMPT_FILE="${2:?}"
OUTPUT_FILE="${3:?}"
shift 3

SCHEMA_FILE=""
MODEL="gpt-5.5"
SANDBOX="read-only"
TIMEOUT=600
EFFORT=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --schema)  SCHEMA_FILE="${2:-}"; shift 2 ;;
    --model)   MODEL="${2:-}"; shift 2 ;;
    --sandbox) SANDBOX="${2:-}"; shift 2 ;;
    --timeout) TIMEOUT="${2:-}"; shift 2 ;;
    --effort)
      EFFORT="${2:-}"
      [[ -z "$EFFORT" ]] && { echo "ERROR: --effort requires a value"; exit 1; }
      case "$EFFORT" in
        minimal|low|medium|high|xhigh) ;;
        *) echo "ERROR: --effort must be one of minimal|low|medium|high|xhigh (got: $EFFORT)"; exit 1 ;;
      esac
      shift 2 ;;
    *) echo "ERROR: unknown option: $1"; exit 1 ;;
  esac
done

# Валидация
[[ -d "$WORKDIR" ]]     || { echo "ERROR: directory not found: $WORKDIR"; exit 1; }
[[ -f "$PROMPT_FILE" ]] || { echo "ERROR: prompt file not found: $PROMPT_FILE"; exit 1; }
if [[ -n "$SCHEMA_FILE" ]] && [[ ! -f "$SCHEMA_FILE" ]]; then
  echo "ERROR: schema file not found: $SCHEMA_FILE"; exit 1
fi
if ! [[ "$TIMEOUT" =~ ^[1-9][0-9]*$ ]]; then
  echo "ERROR: --timeout must be a positive integer, got: $TIMEOUT"; exit 1
fi

mkdir -p "$(dirname "$OUTPUT_FILE")"
rm -f "${OUTPUT_FILE}.timeout"

ARGS=(
  -s "$SANDBOX"
  -C "$WORKDIR"
  --skip-git-repo-check
  --ephemeral
  -o "$OUTPUT_FILE"
  -m "$MODEL"
)
[[ -n "$SCHEMA_FILE" ]] && ARGS+=(--output-schema "$SCHEMA_FILE")
[[ -n "$EFFORT" ]] && ARGS+=(-c "model_reasoning_effort=\"$EFFORT\"")

# Определяем путь к codex (не хардкодим)
CODEX_BIN="$(command -v codex)" || { echo "ERROR: codex not found in PATH"; exit 1; }

# --- Watchdog секция: отключаем errexit, управляем exit вручную ---
set +e

# Stderr-sidecar: `${OUTPUT_FILE}.stderr` для post-mortem диагностики.
# Канон duo § host-rules запрещает гадать по streaming stdout; это единственный источник истины о причине падения.
# Файл НЕ удаляется перед exit — остаётся для следующего чтения хостом.
STDERR_FILE="${OUTPUT_FILE}.stderr"

${PROXY:+HTTPS_PROXY=$PROXY} "$CODEX_BIN" exec "${ARGS[@]}" - < "$PROMPT_FILE" 2> "$STDERR_FILE" &
CODEX_PID=$!

# Watchdog: TERM → 5s → KILL. При срабатывании пишет marker файл.
# Marker создаётся ДО отправки сигналов: основной поток после wait $CODEX_PID
# может убить watchdog до того, как он завершит TERM/KILL цикл — без раннего
# touch это приведёт к потере маркера и неправильному exit code.
(
  sleep "$TIMEOUT"
  if kill -0 "$CODEX_PID" 2>/dev/null; then
    touch "${OUTPUT_FILE}.timeout"
    echo "ERROR: codex timed out after ${TIMEOUT}s, sending TERM" >&2
    kill -TERM "$CODEX_PID" 2>/dev/null
    sleep 5
    if kill -0 "$CODEX_PID" 2>/dev/null; then
      echo "ERROR: codex did not exit after TERM, sending KILL" >&2
      kill -KILL "$CODEX_PID" 2>/dev/null
    fi
  fi
) &
WATCHDOG_PID=$!

wait "$CODEX_PID" 2>/dev/null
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
