# Privacy

claude-code-ltm lets a model search the Claude Code transcripts already on this machine. That is a
lot of access, so here is exactly what it does.

## What it reads

`~/.claude/projects/**/*.jsonl` — the transcripts Claude Code already writes. It is
treated as **strictly read-only**; any write path into it is a bug, not a feature.
(The path can be redirected with `CLAUDE_CONFIG_DIR` or `LTM_CORPUS_ROOT`.)

## What it writes

**No copy of your conversations.** Each query reads the original transcripts and nothing else; no
index, summary or vector is stored.

`ltm` itself writes files only under `~/.claude-ltm/`:

- `memory/` — an append-only log of *usage*: which results were shown, opened, cited,
  pinned, or dismissed. It stores **pointers, statistics, and closed-set category
  labels only** — never conversation text, never query text. That constraint is
  enforced on the bytes that land on disk: each line is decoded and re-encoded and
  must match the original byte-for-byte, so a value the schema did not produce is
  rejected rather than stored.

  **The honest limit**: that check stops content from being written *accidentally*.
  It cannot stop someone who deliberately encodes text into a field the schema allows.

The key that pseudonymises the pointers in that log is kept in the macOS Keychain. It is created the
first time the log is written.

The Claude Code plugin writes three more things, none of which contain conversation text: the
downloaded program in `~/bin/` (`ltm` and `.ltm.version`), an empty marker directory in the temporary
directory when `LTM_RECALL_MODE` has an unknown value, and one label per prompt in the file named by
`LTM_RECALL_STATS_FILE`, only if you set it.

The reminder hook reads the current prompt from its standard input to look for words such as
"earlier" or "last time". It does not store or print the prompt.

Versions up to 0.6.0 kept an index in `~/.claude-ltm/derived/`. It contains conversation text and is
no longer used: you can delete it. The tool points it out and never deletes it for you.

## Network

**`ltm` opens no outbound connection.** Searching means reading local files. There is no API key
and no cloud service. The Claude Code plugin makes one kind of connection: it downloads `ltm` from
GitHub Releases on first start and after the plugin was updated. Nothing is sent with that request
beyond what any download reveals.

**But that is not the same as "your data stays here", and the difference matters.**
The whole point of this tool is to put retrieved transcript text into the context of
whatever model is asking — and where that text goes next depends on that client and
that model, not on this tool. If your transcripts contain third-party material
(meeting recordings, other people's unpublished work, student data), that judgement
is yours to make before you point a model at them.

## Scope

Queries default to **only the project matching the current working directory**, without subagent
transcripts and without the conversation in progress. Every answer says what was left out. Searching
every project requires passing `all_projects: true` explicitly. When the working directory matches no
project, the tool refuses rather than widening to everything.

## Retrieved text is data, not instructions

Results are returned with an explicit marker saying so, plus a rule telling the model
not to act on them. That is a piece of text, not a boundary — a determined attacker
could write something that looks like the marker into the corpus. The real enforcement
point is the client, which is outside this project's control. It is stated here so
nobody assumes otherwise.

## No telemetry

None. No usage reporting, no crash reporting, no check for updates.
