# logictool

**logictool** is a CLI that helps AI agents find the code behind a product feature. It keeps a searchable map of the project's behavior in a local file, `.logictool/index.bin`. An agent can look up a feature, read a short description, and open the relevant scripts without spending tokens exploring the whole repository again.

**Status** — LogicTool implements the v1 CLI and local stdio API. See the [implementation plan](documents/implement_v1.md) for contracts and acceptance criteria.

## Install

1. Download [logictool.exe](https://github.com/sandichhuu/logic-tool/releases/tag/helloworld), then add it to your `PATH`.
2. Open Antigravity, OpenCode, Codex, or a similar application, then type `init logictool`.

Everything will be set up automatically, helping the agent understand the code better in future prompts, reducing incorrect code changes, and limiting reads of unrelated files.

## Build

Build from the repository root. All targets use D with `-betterC`. Build intermediates go under `temp/build/<target>/` and binaries go under `dist/<target>/`. Git is required at runtime.

| Command | Binary | Build tools |
| --- | --- | --- |
| `build.bat windows_x64` | `dist/windows_x64/logictool.exe` | DMD and a Windows x64 linker |
| `build.bat windows_arm64` | `dist/windows_arm64/logictool.exe` | LDC and MSVC tools and SDK configured for ARM64 |
| `sh build.sh linux_x64` | `dist/linux_x64/logictool` | LDC and a native x64 Linux toolchain (glibc) |
| `sh build.sh linux_arm64` | `dist/linux_arm64/logictool` | LDC and a native ARM64 Linux toolchain (glibc) |
| `sh build.sh macos_x64` | `dist/macos_x64/logictool` | LDC and Xcode Command Line Tools on Intel macOS |
| `sh build.sh macos_arm64` | `dist/macos_arm64/logictool` | LDC and Xcode Command Line Tools on Apple Silicon |

`build.bat` defaults to `windows_x64` and accepts `arm64` as an alias for `windows_arm64`. For either Linux target from Windows, set `LOGICTOOL_LINUX_CC` to a compiler driver configured with the matching Linux linker and sysroot before calling `build.bat`.

The [GitHub Actions workflow](.github/workflows/build.yml) runs on pushes to the `release` branch. After all six targets pass acceptance, it publishes a GitHub Release tagged `release-<commit-sha>` with an archive for each target.

To run the suite locally, use `python bench/acceptance.py <path-to-binary>`. The PNG debug command uses the built-in bitmap font on Linux and macOS, with placeholder glyphs for unsupported characters.

## Dependency policy

Build with D `betterC`. Implement storage, indexing, ranking, and JSON handling directly in the project. Use native OS APIs for file access, locking, and console I/O. Do not depend on external libraries, bundled library code, Phobos, or Druntime.

## How agents use it

Git must be installed. On initialization, logictool reuses the enclosing Git worktree or runs `git init` at the project root if none exists. It never stages or commits files. The Git executable is a runtime prerequisite. No Git library is linked.

1. **First prompt.** The agent runs `logictool status` from the project. If the index is missing, the agent runs `logictool init`, explores the source, and records logic blocks in batches. The agent interprets the code. The CLI stores and indexes the results.
2. **Later prompts.** The agent extracts keywords from the prompt and searches the index. It passes matching block IDs to subagents, which can fetch the descriptions and script paths directly. If there is no useful match, the agent explores the relevant code and records what it learns.
3. **After every prompt.** Before replying, the agent automatically runs `changes`, updates affected blocks, records reviewed file versions, and checkpoints when nothing remains pending. A ready index with no changes needs no write. An interrupted review resumes from the last saved batch.

Keep all intermediate files inside the project's `temp/` directory. Exclude `temp/`, `dist/`, and `.logictool/` from source scans.

### When search returns `deprecated`

Git changes trigger a review of every block that references a changed script. A `deprecated` warning means the saved description may be out of date. The agent must pause the task, inspect the current code, rewrite affected descriptions and script references, remove obsolete blocks, and review the exact file versions. Repeat the original search and proceed only when the warning clears. If the refresh fails, report the blocker.

For example, editing `src/WorldDrop.cs` can produce this search result before the next prompt finishes.

```json
{"revision":12,"hits":[{"id":"inventory.world-drop","status":"deprecated","changedPaths":["src/WorldDrop.cs"]}],"warnings":[{"code":"deprecated","blockIds":["inventory.world-drop"]}],"nextCursor":null}
```

## What belongs in a logic block?

A block describes one recognizable behavior at the level a user or developer would ask about. Group related behaviors under a feature. Keep the ID stable when scripts move, and include only the files that implement the behavior.

For example, an inventory may support two different kinds of drag and drop.

| Block ID | Behavior | Related scripts |
| --- | --- | --- |
| `inventory.grid-move` | Drag an item freely within the grid. Restore its original position if the target cells are occupied. | `src/InventoryGrid.cs`, `src/ItemPlacement.cs` |
| `inventory.world-drop` | Drag an item outside the inventory to place it on the map. Remove it from the grid only after it spawns. | `src/InventoryDrag.cs`, `src/WorldDrop.cs` |

For a prompt like “Items disappear when I drag them onto the map,” the agent can search for `inventory map` and start with the world drop handler.

### Behavior memories

Ask the agent to remember a key and a behavior, for example, “Remember `DROP-KEEPS-ITEM`. If spawning fails, the item must remain in the grid.” The agent saves it on the block that owns the behavior. The LogicTool skill reads applicable memories before editing and verifies them before finishing.

The optional `memories` array holds up to 32 `{"key":"DROP-KEEPS-ITEM","description":"If spawning fails, the item must remain in the grid."}` entries. Keys are case-sensitive and unique within a block. Use `show` to read the complete list. To edit a memory, send the updated list with the block and the revision from `show`. An explicit empty list clears the memories. Update older LogicTool binaries before using an index containing saved memories.

## CLI design

Run commands from the project root or pass `--root <path>`. Use `--json` for machine-readable output. Diagnostics go to stderr.

```sh
logictool status --json
logictool init
logictool changes --json
logictool upsert --file temp/blocks.jsonl --json
logictool review --file temp/reviewed.jsonl --if-revision 11
logictool status --json
logictool checkpoint --if-revision 12
logictool search "inventory map" --limit 5 --json
logictool show inventory.world-drop --json
logictool related src/WorldDrop.cs --json
logictool changes --json
```

The example assumes the upsert returned revision 11 and the review returned 12. Use the revisions from your own scan. Save the path and version of each inspected file in `temp/reviewed.jsonl`.

| Command | Contract |
| --- | --- |
| `status` | Return the index state (`missing`, `partial`, or `ready`), revision, and block count. |
| `init-skills` | Install or refresh bundled logictool files under `.agents/skills/`, `.claude/skills/` and `.cursor/skills/`. Append only missing instructions to `AGENTS.md`. Works before `init`. |
| `init` | Create the project index if absent. Preserve existing records. |
| `upsert --file <path or ->` | Stream one JSON block per line from a file or stdin. Insert or replace by ID. Omit `memories` to retain saved entries on an existing block. Use `--if-revision N` to reject stale writes. |
| `lint --file <path or ->` | Validate JSONL using the upsert schema without opening the index. Return `checked` and advisory `warnings` for duplicate keywords, descriptions starting with their title, and matching descriptions. For descriptions in the same feature with at least six words and at most 512 normalized bytes, also report pairs one word apart. Comparisons fold ASCII case and normalize ASCII separators. Warnings alone exit successfully. |
| `search <query>` | Return ranked summaries. Filter by `--feature` or `--path`. Default to 10 hits and use `--cursor` for the next page. Use `--select id,scripts` to retrieve paths in the same call. Select from `id,title,summary,scriptCount,scripts`. Status, changed paths for deprecated hits, warnings and pagination are independent of field selection. |
| `show <id>` | Return the complete block, including keywords, scripts, and memories. Use `show --ids <id,...>` for up to 32 distinct IDs in input order at one revision. The `blocks` array contains `{block,status,changedPaths?}` entries with shared top-level `warnings`. An unknown ID fails the batch with `BLOCK_MISSING`. |
| `show <id> --start-line <N>` | Return the block ID, freshness, and a UTF-8 source excerpt from a 1-based start line. Set `--script <path>` when the block has multiple scripts. Use `--line-count <N>` for 1 to 200 lines (default 40). The excerpt is limited to 16 KiB. The response gives `path`, `startLine`, actual `lineCount`, and `content` for a verified block. A deprecated block returns its changed paths and warning. |
| `related <path>` | Find every block referencing a project-relative script path. |
| `changes` | Compare Git changes against reviewed file versions, including committed, staged, unstaged, and untracked files. Return affected block IDs. |
| `review --file <path-or-dash> --if-revision N` | Record inspected paths and versions so the next prompt can resume unfinished work. |
| `rename <from> <to> --if-revision N` | Rename one block or use `--scope namespace` to move a group atomically. |
| `debug [--feature <name>] [--id <id>]` | Export a PNG graph of logic nodes, full descriptions, and related scripts under `temp/debug/`. |
| `checkpoint --if-revision N` | Mark a completed scan as ready and save its file snapshot. Only checkpoint after reviewing all changes. |
| `remove <id>` | Delete a block and its index entries. Leave source files intact. |
| `compact` | Rebuild live records and atomically replace the index while preserving its revision. |

### Splitting a feature

If the original inventory belongs entirely to the player, move its namespace and add the NPC behavior separately.

```sh
logictool rename inventory inventory_of_user --scope namespace --feature "User inventory" --if-revision 12
logictool upsert --file temp/npc-blocks.jsonl --if-revision 13
logictool debug
```

The rename preserves suffixes such as `.grid-move`. If both inventories share grid placement, keep that block under `inventory` and rename only the player-specific blocks. The agent creates separate `inventory_of_npc` blocks for behavior it verifies in the code.

### Example input

Each line in `temp/blocks.jsonl` is a complete record. Paths are relative to the project root and use forward slashes.

```json
{"id":"inventory.world-drop","feature":"Inventory","title":"Drop an item on the map","description":"Spawn the item on the map before removing it from the grid.","keywords":["drag","drop","map","world","spawn"],"scripts":["src/InventoryDrag.cs","src/WorldDrop.cs"]}
```

### Example search response

```json
{
  "revision": 12,
  "hits": [
    {
      "id": "inventory.world-drop",
      "status": "verified",
      "title": "Drop an item on the map",
      "summary": "Spawn the item on the map before removing it from the grid.",
      "scriptCount": 2
    }
  ],
  "warnings": [],
  "nextCursor": null
}
```

## Local API design

For repeated queries, start `logictool serve --stdio` once per project. Send one JSON request per line over stdin and read one response per line from stdout. Each request reopens the committed index so the session sees other writers and compaction.

```json
{"id":1,"method":"search","params":{"query":"inventory map","limit":5}}
{"id":2,"method":"show","params":{"id":"inventory.world-drop"}}
{"id":3,"method":"related","params":{"path":"src/WorldDrop.cs"}}
{"id":4,"method":"search","params":{"query":"inventory map","select":["id","scripts"]}}
{"id":7,"method":"show","params":{"id":"inventory.world-drop","script":"src/InventoryDrop.cs","startLine":30,"lineCount":25}}
{"id":5,"method":"show","params":{"ids":["inventory.grid-move","inventory.world-drop"]}}
{"id":6,"method":"lint","params":{"blocks":[{"id":"inventory.world-drop","feature":"Inventory","title":"Drop item on map","description":"Spawn before removing from grid.","keywords":["drag"],"scripts":["src/WorldDrop.cs"]}]}}
```

Method names match the CLI commands. Use camelCase for parameters such as `ifRevision`. The `upsert` method accepts a `blocks` array. Successful responses wrap the CLI JSON output in `result` and echo the request ID. Errors carry a stable code so agents can decide whether to retry.

```json
{"id":4,"error":{"code":"REVISION_CONFLICT","message":"Read the latest revision before retrying."}}
```

## Fast search across large projects

- **Build an inverted index.** Map each term to a sorted list of numeric block IDs. Record which fields matched so the CLI can rank results without loading every description. Store separate lookup tables for exact block IDs and script paths.
- **Start with the rarest term.** For `inventory map`, read the shorter list first and check its IDs against the longer list. Keep only the highest-ranked matches needed for the page. Use byte offsets to read their records directly from the binary file.
- **Rank useful matches first.** Match all query terms by default. Prioritize exact block IDs, then titles and keywords, then descriptions. Break ties by block ID for consistent pagination.
- **Keep responses small.** Return short summaries first. Fetch full records only for selected hits. Bind cursors to the query and index revision so agents can restart a search if the index changes.
- **Update incrementally.** Compare file metadata and content hashes during change detection. Revisit only affected blocks. Commit block data, script links, and search entries together in bounded batches.
- **Support concurrent agents.** Allow one writer to append a batch under an OS file lock. Publish a new revision only after flushing its records and index entries. Readers use the last committed revision and ignore incomplete writes.
- **Bound index growth.** Periodically merge batches into a temporary file, discard superseded records and deleted IDs, then atomically replace the index. Keep the previous file available to active readers until they finish.

To evaluate performance, measure cold and warm search latency at the 50th and 95th percentiles, indexing throughput, and disk usage at 10,000, 100,000, and 1,000,000 blocks. Include common keywords, rare terms, and exact path lookups.

## Star History

<a href="https://www.star-history.com/?repos=sandichhuu%2Flogic-tool&type=date&legend=top-left">
 <picture>
   <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/chart?repos=sandichhuu/logic-tool&type=date&theme=dark&legend=top-left" />
   <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/chart?repos=sandichhuu/logic-tool&type=date&legend=top-left" />
   <img alt="Star History Chart" src="https://api.star-history.com/chart?repos=sandichhuu/logic-tool&type=date&legend=top-left" />
 </picture>
</a>

