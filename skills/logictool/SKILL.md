---
name: logictool
description: Use when asked for logictool or the project uses its index. Find scripts, refresh blocks, rename/split behavior, export graphs.
---

# Logictool

Run from project root or use `--root <project>` throughout. Use project `temp/` (private subdir with concurrent agents). Below, prefix commands with `logictool` and append `--json`.

## Start and locate

- `status` must return state and revision. Missing/broken CLI or inaccessible Git: report pending sync and use source for independent work. Never fabricate results or hand-edit the index.
- State `missing`: reuse enclosing Git worktree or `git init` at project root if none, then `init`. Never stage/commit for index work. New/`partial`: resume via `changes`, prioritizing the request.
- `search "<terms>" --limit 5` uses AND. On miss, try fewer terms/aliases, then read source directly. `show <id>` opens a block. `related <path>` finds blocks sharing a script. Read source before editing.
- `deprecated` in warnings or hit statuses (including direct lookups): pause, save query/filters, sync all affected blocks across pages, then repeat from page one. Resume only when clear. On failure report IDs and blocker.

## Follow-up edits

Compare the latest request/reference to live implementation even if close or previously reported complete. Apply concrete differences. Verify through the normal entry point when possible. For visuals compare the render to the reference, or report source checks and the visual verification gap. Check this turn's diff before claiming edits. Index operations only verify the index. If already correct, report what matched and that no edit was needed. Ask only if material ambiguity blocks the edit.

## Sync

Run on deprecation and before every final response. Coordinate one final sync after delegated edits.

1. `changes`: collect all pages and affected IDs before writes (restart paging after writes). If ready and empty, skip writes.
2. Read changed scripts. For deletions, inspect references and check for moves. Save exact discovered `{path, version}` per inspected file in `temp/inspected.jsonl`.
3. Rewrite affected blocks from source. Save complete JSONL records in `temp/blocks.jsonl` with `id, feature, title, description, keywords[], scripts[]`. One behavior per block: trigger, outcome, important failure case. Use verified project-relative script paths with forward slashes. Resubmit unchanged blocks if a changed file needs a refresh receipt.
4. Use latest returned revision as `<rev>` for every write:
   - `upsert --file temp/blocks.jsonl --inspected temp/inspected.jsonl --if-revision <rev>`
   - `remove <id> --inspected temp/inspected.jsonl --if-revision <rev>` only for vanished behavior.
   - After dependent writes succeed, `review --file temp/inspected.jsonl --if-revision <rev>`. Include inspected files without blocks. Never review unread files.
5. Repeat `changes`. If empty and checkpoint needed, `checkpoint --if-revision <rev>`. On revision/file conflict reread affected data before retrying. Report persistent conflicts as pending.

## Identity and graphs

- Script move: preserve ID. Identity/scope change: `rename <from> <to> --if-revision <rev>`. Add `--scope namespace` only if every match moves. For splits, move original behavior to its verified scope, upsert distinct new behaviors, and keep shared behavior separate.
- Graph: refresh relevant blocks, run `debug` (optional `--feature <name>` or `--id <id>`), link `images` PNGs across pages.
