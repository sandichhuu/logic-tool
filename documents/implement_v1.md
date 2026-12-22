# logictool v1 implementation plan

**Status** — Implementation and acceptance plan for v1. The first implementation targets Windows x64. The examples below define the intended behavior.

## 1. Product and boundaries

An agent should be able to answer “Where does the inventory handle dropping an item on the map?” with one local search and a few targeted file reads. On the first prompt, the agent explores the project and saves reusable descriptions of product behavior. On later prompts, the agent and its subagents share those descriptions through `.logictool/index.bin` inside the target project.

The agent decides what the code means, chooses keywords, and updates descriptions after edits. The CLI manages files, detects changes, stores blocks, and returns ranked matches. It runs locally and requires no model service. The source code remains authoritative.

Build the executable in `logictool/` with D `betterC`. Implement the index, tokenizer, JSON codec, and command handling in this repository. Use native OS calls for memory, files, synchronization, and standard streams. Exclude external packages, vendored libraries, Phobos, and Druntime. Start with Windows x64, the current development environment. Isolate OS calls so another platform can reuse the file format and query engine.

## 2. Agent workflow

### First prompt

1. Run `logictool status --root <project> --json`. The default root is the current directory. Never silently select a parent project.
2. If the state is `missing`, run `init`. If it is `partial`, resume from the saved work list. A `ready` index has a completed baseline and can still contain stale descriptions after source edits.
3. Run `changes` to enumerate unreviewed paths. Group related files by feature. Read entry points and follow the calls that implement each behavior.
4. Write verified blocks with `upsert`. Record reviewed paths with `review`, including files that contribute no block. Only mark a path reviewed after saving all affected blocks. Replaying an interrupted batch with the same IDs is safe.
5. When `changes` returns no pending files, run `checkpoint` with the revision just observed. If anything changed during the scan, process the remaining files and retry.

### Later prompts

Before using any search result, check its warnings. A `deprecated` warning takes priority over the requested task. Follow the refresh procedure in section 7 before delegating or editing based on the result.

Extract concrete terms from the prompt. Search first, then use `show` on promising hits. Pass the project root, revision, block IDs, and task to subagents. A subagent can use `related` to find other behavior sharing a script. Verify the relevant code before editing.

If a search misses, try a shorter query or an alias. If the index is incomplete or the feature is new, explore the relevant files and save the missing knowledge. A single prompt need not wait for an unrelated full rescan.

### Automatic update after every prompt

The agent runs this procedure automatically after completing each prompt, before the final response. The agent owns the trigger because a standalone CLI cannot observe prompt completion. When work is delegated, the coordinator performs one sync after edits settle. If the parent has already returned, the final worker must own the sync.

1. Check `status`, initialize a missing index, and run `changes`. If already ready with no pending paths, finish without writing.
2. Follow old references and inspect new files. A script move appears as a deletion and an addition. Keep the block ID and update its paths. Use `rename` when the public name or scope changes. Remove only behavior that disappeared.
3. Save updated blocks, review the exact file versions inspected, then run `changes` again. Checkpoint only an empty pending list using the latest revision. Retry conflicts after reading the affected records again.
4. On failure or unfinished review, report pending work and resume next time. Never checkpoint unrelated files just to complete a prompt.

## 3. Block contract

A block covers a behavior that someone could ask about. Describe the trigger, outcome, and important failure case. Keep related behaviors under one feature. Avoid line numbers, complete source listings, and a separate block for every helper.

Example input for `blocks.jsonl` (illustrative project paths):

```jsonl
{"id":"inventory.grid-move","feature":"Inventory","title":"Move an item within the grid","description":"Move an item to free cells. Restore its original position when the target cells are occupied.","keywords":["drag","drop","grid","occupied"],"scripts":["src/InventoryGrid.cs","src/ItemPlacement.cs"]}
{"id":"inventory.world-drop","feature":"Inventory","title":"Drop an item on the map","description":"Spawn the item on the map before removing it from the grid. Keep it in the inventory if spawning fails.","keywords":["drag","drop","map","world","spawn"],"scripts":["src/InventoryDrag.cs","src/WorldDrop.cs"]}
```

| Field | Validation and meaning |
| --- | --- |
| `id` | Stable public key, 1–128 ASCII bytes. Begin with a lowercase letter or digit. Allow lowercase letters, digits, dots, underscores, and hyphens. |
| `feature` | Nonempty group name, up to 256 UTF-8 bytes. |
| `title` | Nonempty action phrase, up to 512 bytes. |
| `description` | Nonempty behavior summary, up to 16 KiB. |
| `keywords` | Up to 64 nonempty aliases or phrases, each at most 128 bytes. |
| `scripts` | 1–256 project-relative file paths, each at most 4096 bytes. |

Require all six fields. Reject duplicate object keys, unknown fields, invalid UTF-8, embedded NULs, and records exceeding 256 KiB encoded. Normalize path separators to `/`. Preserve spelling and match the canonical project path exactly. Reject absolute paths, drive prefixes, empty segments, `.`, `..`, and links that escape the root. Deduplicate paths and keywords. Allow multiple blocks to reference one script. A missing script in an existing record stays visible until reviewed.

## 4. CLI and local API

All commands accept `--root <path>` and `--json`. Keep output and diagnostics in English. In JSON mode, stdout contains one result or error object. Send human diagnostics to stderr. An empty search is successful.

| CLI | API method and parameters | Result fields |
| --- | --- | --- |
| `status` | `status {}` | `state, revision, blockCount, formatVersion` |
| `init` | `init {}` | Same as status. Existing indexes are preserved. |
| `changes` | `changes {limit?, cursor?, full?}` | `revision, files, nextCursor` |
| `upsert --file <path-or-dash>` | `upsert {blocks, ifRevision?, inspected?}` | `revision, inserted, updated, unchanged` |
| `review --file <path-or-dash>` | `review {files, ifRevision}` | `revision, reviewed` |
| `checkpoint --if-revision N` | `checkpoint {ifRevision}` | Same as status |
| `search <query>` | `search {query, feature?, path?, limit?, cursor?}` | `revision, hits, warnings, nextCursor` |
| `show <id>` | `show {id}` | `revision, block` |
| `related <path>` | `related {path, limit?, cursor?}` | `revision, ids, nextCursor` |
| `rename <from> <to> --if-revision N` | `rename {from, to, scope?, feature?, ifRevision}` | `revision, renamed` (count) |
| `debug [--feature <name>] [--id <id>]` | `debug {feature?, id?}` | `revision, nodeCount, edgeCount, images` |
| `remove <id>` | `remove {id, ifRevision?, inspected?}` | `revision, removed` |
| `compact` | `compact {ifRevision?}` | `revision, bytesBefore, bytesAfter` |

Map named parameters to kebab-case flags such as `--if-revision`, `--feature`, and `--full`. A dash reads JSON Lines from stdin. One write request is atomic. Limit it to 1,000 rows or 8 MiB, whichever comes first. Reject duplicate IDs in one batch. The agent splits larger imports and uses each returned revision for the next batch. Report the failing line or array index without committing a prefix.

### Example session

Run from a fresh project containing only the four example scripts. Save the two example blocks in `temp/blocks.jsonl`. After inspecting the files listed by `changes`, the agent writes each reviewed path and version as one JSON object in `temp/reviewed.jsonl`. The example revision numbers assume each write changes state.

```sh
logictool status --json
logictool init --json
logictool changes --json
logictool upsert --file temp/blocks.jsonl --if-revision 1 --json
logictool review --file temp/reviewed.jsonl --if-revision 2 --json
logictool checkpoint --if-revision 3 --json
logictool search "inventory map" --limit 5 --json
logictool show inventory.world-drop --json
logictool related src/WorldDrop.cs --json
```

```json
{"revision":4,"hits":[{"id":"inventory.world-drop","status":"verified","title":"Drop an item on the map","summary":"Spawn the item on the map before removing it from the grid. Keep it in the inventory if spawning fails.","scriptCount":2}],"warnings":[],"nextCursor":null}
```

### Rename one block or an entire namespace

Default `--scope block` matches one public ID exactly. With `--scope namespace`, match the exact ID and IDs beginning with the old name followed by a dot. Preserve the suffix. Renaming `inventory` must leave `inventory_backup` and `inventory_of_npc` untouched. Optional `--feature` replaces the display group on matched blocks. Leave descriptions, scripts, and keywords intact until the agent reviews them.

```sh
logictool rename inventory inventory_of_user --scope namespace --feature "User inventory" --if-revision 4
logictool rename inventory_of_user.grid-move inventory_of_user.move --if-revision 5
logictool upsert --file temp/npc-blocks.jsonl --if-revision 6
```

The equivalent API request for the first command is

```json
{"id":7,"method":"rename","params":{"from":"inventory","to":"inventory_of_user","scope":"namespace","feature":"User inventory","ifRevision":4}}
```

Use this migration only if all former inventory behavior belongs to the user. If grid placement is shared, leave it under `inventory.grid-move`, rename only user-specific blocks, and create new IDs such as `inventory_of_npc.trade` for verified NPC behavior. A rename never clones logic.

Under the writer lock, verify the revision and enumerate the sorted public ID range. Validate every target before publishing. Reject an empty match, identical names, invalid resulting IDs, or an occupied destination. Preserve numeric IDs. Hide old public keys, write new keys and complete postings, and publish one revision in state `partial`. For large ranges, stage sorted runs under `temp/` and publish all segments in one manifest. Readers see either the old or new namespace. Refresh cached IDs and cursors after success.

### Debug graph screenshot

```sh
logictool debug
logictool debug --feature "User inventory" --json
logictool debug --id inventory_of_user.move
```

Pin one index revision and render a PNG directly to `temp/debug/<revision>-<run>/graph.png`. Return project-relative image paths. The command works without a desktop or an external renderer. A missing index is an error. An empty selection produces a labeled empty image.

1. Select all blocks by default. A feature filter limits the graph to one group. An ID filter selects one block and its direct neighbors sharing a script. Combine filters by intersection.
2. Group blocks by feature and sort by public ID. Draw each block as a node containing its ID, title, full wrapped description, and every script path. Draw shared script nodes with labeled links to their owners. Links indicate shared files, never inferred call direction.
3. Measure text before placement. Use columns for features and route links through gutters. Include a legend, revision, and page number. Split oversized graphs into numbered PNGs up to 4096 × 4096 pixels each. Repeat IDs on continuation cards and label cross-page references. Never truncate descriptions or omit paths.
4. Implement the raster buffer and PNG writer in D. Use native text rendering where available and a project-owned bitmap font fallback for headless targets. Encode PNG scanlines with stored DEFLATE blocks, Adler-32, and chunk CRC32. Process one page at a time. Publish completed images only after successful writes. Keep debug read-only with respect to the index.

### Persistent process

Run `logictool serve --stdio --root <project>` for repeated calls. Use one UTF-8 JSON object per line. Process requests in order, flush each response, and exit cleanly at EOF. The root is fixed for the process. Refresh the committed revision between requests. A malformed line produces one error and the next line remains usable.

```jsonl
{"id":1,"method":"search","params":{"query":"inventory map","limit":5}}
{"id":2,"method":"related","params":{"path":"src/WorldDrop.cs"}}
{"id":3,"method":"remove","params":{"id":"inventory.grid-move","ifRevision":2}}
```

Each response echoes the request ID. Use `null` when parsing fails before the ID is known. The second and third requests above produce these responses at revision 4.

```jsonl
{"id":2,"result":{"revision":4,"ids":["inventory.world-drop"],"nextCursor":null}}
{"id":3,"error":{"code":"REVISION_CONFLICT","message":"Expected revision 2, found 4."}}
```

| CLI exit | Error codes | Agent action |
| --- | --- | --- |
| 0 | Success, including missing status and empty results | Read the result. |
| 2 | `INVALID_INPUT`, `BATCH_TOO_LARGE` | Correct the indicated field or split the batch. |
| 3 | `INDEX_MISSING`, `BLOCK_MISSING` | Initialize or search again. |
| 4 | `BUSY`, `REVISION_CONFLICT`, `STALE_CURSOR`, `FILES_CHANGED`, `ID_CONFLICT` | Retry a busy lock with backoff. Refresh stale data or choose an unused destination ID. |
| 5 | `IO_ERROR`, `CORRUPT_INDEX`, `UNSUPPORTED_FORMAT` | Preserve the file and report the failing operation. Never silently reinitialize it. |
| 6 | `GIT_UNAVAILABLE`, `GIT_ERROR` | Report the Git failure. Do not certify freshness or advance the baseline. |

## 5. Local storage

Keep one persistent data file at `.logictool/index.bin`. Put every intermediate file under the target project's `temp/`, including agent batches, review lists, staging files, sort runs, and build scratch files. Use `temp/logictool/index.lock` as a stable writer lock and `temp/logictool/<run>/` for private staging. Create directories on demand. Clean up only the current operation's scratch files. Preserve debug images for inspection. Require staging and index paths on the same volume for atomic replacement.

### Binary layout

Use unsigned little-endian integers, byte offsets from the start of the file, and UTF-8 strings prefixed with a `u32` byte length. Arrays start with a `u32` count. Serialize fields explicitly to avoid compiler padding. Check every offset, count, and length against the committed size before allocating or reading.

| Region | Contents |
| --- | --- |
| Bytes 0–4095 and 4096–8191 | Two alternating commit slots. The newest valid generation selects the current manifest. |
| Byte 8192 onward | Immutable data segments and manifests appended by successive writes. |
| Manifest | State, next numeric ID, live block count, and an ordered list of active segment descriptors, oldest first. |
| Segment | Directory of tables followed by record bytes, ID lookups, term and path dictionaries, postings, and file review entries. |

Each slot begins with the following fields in order. Zero-fill the rest of the slot.

| Offset | Type | Field |
| --- | --- | --- |
| 0 | 8 bytes | ASCII `LTOOL001` |
| 8 | u32 | Format version, initially 1 |
| 12 | u32 | Slot CRC32 over the 4096 bytes with this field zeroed |
| 16 | u64 | Physical generation, incremented on every publication |
| 24 | u64 | Logical revision, incremented only on visible data or state changes |
| 32 | u64 | Committed file length |
| 40 | u64 | Manifest offset |
| 48 | u64 | Manifest length |
| 56 | u32 | Manifest CRC32 |

Use CRC32 for accidental damage detection. Validate slot and manifest on open. Validate table pages as read so startup does not scan the whole index. A valid newer format must return `UNSUPPORTED_FORMAT`. If neither slot is usable, return `CORRUPT_INDEX`.

### Segment tables

- Assign a monotonically increasing `u64` to each new block. Preserve it across updates. Store public ID → numeric ID and numeric ID → record offset, length, and deletion flag in sorted tables. A deletion adds a marker that hides older records.
- Store full block fields in the order defined in section 3. Keep a short title and the first 240 UTF-8 bytes of the description, cut at a character boundary, in a summary table alongside the public ID and script count.
- Store sorted term, feature, and path dictionaries. Each entry contains the key, posting count, and posting offset. Use arrays of offsets to binary-search variable-length keys.
- A term posting contains a numeric ID and a field mask. Assign bits 0–4 to ID, title, keyword, feature, and description respectively. Sort postings by numeric ID and combine repeated terms within a block. Feature and path postings only need IDs.
- A replacement writes a complete new set of postings. For each candidate, consult the newest segment containing its numeric ID. Ignore every posting from older versions, even if the new block no longer contains the term. Apply this rule to path queries too.
- Keep file entries sorted by relative path. Each entry records size, modification time, content fingerprint, and review status. Store a reviewed deletion explicitly until checkpoint.

## 6. Search algorithm

Use the same tokenizer at ingestion and query time. Split ASCII punctuation and whitespace, fold ASCII capitals to lowercase, and keep digits. Preserve non-ASCII UTF-8 sequences and accents. V1 has no stemming or general Unicode case folding. Agents can add aliases in the language of likely prompts. Keep the original public ID for direct lookup before splitting it.

1. Reject empty queries, more than 32 distinct terms, or more than 4096 query bytes. Deduplicate terms. Check the full query against the public ID table.
2. For each active segment, locate the requested terms and exact feature or path filters. Skip segments missing any required list. Start with the shortest list and advance the others to each candidate ID. Use binary search to skip long gaps.
3. Discard deleted and superseded candidates. A direct ID match still respects filters. Deduplicate it against ordinary results.
4. For each term, take the highest matching weight from the table below. Sum the weights. Sort exact ID matches first, then descending score, then ascending public ID in byte order.
5. Keep only the best `limit + 1` candidates in a bounded heap. Read summaries for the returned page. Load complete descriptions and script lists only for `show`.

| Field | Weight per term |
| --- | ---: |
| ID component | 10 |
| Title | 8 |
| Keyword | 6 |
| Feature | 4 |
| Description | 1 |

For `inventory map`, the world-drop block scores 18 because `inventory` appears in its ID and `map` appears in its title. The grid-move block lacks `map` and is excluded.

Default to 10 hits for search and 100 entries for related paths or changes. Accept limits from 1 to 500. Encode a cursor as hex over a versioned binary tuple containing the method, revision, normalized parameters, and last ordering key. Search uses the full ranking tuple. Related results use public ID and changes use path. Resume strictly after the last key. Reject malformed cursors and restart pagination when revision or parameters change. Finish reading a page sequence before writing, or restart from the first pending page after each write.

Rank from the index first. Check freshness only for the returned page using the paths stored alongside the summaries. Batch Git checks across unique paths. Measure this overhead separately from ranking. A common term can still require scanning its entire posting list.

## 7. Changes and recovery

### Git initialization and change detection

Use the installed Git executable through native process APIs with separate arguments. No Git library is required. Keep `status` read-only. During `init`, including repeat initialization, run `git -C <root> rev-parse --show-toplevel`. Reuse the enclosing worktree, including linked worktrees, and scope all queries to the project subtree. Only run `git -C <root> init` when no repository exists. If Git is missing, the repository is inaccessible, unsafe, bare, or damaged, report an error instead. Never stage, commit, reset, or stash user changes.

1. Save the checkpoint HEAD object ID or an unborn marker, reviewed file versions, and paths that differed from HEAD when reviewed. A new repository works before its first commit.
2. For initial discovery or `--full`, use `git ls-files --cached --others --exclude-standard -z` and include previously known paths to detect deletions. Exclude generated directories as described below.
3. For incremental discovery, combine `git status --porcelain=v1 -z --untracked-files=all` with `git diff --name-only --no-renames -z <checkpoint> HEAD` when HEAD moved. Include both sides of renames, previously dirty paths, and pending review entries. Parse NUL-delimited paths relative to the correct repository or project root. Fall back to full discovery if the baseline commit is unavailable or HEAD switches to or from unborn.
4. Compare current working file content with its last reviewed version. This catches a revert to clean HEAD and avoids repeating warnings for reviewed, uncommitted edits. Use a full comparison for conflicted paths after resolution. Until resolved, retain the warning and reject review. Recheck HEAD before checkpoint and retry if it moved.

### Mandatory refresh on search

For each returned block, query Git for its referenced paths and compare their current versions to the reviewed versions, including files that have become clean since review. Verify content for returned paths even if Git reports no changes. A missing baseline, modified or deleted file, or unresolved conflict marks the hit `deprecated`. Otherwise return `verified`. Apply the same check to `show`. This status is computed at read time and does not advance the index revision.

In text mode print `WARNING: deprecated` with the affected IDs and paths. In JSON and stdio mode return a successful result with a machine-readable warning. Suppress outdated summaries on deprecated search hits.

```json
{"revision":4,"hits":[{"id":"inventory.world-drop","status":"deprecated","changedPaths":["src/WorldDrop.cs"]}],"warnings":[{"code":"deprecated","blockIds":["inventory.world-drop"]}],"nextCursor":null}
```

1. Pause the current task. Use `changes` and the reverse path index to include every block sharing the affected files, even outside the result page.
2. Read the current source and rewrite descriptions, keywords, and paths to match it. Upsert the reviewed blocks or remove vanished behavior. The agent performs the rewrite. The CLI never invents descriptions from a diff.
3. For refresh writes, pass `--inspected temp/inspected.jsonl` or the API `inspected` array with the path and version pairs from `changes`, plus `--if-revision`. Capture affected IDs before changing references. Record a refresh receipt for each successful upsert or removal against the inspected path versions, including identical descriptions confirmed by review. Reject `review` if any affected ID lacks a receipt or a file changed again. Persist pending receipts across interruptions. New files with no previous references need no receipts.
4. Review the paths, checkpoint if no work remains, and rerun the original query from the first page. Resume only when no warning remains. If Git fails or conflicts persist, report the blocker. Use this same refresh procedure for changes discovered at prompt completion.

### File review

Filter Git candidates to regular files under the root and previously reviewed deletions. Skip `.git/`, `.logictool/`, `.dub/`, root `temp/`, root `dist/`, and symbolic links or junctions. Report unreadable paths and prevent checkpoint while enumeration is incomplete.

For a fresh scan, treat every file as added. On later scans, compare size and modification time first. Compute a streaming content fingerprint for new or changed files. Use `--full` to recompute all fingerprints when timestamps may be unreliable. V1 can use a locally implemented 64-bit FNV-1a fingerprint for change detection. Check metadata before and after reading and retry a file that changed during the read.

A `changes` entry includes `path`, `kind` (added, modified, or deleted), `version`, and `blockIds` from the reverse path index. Use an opaque version derived from the observed metadata and fingerprint, or `deleted` for a missing file. Send only `path` and `version` to `review`. Recheck the version before accepting it. A changed file remains pending. A deletion cannot be reviewed while live blocks still reference the path.

Compare the tree to the latest reviewed versions, including work since the previous checkpoint. A checkpoint publishes the reviewed baseline and clears pending review markers. A file edited after inspection is detected on the next scan. The index revision protects index writes only. It cannot freeze the source tree.

### Commit protocol

1. Validate the request. Acquire an exclusive OS lock on the stable lock file. Reopen the current index and check `ifRevision` under the lock.
2. Build sorted tables for the batch. Append the new segment and manifest after the last committed byte. Flush them before touching a commit slot.
3. Write the older slot with the next generation and checksums. Flush it, release the lock, and return the committed revision. A no-op preserves the revision.
4. Readers pin a file handle and a valid manifest for one request. A torn slot leaves the prior slot available. Bytes beyond the committed length are ignored and can be reused by the next writer.

Initialize through a temporary file with revision 1 and state `partial`. An upsert, removal, or review that changes data sets the state to `partial`. A successful checkpoint changes it to `ready`. A read-only `changes` call can report pending edits while the last committed state is still `ready`.

### Compaction

Start with a maintenance threshold of 32 active segments. Merge similarly sized segments in batches during large imports to avoid repeatedly rewriting the full index. For explicit `compact`, hold the writer lock, stream the newest live records into a temporary file, rebuild tables with bounded sorted runs, validate and flush the result, then atomically replace the original. Preserve logical revision and advance physical generation. Open Windows reader handles with delete sharing so existing readers can finish. On failure, retain the original file and return an error. A persistent server reopens the current path between requests to detect replacement.

## 8. Implementation sequence

Place modules under `logictool/source/`. Keep `app.d` as the entry point. Use descriptive names, focused functions, and no source comments. Give each request its own bounded scratch allocator. Release it after the response. Keep file handles and reusable read buffers under explicit ownership.

| Phase | Modules | Deliverable and completion criterion |
| --- | --- | --- |
| 1. Platform | `app.d`, `platform/windows.d`, `memory.d` | Replace the starter's C `puts` call with native output. Implement argument decoding, standard streams, file reads, flush, locking, replacement, and allocation. Confirm the executable builds with `-betterC` and inspect its imports. |
| 2. Contracts | `cli.d`, `json.d`, `block.d` | Parse flags and bounded JSON Lines. Validate paths, UTF-8, escapes, and record limits. Return structured errors with row numbers. |
| 3. Persistence | `storage/format.d`, `storage/commit.d`, `storage/records.d` | Implement init, status, upsert, show, and remove. Reopening after interruption must expose a complete committed revision. |
| 4. Retrieval | `index/tokenize.d`, `index/postings.d`, `index/search.d` | Build term and path tables, rank matches, and paginate. Confirm replacements remove obsolete keywords and paths from results. |
| 5. Review | `git.d`, `scan.d`, `review.d` | Implement repository discovery, changes, deprecated warnings, review, and checkpoint. Resume incomplete reviews. |
| 6. Agent API | `commands.d`, `server.d` | Dispatch CLI and stdio requests through the same handlers. Return equivalent results and refresh revisions across processes. |
| 7. Scale | `storage/compact.d`, `bench/` outside the source directory | Merge segments, exercise concurrent readers, and measure performance on large datasets. |

Include atomic rename in phase 3, automatic prompt completion updates in phase 5, and graph layout and PNG export in phase 6. Run `build.bat` from the repository root. The script invokes the compiler directly with `-betterC`, stages files under `temp/build/<target>/`, and publishes the executable under `dist/<target>/`. See the README for toolchains. Keep benchmark tooling separate from the shipped binary.

## 9. Acceptance plan

| Scenario | Expected outcome |
| --- | --- |
| Empty project | Status reports missing without creating files. Repeated init preserves data. An empty scan can checkpoint. |
| Git discovery | Initialize a new worktree once. Reuse a parent repository. Missing Git or denied access never causes a nested repository. |
| Stale search | An edit flags every affected hit before prompt completion. A partial rewrite cannot clear a shared file. Reviewed dirty files stay verified until edited again. |
| History changes | Detect committed changes, a branch switch, a revert, and the first commit after an unborn baseline. |
| Inventory example | Searching for `inventory map` returns only the world-drop block. Searching for `drag` returns both blocks. |
| Script moved | After upsert, the old path returns no IDs and the new path returns the stable ID. |
| Namespace rename | Numeric IDs survive, old names disappear, and unrelated prefixes are unchanged. A collision aborts the entire operation. |
| Prompt completion | A changed script triggers review automatically. An unchanged ready project keeps its revision. Generated files never trigger another review. |
| Debug graph | The PNG shows full descriptions, paths, and shared script links. Large selections span readable pages and leave the revision unchanged. |
| Interrupted review | Previously reviewed paths stay complete. A file changed between discovery and review is rejected. |
| Rejected batch | A bad final row leaves the revision, block count, and postings unchanged. |
| Competing writers | Only one writer using the same expected revision can commit a change. |
| Interrupted publication | A crash before slot publication leaves the previous revision readable. Corrupt lengths never trigger unchecked reads. |
| Pagination | Equal scores have deterministic ordering. All pages together contain each match once. A changed revision invalidates the cursor. |
| Compaction | Search, show, and related return equivalent logical results before and after replacement. An active reader can finish. |
| API recovery | Invalid input produces one error. A subsequent valid request succeeds in the same process. |

### Performance measurements

Generate reproducible datasets of 10,000, 100,000, and 1,000,000 blocks. Include common terms, rare terms, shared scripts, updates, and deletions. Compare search results with an exhaustive reference scan on a sample of queries before evaluating speed.

Measure exact ID lookup, reverse path lookup, a rare term, a common term, a mixed two-term query, and a miss. Record CLI startup separately from persistent API latency. Report cold and warm p50 and p95 latency, peak memory, blocks indexed per second, index bytes per live block, and compaction time. Record hardware, compiler flags, corpus seed, and cache conditions with each run.

The first performance checks are structural. An exact lookup should read only lookup tables and the selected record. A search should load at most one page of summaries and no full records. Increasing the corpus size must not require loading every block into memory. Set numeric latency targets after collecting the first baseline.
