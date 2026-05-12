# duo — канон скилла «второе мнение»

<!-- v1 · vendor-neutral · 2026-04-21 · anton -->

Канонический vendor-neutral слой для скилла `/duo` — независимое обсуждение задачи с партнёром-LLM.

Два режима:

- **review** (по умолчанию) — итеративная рецензия готового плана/решения до устранения блокирующих findings (до 3 раундов).
- **pair** (аргумент `pair` первым словом) — параллельный запуск двух партнёров (Claude CLI + Codex CLI) с одинаковой задачей и последующий синтез двух ответов в единый план. Применяется в начале беседы, когда подход ещё не сформирован.

Канон содержит только vendor-neutral семантику. Host-specific детали (Write/Read tool в Claude, аналоги в Codex, точный способ выдачи multiple tool calls) — в `~/.claude/skills/duo/SKILL.md` и `~/.codex/skills/duo/SKILL.md`.

---

## 1. Терминология (vendor-neutral)

- **Хост-LLM** — LLM, из которой пользователь вызвал скилл (Claude Code или Codex CLI).
- **Партнёр-LLM** (или просто «партнёр») — другая LLM, с которой хост обсуждает задачу через внешний CLI. В режиме review это один партнёр (противоположный хосту); в режиме pair — оба (Claude и Codex), независимо от хоста.
- **Host file-write / host file-read** — запись/чтение файла, механизм специфичен для хоста (Write/Edit/Read tool в Claude, аналог в Codex).
- **Host text output** — финальный текстовый ответ хоста в интерфейсе пользователя (чат-сообщение).
- **Host memory between rounds** — оперативный контекст, который хост держит между раундами (переменные алгоритма, цитируемый блок `$PLAN`). Не файл.
- **Exec-скрипт** — внешний CLI-wrapper: `codex-exec.sh` или `claude-exec.sh` в `$SKILL_ROOT/.agents/scripts/`. Принимает промпт-файлом на stdin, пишет ответ в output-файл, возвращает exit code (0 = успех, 124 = timeout, иное = ошибка).

---

## 2. Переменные и пути

### $SKILL_ROOT

- `$SKILL_ROOT` — корень дерева, содержащего `.agents/`, `.claude/`, `.codex/`. Определяется обёрткой SKILL.md на основе расположения SKILL.md (три уровня вверх от `.claude/skills/duo/SKILL.md` или `.codex/skills/duo/SKILL.md`). Все пути ниже — относительно `$SKILL_ROOT`.

### Переменные цикла

- `$HOST_LLM` — `claude` или `codex` (задаётся обёрткой SKILL.md)
- `$PARTNER_LLM` — противоположный `$HOST_LLM`
- `$TEMP_ID` — уникальный идентификатор сессии. Получить через `date +%s` (секунды). НЕ использовать `python3 -c` — заблокировано хуком `fs-guard.sh` в Claude Code.
- `$WORKDIR` — рабочая директория контекста (см. раздел 4 обёртки)
- `$MAX_ITERATIONS` = `3` (жёсткий лимит раундов в режиме review)

### Пути артефактов

Временные файлы в `$SKILL_ROOT/.temp/`. Директория создаётся автоматически при первом запуске exec-скрипта.

Режим review (на каждом раунде N ∈ 1..3):

- Промпт раунда: `$SKILL_ROOT/.temp/duo-prompt-{TEMP_ID}-r{N}.md`
- Ответ партнёра: `$SKILL_ROOT/.temp/duo-output-{TEMP_ID}-r{N}.txt`

Режим pair:

- Единая задача для обоих партнёров: `$SKILL_ROOT/.temp/duo-pair-{TEMP_ID}-task.md`
- Ответ Claude-партнёра: `$SKILL_ROOT/.temp/duo-pair-{TEMP_ID}-claude.txt`
- Ответ Codex-партнёра: `$SKILL_ROOT/.temp/duo-pair-{TEMP_ID}-codex.txt`

Probe cache (capability probe):

- `$SKILL_ROOT/.temp/duo-probe-{HOST_LLM}-{CONFIG_FINGERPRINT}.json`
- `CONFIG_FINGERPRINT` = sha1-хеш от конкатенации: версия host CLI + содержимое этого REFERENCE.md. Любое изменение инвалидирует cache. TTL: 24 часа.

### Exec-скрипты

- `$SKILL_ROOT/.agents/scripts/codex-exec.sh` — wrapper для `codex exec` (Model: gpt-5.5, sandbox: read-only, timeout: 600s по умолчанию)
- `$SKILL_ROOT/.agents/scripts/claude-exec.sh` — wrapper для `claude -p` (Model: claude-opus-4-7, effort: xhigh, timeout: 600s)

Обе команды принимают: `<workdir> <prompt-file> <output-file> [--timeout N]`. Exit code `124` означает timeout.

### Ownership (граница слоёв)

| Слой | Что содержит |
|------|---|
| `.agents/skills/duo/REFERENCE.md` (этот файл) | Vendor-neutral алгоритм обоих режимов, шаблоны промптов, статусы, пути артефактов, правила валидации |
| `.agents/skills/duo/prompts/*.md` | Три текста промптов: review-round, pair-task, synthesis |
| `.agents/scripts/{codex,claude}-exec.sh` | Общие LLM-CLI утилиты, переиспользуются любым скиллом/агентом (duo, /planning через codex-worker) |
| `~/.claude/skills/duo/SKILL.md` | Claude-specific host-инструкции: какой tool для записи файлов, как выдать multiple tool calls в одном message, parallel tool use hint |
| `~/.codex/skills/duo/SKILL.md` | Codex-specific host-инструкции: аналоги для Codex CLI, упоминание парал. tool calls через Responses API, fallback sequential |

Правило: любые «Claude», «Write tool», «в чате», упоминания конкретных host-specific tools → SKILL.md обёрток. Файловые пути, exit codes, шаблоны промптов, status semantics, алгоритм — REFERENCE.md.

---

## 3. Режим `review` — итеративная рецензия (по умолчанию)

Цикл до 3 раундов рецензии, пока партнёр не вернёт `APPROVED` или не исчерпан лимит.

### 3.1 Подготовка (шаг 0)

Хост определяет:

- `$USER_REQUEST` — оригинальная формулировка запроса пользователя (как он написал)
- `$PLAN` — текущее обсуждаемое решение (цитируемый блок в host memory; если есть plan-файл — читать его host file-read и подставлять целиком каждый раунд, не дельтой)
- `$CONTEXT_ARTIFACTS` (опц.) — значимые .md проекта (CLAUDE.md, PRD, spec)
- `$WORKDIR` — корень контекста (см. 4.1)
- `$TEMP_ID` — unix-timestamp
- `$ACTIVE_BACKEND = $PARTNER_LLM` (меняется на `$HOST_LLM` после fallback, см. 3.3)
- `$ITERATION = 1`
- `$PREV_FINDINGS_DIGEST = ""`
- `$ROUND_HISTORY = []`
- `$LAST_SUCCESSFUL_OUTPUT = ""`

### 3.2 Цикл `while $ITERATION <= $MAX_ITERATIONS`

**Шаг 3.2.a — промпт раунда.** Хост делает host file-write в `.temp/duo-prompt-{TEMP_ID}-r{ITERATION}.md`, подставляя шаблон `.agents/skills/duo/prompts/review-round.md` с плейсхолдерами `{USER_REQUEST}`, `{PLAN}`, опционально `{CONTEXT_ARTIFACTS}`, и (с раунда 2) `{PREV_FINDINGS_DIGEST}`.

**Шаг 3.2.b — вызов партнёра.** Хост выполняет ОДНУ Bash-команду с абсолютными путями:

- если `$ACTIVE_BACKEND = codex`:
  ```
  bash $SKILL_ROOT/.agents/scripts/codex-exec.sh $WORKDIR \
       $SKILL_ROOT/.temp/duo-prompt-{TEMP_ID}-r{ITERATION}.md \
       $SKILL_ROOT/.temp/duo-output-{TEMP_ID}-r{ITERATION}.txt \
       --model gpt-5.5 --timeout 600
  ```
- если `$ACTIVE_BACKEND = claude`:
  ```
  bash $SKILL_ROOT/.agents/scripts/claude-exec.sh $WORKDIR \
       $SKILL_ROOT/.temp/duo-prompt-{TEMP_ID}-r{ITERATION}.md \
       $SKILL_ROOT/.temp/duo-output-{TEMP_ID}-r{ITERATION}.txt \
       --timeout 600
  ```

**Обработка exit code:**

- `0` → перейти к 3.2.c
- `124` (timeout) → хост сообщает «партнёр не ответил за 10 минут на раунде $ITERATION», break → финал **REVIEW_INTERRUPTED**
- non-zero при `$ACTIVE_BACKEND = $PARTNER_LLM` → fallback: хост сообщает «$PARTNER_LLM вернул ошибку, переключаюсь на $HOST_LLM», устанавливает `$ACTIVE_BACKEND = $HOST_LLM`, повторяет ТОТ ЖЕ раунд (не инкрементируя `$ITERATION`). Если и fallback-backend вернул non-zero → break → финал **REVIEW_INTERRUPTED**. Fallback происходит один раз за вызов скилла (per-call pin, не per-round).
- non-zero при `$ACTIVE_BACKEND = $HOST_LLM` → break → финал **REVIEW_INTERRUPTED**

**Шаг 3.2.c — парсинг ответа.** Хост host file-read'ом читает `.temp/duo-output-{TEMP_ID}-r{ITERATION}.txt`, сохраняет содержимое в `$LAST_SUCCESSFUL_OUTPUT`. Парсит **только** строку `## Status:` в финальном блоке:

- содержит `## Status: APPROVED` → `STATUS = APPROVED`
- содержит `## Status: CHANGES_REQUESTED` → `STATUS = CHANGES_REQUESTED`
- ни то, ни другое → `STATUS = FORMAT_ERROR`

Парсит также `## Findings summary` counts (справочно, не управляет циклом). Добавляет в `$ROUND_HISTORY`: `Раунд {ITERATION} ({ACTIVE_BACKEND}): {STATUS}, counts={...|n/a}`.

**Шаг 3.2.d — обновление плана** (ВСЕГДА, до решения о выходе).

Если `STATUS ∈ {CHANGES_REQUESTED, FORMAT_ERROR}`:

- Хост обновляет `$PLAN` в host memory (НЕ в plan-файле), применяя ВСЕ findings из тела ответа — Critical, Important, Minor, Suggestion.
- Critical/Important — устранить или аргументированно отклонить.
- Minor/Suggestion — учесть по существу; отказ только с обоснованием.
- Хост формирует `$PREV_FINDINGS_DIGEST` по строгому шаблону (одна строка на finding, в порядке как у партнёра: Critical → Important → Minor → Suggestion):

  ```
  - [Critical] <заголовок ≤80 символов> → учтено: <что сделал ≤140 символов>
  - [Important] <...> → отклонено: <причина ≤140 символов>
  - [Minor] <...> → учтено: <...>
  - [Suggestion] <...> → отклонено: <...>
  ```

  Без полных цитат, списков внутри, code-блоков.

**Шаг 3.2.e — решение о выходе.**

- `STATUS == APPROVED` → break → финал **APPROVED** (на раунде `$ITERATION`).
- `$ITERATION == $MAX_ITERATIONS` → break → финал **LIMIT_REACHED** (план уже обновлён в 3.2.d).
- иначе → `$ITERATION += 1`, continue.

`FORMAT_ERROR` ведёт себя как `CHANGES_REQUESTED` — безопасный default, не проскакиваем в APPROVED по битому ответу.

### 3.3 Fallback partner → host

Если `$ACTIVE_BACKEND = $PARTNER_LLM` упал с non-zero exit code — хост повторяет текущий раунд через свой же backend (`$HOST_LLM`). Это заменяет партнёра на зеркало хоста (хост как независимый рецензент плана хоста) — не идеально, но лучше прерывания. Fallback закрепляется до конца вызова.

### 3.4 Финализация

После break из цикла хост показывает в host text output:

1. **История раундов** — каждая строка из `$ROUND_HISTORY`.
2. **Ответ последнего раунда** полностью (`$LAST_SUCCESSFUL_OUTPUT`).
3. **Финальный статус** — APPROVED / LIMIT_REACHED / REVIEW_INTERRUPTED с одной фразой пояснения.
4. **Собственная оценка хоста** — с чем согласен, с чем нет.

Затем хост делает host file-write секции `## Статус ревью` в plan-файл (если применимо — когда скилл вызван из /planning или plan mode) по одному из трёх шаблонов (см. раздел 6).

---

## 4. Режим `pair` — параллельный опрос двух партнёров

Один проход без итераций. Хост посылает ОДНУ задачу одновременно обоим внешним LLM (Claude + Codex), получает два независимых ответа, синтезирует их в единый план.

### 4.1 Детекция режима (operational rule)

Хост применяет к `$ARGUMENTS` (строка после `/duo`):

1. Нормализовать: `trim`, `lowercase`.
2. Проверить regex `^pair([^a-z0-9_]|$)` — whole-word match.
3. Совпало → режим pair, тема = строка после первого слова `pair`.
4. Не совпало → режим review, тема = весь `$ARGUMENTS`.

Контрпримеры, НЕ активирующие pair: `pairing design`, `repair flow`.
Активирующие: `pair`, `pair <тема>`, `pair-programming tips` (дефис — граница слова). Если пользователь хочет тему со словом «pair» на review-режиме — использовать явный префикс: `review pair programming`.

### 4.2 Capability probe (ранее dry-run, теперь при каждом pair-вызове с кешем)

Перед первым pair-вызовом в сессии хост проверяет, реально ли параллелятся два Bash tool calls из одного message:

1. Вычислить `CONFIG_FINGERPRINT` = sha1(cli_version + settings.local.json + bash-rules.md + REFERENCE.md).
2. Прочитать `.temp/duo-probe-{HOST_LLM}-{FINGERPRINT}.json` host file-read'ом.
3. Если файл существует И не старше 24ч И поле `parallel` валидно boolean — использовать кэш.
4. Иначе — выполнить probe:
   - В одном assistant message запустить ДВЕ Bash-команды через `date +%s` (секундная точность; `python3 -c` заблокирован хуком `fs-guard.sh` в Claude Code):
     ```
     date +%s > $SKILL_ROOT/.temp/probe-1-start.txt; sleep 3; date +%s > $SKILL_ROOT/.temp/probe-1-end.txt
     date +%s > $SKILL_ROOT/.temp/probe-2-start.txt; sleep 3; date +%s > $SKILL_ROOT/.temp/probe-2-end.txt
     ```
   - Прочитать четыре timestamp (секунды).
   - `overlap` = `start[2] < end[1]` И `max(end[1], end[2]) - min(start[1], start[2]) <= 4` сек (параллель ~3с — разница 3с; sequential ~6с — разница 6с; threshold 4с надёжно разделяет).
   - Записать в `.temp/duo-probe-{HOST_LLM}-{FINGERPRINT}.json`: `{"parallel": <bool>, "measured_at": <iso8601>, "cli_version": "<str>", "overlap_s": <int>}`.
5. Если `parallel == true` — использовать параллельный режим (4.3).
6. Если `parallel == false` — fallback на sequential (4.4).

### 4.3 Параллельный pair (probe подтвердил параллель)

1. Хост собирает `$USER_REQUEST` и опц. `$CONTEXT_ARTIFACTS`.
2. Хост host file-write'ом записывает `$SKILL_ROOT/.temp/duo-pair-{TEMP_ID}-task.md`, используя шаблон `.agents/skills/duo/prompts/pair-task.md` с плейсхолдерами.
3. Хост выдаёт ДВА Bash tool calls в ОДНОМ assistant message (механизм зависит от хоста — см. обёртки SKILL.md):
   - ```
     bash $SKILL_ROOT/.agents/scripts/claude-exec.sh $WORKDIR \
          $SKILL_ROOT/.temp/duo-pair-{TEMP_ID}-task.md \
          $SKILL_ROOT/.temp/duo-pair-{TEMP_ID}-claude.txt \
          --timeout 600
     ```
   - ```
     bash $SKILL_ROOT/.agents/scripts/codex-exec.sh $WORKDIR \
          $SKILL_ROOT/.temp/duo-pair-{TEMP_ID}-task.md \
          $SKILL_ROOT/.temp/duo-pair-{TEMP_ID}-codex.txt \
          --timeout 600
     ```
4. Runtime хоста параллелит tool calls сам. Хост ждёт оба результата (exit codes обеих Bash-команд).
5. Хост выполняет per-output валидацию (4.5).
6. Хост синтезирует план (4.6).

### 4.4 Sequential fallback (probe показал: параллель не работает)

Тот же алгоритм, но два Bash tool calls выдаются в РАЗНЫХ assistant messages последовательно. Суммарное время ≈ sum(timeout обоих партнёров). Хост в host text output добавляет предупреждение: «pair выполнен последовательно — runtime хоста не поддерживает параллельные tool calls (см. .temp/duo-probe-*.json)».

### 4.5 Per-output валидация

Для каждого из двух output-файлов хост определяет локальный статус:

| Статус | Условие |
|--------|---------|
| `OK` | exit 0 И файл существует И размер ≥ 50 байт И содержит заголовок `## Подход` |
| `EMPTY` | exit 0 И (файл не существует ИЛИ размер < 50 байт) |
| `MALFORMED` | exit 0 И размер ≥ 50 байт И НЕ содержит `## Подход` (prose-only) |
| `FAILED` | exit ≠ 0 (включая 124 timeout) |

### 4.6 Агрегированный статус и синтез

| Локальные статусы (A, B) | Агрегат | Действие |
|---|---|---|
| OK, OK | **PAIR_COMPLETE** | Синтез по шаблону `synthesis.md`, все три раздела |
| OK, {EMPTY\|MALFORMED\|FAILED} | **PAIR_PARTIAL** | Синтез только по валидному ответу; статус-строка с причиной |
| {EMPTY\|MALFORMED\|FAILED}, OK | **PAIR_PARTIAL** | Симметрично |
| MALFORMED, MALFORMED | **PAIR_DEGRADED** | Best-effort синтез из prose-содержимого (без привязки к секциям) |
| MALFORMED, {EMPTY\|FAILED} | **PAIR_PARTIAL** | Best-effort по единственному prose |
| {EMPTY\|FAILED}, {EMPTY\|FAILED} | **PAIR_FAILED** | Синтез не выполняется; hard stop, рекомендация повторить с другим промптом или перейти в review |

Для синтеза хост применяет `.agents/skills/duo/prompts/synthesis.md` (vendor-neutral инструкция самому хост-LLM). Вывод в host text output:

```
**Статус:** <PAIR_COMPLETE | PAIR_PARTIAL | PAIR_DEGRADED | PAIR_FAILED>
(при PARTIAL/DEGRADED/FAILED — одна фраза с пояснением)

## Общее
…

## Расхождения и выбор
…

## Итоговый план
1. …
2. …
```

---

## 5. Exit codes / статусы (сводная таблица)

| Статус | Режим | Смысл |
|--------|-------|-------|
| APPROVED | review | Партнёр одобрил (нет Critical И Important) на раунде N/3 |
| LIMIT_REACHED | review | 3 итерации исчерпаны, остались блокирующие findings |
| REVIEW_INTERRUPTED | review | Цикл прерван (timeout или error обеих backend) до штатного завершения |
| PAIR_COMPLETE | pair | Оба партнёра дали валидный ответ (OK), синтез выполнен |
| PAIR_PARTIAL | pair | Один партнёр не дал валидного ответа; синтез по живому |
| PAIR_DEGRADED | pair | Оба partner'а — prose-only без секций; best-effort синтез |
| PAIR_FAILED | pair | Оба партнёра не ответили; синтез не выполнен |

---

## 6. Шаблоны записи `## Статус ревью` в plan-файл

Применяется только в режиме review, когда скилл вызван из контекста с plan-файлом (/planning или plan mode). Секция добавляется в НАЧАЛО plan-файла, до `## Контекст` / исходного тела.

### APPROVED

```
## Статус ревью

APPROVED на раунде {N}/3 ({backend}).
Партнёр-рецензент подтвердил: нет Critical и Important findings.
Minor: {N}, Suggestion: {N} — все учтены / отклонены с обоснованием в плане.
```

### LIMIT_REACHED

```
## Статус ревью

LIMIT_REACHED: после 3 итераций партнёр ({backend}) всё ещё возвращает CHANGES_REQUESTED.
Оставшиеся блокирующие замечания (не устранены и требуют внимания пользователя):
- [Critical] <заголовок> — <почему не устранено>
- [Important] <заголовок> — <почему не устранено>
- …

Minor/Suggestion последнего раунда учтены в плане.
```

### REVIEW_INTERRUPTED

```
## Статус ревью

REVIEW_INTERRUPTED на раунде {N}/3: <причина — timeout | partner error | host-fallback error>.
Последний актуальный план соответствует раунду {N-1} (или исходному, если N=1).
Рекомендация: повторить /duo на этом плане, когда проблема с backend устранена.
```

---

## 7. Ограничения и инварианты

- До 3 итераций ревью внутри одного `/duo review`. Блокирующие уровни — **Critical + Important**; Minor/Suggestion не блокируют цикл.
- Источник истины для выхода из цикла — строка `## Status:`. `## Findings summary` — справочное.
- Fallback `$PARTNER_LLM → $HOST_LLM` — **закрепляет host до конца вызова** (per-call pin). Обратного fallback нет.
- Любой timeout / non-zero / отсутствие `## Status:` → пометка в финальном статусе (REVIEW_INTERRUPTED или FORMAT_ERROR→CHANGES_REQUESTED), **не молчаливый СТОП**.
- `$PLAN` обновляется в host memory между раундами; host file-write в plan-файл — один раз в финале.
- Без state-файлов, без reviews-директорий, без `--output-schema` — скилл остаётся лёгким.
- Timeout partner — 600s на раунд (поменять можно передав `--timeout` в exec-скрипт).
- В режиме pair хост НЕ делает итераций; один проход, один синтез.

---

## 8. Шаблоны промптов

Три промпта живут в отдельных файлах (хост читает их host file-read'ом и подставляет плейсхолдеры):

- `$SKILL_ROOT/.agents/skills/duo/prompts/review-round.md` — промпт раунда режима review (плейсхолдеры `{USER_REQUEST}`, `{PLAN}`, `{CONTEXT_ARTIFACTS}`, `{PREV_FINDINGS_DIGEST}`)
- `$SKILL_ROOT/.agents/skills/duo/prompts/pair-task.md` — единая задача для обоих партнёров режима pair (плейсхолдеры `{USER_REQUEST}`, `{CONTEXT_ARTIFACTS}`)
- `$SKILL_ROOT/.agents/skills/duo/prompts/synthesis.md` — инструкция хосту по синтезу двух pair-ответов (без плейсхолдеров, читается целиком)

Все три — vendor-neutral: используют термины «хост», «партнёр-рецензент», не упоминают Claude/Codex/Write tool.

---

## 9. Host-specific детали — только в SKILL.md обёрток

НЕ в этом файле:

- Какой tool хост использует для записи файлов (Write/Edit в Claude, аналог в Codex)
- Как хост выдаёт два tool calls в одном assistant message (parallel tool use в Claude Code; Responses API parallel tool calls в Codex)
- Триггеры слов для активации скилла («codex», «обсуди с кодексом», «два мнения» и т.п.)
Это граница vendor-agnostic / vendor-specific — канон остаётся переносимым, обёртки адаптируют к хосту.
