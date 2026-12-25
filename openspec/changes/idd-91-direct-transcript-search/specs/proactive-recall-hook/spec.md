## ADDED Requirements

### Requirement: A prompt that refers to the past makes the hook remind the model

The plugin SHALL register a `UserPromptSubmit` hook. When the prompt matches the cue file, the hook SHALL print exactly one line that says the prompt refers to the past and that `ltm_query` searches earlier conversations with a few short terms; it SHALL NOT run `ltm` or any query. Otherwise it SHALL print nothing.

ASCII letters in a cue SHALL match regardless of case. Matching SHALL have two stages: a match of the cue file against the whole hook input, and, only when that matches, a match against the prompt after removing `<system-reminder>…</system-reminder>` spans. A prompt that begins with one of the shapes Claude Code itself generates (`<`, `Base directory for this skill`, `This session is being continued`, `(Re-invocation of`, `Stop hook feedback:`) SHALL count as no match. When `python3` is missing or the input cannot be parsed, the first stage SHALL decide alone, because a superfluous reminder costs one line.

`LTM_RECALL_MODE` SHALL accept `cued` (the default) and `off`. `off` SHALL print nothing. Any other value, including the former `always`, SHALL behave as `cued` and SHALL be named once per session on standard error. The hook SHALL exit 0 in every case and SHALL NOT emit a decision.

#### Scenario: A cue produces the reminder

- **WHEN** a prompt contains a cue
- **THEN** standard output is one line that names `ltm_query`, and no `ltm` process was started

##### Example: Which prompts are reminded

| `LTM_RECALL_MODE` | Prompt | Output |
| ----------------- | ------ | ------ |
| unset | `上次那個 flock 的決定是什麼` | the reminder |
| unset | `幫我改這個函式` | nothing |
| unset | `Stop hook feedback:` then a cue on the next line | nothing |
| unset | `<system-reminder>earlier</system-reminder> 改這個` | nothing |
| `off` | `上次那個 flock 的決定是什麼` | nothing |
| `always` | `幫我改這個函式` | nothing, and one line on standard error |

#### Scenario: A missing interpreter still reminds

- **WHEN** `python3` is not on `PATH` and the raw input contains a cue
- **THEN** the hook prints the reminder and exits 0

##### Example: No python3

- **GIVEN** a `PATH` without `python3`
- **WHEN** the prompt is `上次那個 flock 的決定是什麼`
- **THEN** the reminder is printed

## MODIFIED Requirements

### Requirement: The hook records only closed-set outcome labels

When `LTM_RECALL_STATS_FILE` is set the hook SHALL append one line per invocation of the form `<unix seconds> <label>` where `<label>` is one of `off`, `synthetic`, `miss`, `hit`, and SHALL write nothing else — no prompt text, no cue, no session id. When the variable is unset nothing is recorded.

#### Scenario: Stats never contain prompt text

- **WHEN** three prompts run with the variable set: one cue hit, one miss, one Claude-Code-generated shape
- **THEN** the file holds exactly three lines whose labels are `hit`, `miss`, `synthetic` in that order and none of the prompt text

##### Example: Three labels

- **GIVEN** the prompts `上次那個決定`, `幫我改`, and `Stop hook feedback:` followed by `上次`
- **WHEN** the hook runs for each
- **THEN** the labels in the file are `hit`, `miss`, `synthetic`

### Requirement: The cue file is a plain-text enumeration that documents its own miss cost

The cue file SHALL be UTF-8 text with one POSIX extended regular expression per line. Lines that are empty or begin with `#` SHALL be ignored. The hook SHALL read the file at the path in `LTM_RECALL_CUES` when set, else `${CLAUDE_PLUGIN_ROOT}/hooks/recall-cues.txt`. The path SHALL be a **regular file**: anything else is treated as unreadable, because reading a fifo could block the prompt. The shipped file's header comment SHALL state that the list is an enumeration, that it will miss prompts that refer to the past in other words, that the cost of a miss is that the model is not reminded, and that the anchors `^` and `$` must not be used, because the first stage matches the whole input. When the file cannot be read the hook SHALL treat every prompt as no match and SHALL write one line to standard error naming the path.

#### Scenario: Custom cue file overrides the shipped one

- **WHEN** `LTM_RECALL_CUES` points to a readable file containing only the line `deploy`
- **THEN** a prompt containing `deploy` is reminded and a prompt containing `上次` is not

##### Example: One custom cue

- **GIVEN** a cue file with the single line `deploy`
- **WHEN** the prompts `deploy 那件事` and `上次那件事` are submitted
- **THEN** only the first produces the reminder

#### Scenario: Unreadable cue file fails closed

- **WHEN** `LTM_RECALL_CUES` points to a path that does not exist
- **THEN** nothing is printed on standard output, and standard error contains the path once

##### Example: A path that does not exist

- **GIVEN** `LTM_RECALL_CUES` set to `/nonexistent/cues.txt`
- **WHEN** the prompt `上次那件事` is submitted
- **THEN** standard output is empty and standard error contains `/nonexistent/cues.txt`

### Requirement: Session start reminds Claude that recall exists

The plugin SHALL register a `SessionStart` hook that prints one line to stdout naming the `ltm_query` tool, saying that it takes a few short terms, and, unless `LTM_RECALL_MODE` is `off`, saying that prompts which refer to the past are pointed out again, for every `source` value (`startup`, `resume`, `clear`, `compact`). The hook SHALL run no query and SHALL exit 0 within 5 seconds.

#### Scenario: Resume also reminds

- **WHEN** a session starts with `source` equal to `resume`
- **THEN** the hook prints exactly one line containing `ltm_query`

##### Example: Every source

- **GIVEN** the sources `startup`, `resume`, `clear` and `compact`
- **WHEN** the hook runs for each
- **THEN** each run prints exactly one line containing `ltm_query`

## REMOVED Requirements

### Requirement: A cue-gated prompt hook injects pointered recall within the hook budget

**Reason**: The hook passed the whole prompt as the query. With literal terms a sentence matches almost nothing, and the model picks better terms than a script (#91, decision of 2026-12-25).
**Migration**: The new requirement above. The user no longer waits for a query after submitting a prompt.

### Requirement: The hook's subprocesses run under one deadline, and degradation is visible to the model and never blocks the prompt

**Reason**: The hook starts no query and probes no binary, so there is no long-running child to bound and no failed recall to announce.
**Migration**: None.
