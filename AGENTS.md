## Development

- Build logictool with `betterC` to keep the binary small.
- Implement application logic directly in D. Do not add library dependencies, vendor library code, or use Phobos or Druntime. Use native OS APIs for system services.
- Use descriptive names and focused functions to keep code readable.
- Never add comments to code files.
- Build from the repository root with `build.bat <target>`. Keep intermediate files under project-root `temp/` and release files under `dist/<target>/`.

## Logic index

- Reuse the Git worktree containing the project. If the project is outside any worktree, initialize Git at the project root with `git init`. Never stage or commit files as part of index maintenance.
- Treat a `deprecated` search warning as a mandatory pause. Read the changed source, rewrite every affected block description and script list, remove obsolete blocks, review the inspected versions, then repeat the original search. Resume the task only after the warning clears. If refresh fails, report the blocker.
- Before finishing every prompt, automatically run `logictool changes`, update affected blocks, review processed files, and checkpoint when no files remain pending. Skip writes if nothing changed. Coordinate one final update after subagent edits.
- Use `rename` for a change of identity or scope. For a split, move the original behavior to its verified scope and upsert distinct new behaviors. Keep shared behavior separate.
- If the CLI is missing or cannot update the index, report the pending sync. Never mark unreviewed files complete.

## Language

- Write all UI text in English.

## Requests

- Handle requests directly unless delegating feedback.
- When delegating feedback, use the existing context and send each task directly to the responsible subagent without re-exploring the project.
- Assign independent tasks in parallel to up to four subagents, avoid overlapping edits, and end the parent turn immediately after dispatch.
