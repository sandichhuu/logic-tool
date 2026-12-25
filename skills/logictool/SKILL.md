---
name: logictool
description: Use when asked for logictool or the project uses its index. Find scripts, recall and verify saved behavior, refresh or rename blocks, and export graphs.
---

# Logictool

Run from project root or use `--root <project>` throughout. Use project `temp/` (private subdir with concurrent agents). Below, prefix commands with `logictool` and append `--json`.

## Start and locate

- `status` must return state and revision. Missing/broken CLI or inaccessible Git: report pending sync and use source for independent work. Never fabricate results or hand-edit the index.
- State `missing`: reuse enclosing Git worktree or `git init` at project root if none, then `init`. Never stage/commit for index work. New/`partial`: resume via `changes`, prioritizing the request. Read source and upsert missing behaviors as you verify them.
- `search "<terms>" --limit 5` uses AND. On miss, try fewer terms/aliases, then read source directly. `show <id>` opens a block. `related <path>` finds blocks sharing a script. Read source before editing.
- Use `search "<terms>" --limit 5 --select id,scripts` when you only need source paths. Use `show --ids <id,...>` to open multiple blocks in one call.
- For a known block and line range, use `show <id> --start-line <N> --line-count <N>` to read just those source lines. Add `--script <path>` when the block has multiple scripts. Start lines are 1-based and the default count is 40. The response includes the actual line count.
- `deprecated` in warnings or hit statuses (including direct lookups): pause, save query/filters, sync all affected blocks across pages, then repeat from page one. Resume only when clear. On failure report IDs and blocker.

## Follow-up edits

Compare the latest request/reference to live implementation even if close or previously reported complete. Apply concrete differences. Verify through the normal entry point when possible. For visuals compare the render to the reference, or report source checks and the visual verification gap. Check this turn's diff before claiming edits. Index operations only verify the index. If already correct, report what matched and that no edit was needed. Ask only if material ambiguity blocks the edit.

## Behavior memories

- Before changing logic, find the affected blocks via search and `related <path>` for the scripts you intend to edit. Follow pagination for related IDs, open relevant blocks with `show` or batched `show --ids`, and read their `memories`. Repeat for additional behavior or scripts brought into scope during the edit.
- Treat each applicable memory as a user-specified behavior to verify. Before finishing, exercise its condition and check the expected outcome using an existing test or a focused reproduction. If execution is blocked, inspect the affected code and report which keys remain unverified. If the request requires changing a saved behavior, resolve that conflict with the user before editing.
- When the user asks to remember a KEY and description, identify the block that owns the behavior and open its complete record. Write an upsert record with the existing block fields and the full `memories` array, adding or replacing the entry for that exact key. Use `--if-revision` with the revision returned by `show`. On a revision conflict, reread and merge before retrying. Confirm placement with `show`.
- Omit `memories` during routine refreshes. An explicit array replaces the whole list and `[]` clears it. Rename retains memories. When splitting a block, read its memories before the split and carry each one to the resulting block whose behavior it constrains. Ask the user if the correct placement is materially ambiguous.

## Sync

Run on deprecation and before every final response. Coordinate one final sync after delegated edits.

1. `changes`: collect all pages and affected IDs before writes (restart paging after writes). If ready and empty, skip writes.
2. Read changed scripts. For deletions, inspect references and check for moves. Save exact discovered `{path, version}` per inspected file in `temp/inspected.jsonl`.
3. Write new and affected blocks from source in the compact format below. Save complete JSONL records in `temp/blocks.jsonl`. Run `lint --file temp/blocks.jsonl` and resolve confirmed redundancy before upsert. Resubmit verified owners of changed files even when their records are identical if a refresh receipt is required.
4. Use latest returned revision as `<rev>` for every write:
   - `upsert --file temp/blocks.jsonl --inspected temp/inspected.jsonl --if-revision <rev>`
   - `remove <id> --inspected temp/inspected.jsonl --if-revision <rev>` only for vanished behavior.
   - After dependent writes succeed, `review --file temp/inspected.jsonl --if-revision <rev>`. Include inspected files without blocks. Never review unread files.
5. Repeat `changes`. If empty and checkpoint needed, `checkpoint --if-revision <rev>`. On revision/file conflict reread affected data before retrying. Report persistent conflicts as pending.

## Compact block format

Use this format on every create or refresh. Write and submit records as part of the workflow without waiting for a separate indexing request.

- One independently searchable behavior per block. Keep a trigger and its outcome together, including failure or rollback when it changes the outcome.
- `id`: stable `feature.behavior` key. `feature`: reuse the existing group. `title`: short action phrase using terms an agent is likely to search for.
- `description`: put the trigger or condition and observable effect first. Use terse clauses, exact identifiers or error codes where they carry meaning. Keep only distinctions that change behavior or direct the next source read. Drop filler, title restatement and routine implementation steps. Preserve ordering, branches and invariants when they matter. Prefer recognizable terms over invented abbreviations.
- `keywords`: distinct search aliases or identifiers missing from the ID, title and description. Use `[]` if none add retrieval value.
- `scripts`: verified project-relative entry points and files that implement the behavior. Use forward slashes. Include shared helpers only when they determine a relevant outcome.

```json
{"id":"inventory.world-drop","feature":"Inventory","title":"Drop item on map","description":"Release outside grid → spawn on map, then remove from grid. Spawn failure → keep item.","keywords":["drag","world-drop"],"scripts":["src/InventoryDrag.cs","src/WorldDrop.cs"]}
```

## Identity and graphs

- Script move: preserve ID. Identity/scope change: `rename <from> <to> --if-revision <rev>`. Add `--scope namespace` only if every match moves. For splits, move original behavior to its verified scope, upsert distinct new behaviors, and keep shared behavior separate.
- Graph: refresh relevant blocks, run `debug` (optional `--feature <name>` or `--id <id>`), link `images` PNGs across pages.
