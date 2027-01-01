# LogicTool

LogicTool gives coding agents a local map of a project's behavior. Each entry links a behavior to its source files and can hold memories about what that behavior must preserve. The map lives in `.logictool/index.bin`.

## How it works

During setup, the agent reads the project and records behavior blocks with their source paths. On later requests, it searches those blocks to find the relevant files, then opens the current source to verify what the code does. It can start from the recorded paths without scanning folders again.

A block can also remember a rule such as "If spawning fails, keep the item in the inventory." Before changing related code, the agent reads that memory; after the change, it checks the rule and updates the block. When a referenced file changes, LogicTool marks its block for review.

## Benefits

- Locate the source files associated with a behavior from a feature question.
- Read a source excerpt through its block ID.
- Carry behavior rules across prompts, including rules outside the current request's scope.
- See when source changes make a saved description need review.

## Install

On Windows, run this in PowerShell:

```powershell
powershell -ExecutionPolicy Bypass -Command "irm https://raw.githubusercontent.com/sandichhuu/logic-tool/release/scripts/install.ps1 | iex"
```

This installs `logictool.exe` in `%USERPROFILE%\UserData\.uwu\logictool` and adds that directory to your User PATH. Open a new terminal, then ask your coding agent to `init logictool` in the project.

To update the binary and the project's skills and `AGENTS.md`, run `logictool update` from the project root.

## Demo

In your coding agent, try:

```text
You: init logictool
Agent: Reads the project, creates the behavior map, and installs project skills.

You: Why does an item disappear when I drop it on the map?
Agent: Looks up the world-drop block, gets its source paths from the index,
       and opens the relevant code without scanning project folders again.

You: Fix the drop failure and remember that a failed spawn must keep the item.
Agent: Applies the fix, saves that behavior memory, and refreshes the map.

You: Add an animation when an item lands on the map.
Agent: Reads the saved memory before editing the same drop logic, adds the animation,
       and checks that a failed spawn still keeps the item in the inventory.
```

You can inspect the map directly with `logictool search "inventory map" --select id,scripts` and `logictool show <block-id>`. To read source through a block, add `--start-line <line>` and, for blocks with multiple scripts, `--script <path>`.

