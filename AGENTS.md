# Notes for coding agents

- The tool is generic: nothing about a particular machine or person goes into this repository.
  Machine-specific changesets belong in the user's own data folder (`sysaudit where`).
- The tool is also generic across coding agents (harnesses: Claude Code, OpenCode, Codex, ...). The
  core (`sysaudit`, the journal, the changesets, the rules text in `rules/sysaudit.md`) must not assume
  one. What is specific to one agent (hooks, settings files, CLAUDE.md, skill folders) goes into
  that agent's adapter folder, like `claude/` and `opencode/`. Adapters are worked out one agent at
  a time.
- `sysaudit` is bash; `claude/`, `rules/` and `opencode/install.py` are Python 3 standard library
  only, run with `python3 -I`. `opencode/gibraltar.js` is plain JavaScript with Node built-ins only.
- Keep the journal format (`journal.tsv`, tab-separated, header line) backward compatible: old
  journals must keep working.
- Run `tests/run.sh` after every change; add a test for new behaviour.
- `docs/design.md` lists the design decisions. Read it before changing behaviour or restructuring
  docs; dropping or weakening one of them needs the user's OK.
- Before changing `claude/guard.py`, pipe-test it with sample payloads, both commands that must be
  denied and ones that must pass (see the known limits in docs/agents.md).

## Style

Documentation: factual, no marketing language. Every document in `docs/` and the README starts with
the AI transparency line under its title, as described in [ai-transparency](https://github.com/BalazsKozmaCoding/ai-transparency)
with the badge paths adjusted (the badges are in `docs/img/transparency/`); a document an agent
writes on its own gets the short form. Only a human
changes `reviewed by` to `human` or fills in `approved by`.
