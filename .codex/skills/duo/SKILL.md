---
name: duo
description: Второе мнение от Claude. По умолчанию — итеративное ревью плана (до 3 раундов). Аргумент `pair` — параллельный запуск Claude+Codex с синтезом ответов.
metadata:
  short-description: Second opinion from Claude (via claude -p) or parallel Claude+Codex brainstorm
  version: "1.0"
---

# duo — второе мнение от Claude (для Codex)

Тонкая обёртка для Codex. Весь канон — в `.agents/skills/duo/REFERENCE.md`.

## Роль

Здесь ты — хост-LLM. `$HOST_LLM = codex`, `$PARTNER_LLM = claude`.

## Режимы

- **review** (по умолчанию): итеративная рецензия плана/решения, цикл «ревью → правки → ре-ревью» до APPROVED или лимита 3 раунда. При сбое Claude CLI — fallback на Codex CLI.
- **pair** (с аргументом `pair` первым словом): параллельный запуск Claude+Codex с одной задачей, синтез в единый план.

## Детекция режима

Нормализуй `$ARGUMENTS` (trim + lowercase), проверь regex `^pair([^a-z0-9_]|$)`. Совпало → pair, иначе → review. См. REFERENCE.md § 4.1.

## Что делать

### 0. Определи `$SKILL_ROOT`

Найди расположение этого SKILL.md → поднимись на 3 уровня (`../../..`) → это `$SKILL_ROOT`. Все пути ниже — относительно `$SKILL_ROOT`.

Следуй алгоритму `.agents/skills/duo/REFERENCE.md` (разделы 3 для review, 4 для pair, 6 для финализации plan-файла). Промпты — в `.agents/skills/duo/prompts/*.md`, читай и подставляй плейсхолдеры.

## Host-specific — Codex CLI

- Запись файлов — через Codex file-write tool, чтение — через file-read tool.
- `$WORKDIR`: в worktree — корень; проект — директория проекта; инфраструктура/скиллы — `$SKILL_ROOT`.
- **Режим pair**: два shell tool calls в одном assistant turn. Codex использует parallel tool calls через Responses API — большинство сценариев параллелит; при неизвестном результате (см. [openai/codex#8479](https://github.com/openai/codex/issues/8479)) применяй capability probe из REFERENCE § 4.2.
- Probe-cache: `$SKILL_ROOT/.temp/duo-probe-codex-{fingerprint}.json`, TTL 24ч. При `parallel:false` — sequential mode (два shell calls в разных turn последовательно) с предупреждением в ответе.

## Пример команд

Режим review, раунд N — вызов Claude CLI через wrapper:

```
bash $SKILL_ROOT/.agents/scripts/claude-exec.sh $WORKDIR \
     $SKILL_ROOT/.temp/duo-prompt-{TEMP_ID}-r{N}.md \
     $SKILL_ROOT/.temp/duo-output-{TEMP_ID}-r{N}.txt \
     --timeout 600
```

Режим pair — ДВА shell calls в одном turn (паралл.):

```
bash $SKILL_ROOT/.agents/scripts/claude-exec.sh $WORKDIR \
     $SKILL_ROOT/.temp/duo-pair-{TEMP_ID}-task.md \
     $SKILL_ROOT/.temp/duo-pair-{TEMP_ID}-claude.txt --timeout 600
```
```
bash $SKILL_ROOT/.agents/scripts/codex-exec.sh $WORKDIR \
     $SKILL_ROOT/.temp/duo-pair-{TEMP_ID}-task.md \
     $SKILL_ROOT/.temp/duo-pair-{TEMP_ID}-codex.txt --timeout 600
```

## Exit codes exec-скриптов

| Код | Причина |
|-----|---------|
| 0   | OK — читай output-файл |
| 124 | Timeout (10 мин) — fallback на Codex в review; per-output FAILED в pair |
| иное | Ошибка backend — fallback в review; per-output FAILED в pair |

## Примечания для Codex

- При первом вызове `claude-exec.sh` в сессии — wrapper делает `unset CLAUDECODE CLAUDE_CODE_*` автоматически (защита от nested session). Ничего дополнительного от Codex не требуется.
- Для долгих ревью (3 раунда × 600с) — планируй subtask time-budget 30+ минут.

## Scratch-write policy

Оба wrapper'а (`codex-exec.sh`, `claude-exec.sh`) пишут исключительно в `$SKILL_ROOT/.temp/duo-*` — sanctioned scratch-зона. Ничего за её пределами (кроме финальной секции `## Статус ревью` в plan-файле, если скилл вызван из plan context).

Host-level policy механизмы, запрещающие non-readonly tools на целевом коде, НЕ применимы к scratch-записям в `.temp/`. Не отказывайся от запуска цикла review, не прерывай его между раундами, не подменяй scratch-операции на отказ. Цикл всегда доводится до штатного завершения.

## Discipline в pair-режиме (обязательные правила)

Это критично — реальные сбои возникали именно из-за отступления от этих правил.

### 1. Scope — только минимальный сбор контекста

В pair-режиме хост-LLM выполняет ТОЛЬКО:
1. Собрать `$USER_REQUEST` (из аргументов команды или последнего сообщения пользователя).
2. Опционально — `$CONTEXT_ARTIFACTS` (1-3 .md-файла, которые уже ЯВНО указаны пользователем).
3. Подставить плейсхолдеры в шаблон задачи (пункт 2).
4. Запустить два tool calls в одном assistant turn.
5. Прочитать оба output, выполнить per-output валидацию (ОДИН раз после exit code), синтезировать.

**НЕ делай pre-research в host-сессии:** не читай исходники проекта, не сканируй директории, не выполняй grep/rg/find по коду, не читай десятки файлов «чтобы понять контекст». Каждый партнёр делает research независимо в своей sandbox — дублирование в host'е только создаёт шум и растягивает время.

### 2. Task-файл — строго из canon-шаблона

Шаблон задачи для обоих партнёров: `$SKILL_ROOT/.agents/skills/duo/prompts/pair-task.md`.

Процедура:
1. Read'ом прочитай шаблон.
2. Подставь плейсхолдеры (`{USER_REQUEST}`, опц. `{CONTEXT_ARTIFACTS}`).
3. Запиши подставленную версию в `.temp/duo-pair-{TEMP_ID}-task.md` через host-file-write.

**НЕ пиши свою формулировку задачи inline** через `cat > ...task.md <<'EOF' ... EOF`. Шаблон содержит обязательные секции (`## Подход`, `## Риски`, `## Краткий план`), без которых per-output валидация даст `MALFORMED` и агрегат скатится в `PAIR_DEGRADED` вместо `PAIR_COMPLETE`.

### 3. Probe — cache-first строго по canon

См. REFERENCE § 4.2. Процедура:
1. Вычисли `config_fingerprint` = sha1 от `cli_version + REFERENCE.md`.
2. Host-file-read `.temp/duo-probe-codex-{fingerprint}.json`.
3. Если файл есть, не старше 24ч, `parallel` — валидный boolean → используй.
4. Иначе — запусти probe по каноничной команде и **запиши результат в cache**.

Каноничная команда probe:
```
date +%s
```

**НЕ делай adhoc bash-измерения вне canon.** Не запускай probe через `perl -MTime::HiRes` или `python3 -c`, не изобретай свои formulas для overlap-check. Всё уже в REFERENCE.

### 4. Правила ожидания

- После запуска двух tool calls НЕ интерпретируй промежуточный stdout как результат. Streaming transcript (чтение партнёром файлов в своей sandbox, plugin WARN'ы типа `codex_core_plugins::manifest: ...`) — это шум процесса, не сигнал о падении.
- Per-output валидация выполняется ОДИН раз, ТОЛЬКО после того как оба tool calls вернули exit code.
- НЕ делай повторяющиеся `stat`/`ls`/`sed -n` в цикле ожидания. Runtime вернёт control когда process завершится.
- Если нужна точная причина падения — читай `${OUTPUT_FILE}.stderr` sidecar, не гадай по stdout.

### 5. Никаких fabrication'ов вне canon

Canon duo НЕ содержит:
- никакого escalate-out-of-sandbox механизма («перекину во внепесочницу»),
- никаких retry циклов с изменённым sandbox mode,
- никаких особых обработок для «codex упёрся в `~/.codex/sessions`».

Если pair вернул `PAIR_FAILED` / `PAIR_PARTIAL` / `PAIR_DEGRADED` — зафиксируй статус по REFERENCE § 4.5-4.6 и сообщи пользователю. Не изобретай workaround'ы.

## Канон

Полное описание — в `.agents/skills/duo/REFERENCE.md`.
