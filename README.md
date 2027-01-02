# 🧭 LogicTool

**Give your coding agent a map of what your project does.** LogicTool links behaviors to their source files, remembers rules that future changes must preserve, and flags map entries when the code changes.

## 🚀 Get started

**1. Install on Windows.** Run this in PowerShell:

```powershell
powershell -ExecutionPolicy Bypass -Command "irm https://raw.githubusercontent.com/sandichhuu/logic-tool/release/scripts/install.ps1 | iex"
```

The installer adds `logictool.exe` to your User PATH. Open a new terminal after installation.

**2. Initialize your project.** In the project root, tell your coding agent:

```text
init logictool
```

The agent reads your project, creates the behavior map, and installs project skills. The map lives in `.logictool/index.bin`.

**3. Ask about a behavior.** For example:

```text
Why does an item disappear when I drop it on the map?
```

The agent can search the map for the relevant behavior, then inspect its current source files.

## ✨ Why use it?

| When you need to… | LogicTool helps your agent… |
| --- | --- |
| 🔎 Find a feature | Locate the source files associated with its behavior. |
| 📖 Understand the code | Open source through a behavior block, down to a line range. |
| 🧠 Keep a rule | Recall and check an important constraint during later edits. |
| 🔄 Trust the map | Identify entries that need review after source files change. |

For example, a block can remember **“If spawning fails, keep the item in the inventory.”** When a later request changes the drop behavior, the agent can check that rule before and after the edit.

## 🛠️ Use the CLI

Run these commands from the project root:

```powershell
logictool search "inventory map" --select id,scripts
logictool show <block-id>
logictool show <block-id> --start-line <line> --line-count <count>
logictool changes
```

Use `--script <path>` with `show` when a block references multiple source files. Run `logictool help` to see all commands.

## 🔄 Update

Run this from the project root to update the binary and refresh the project's skills and `AGENTS.md`:

```powershell
logictool update
```

On Windows, the binary is installed under `%USERPROFILE%\UserData\.uwu\logictool`.

## ⭐ Star History

<a href="https://www.star-history.com/?repos=sandichhuu%2Flogic-tool&type=date&legend=top-left">
 <picture>
   <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/chart?repos=sandichhuu/logic-tool&type=date&theme=dark&legend=top-left" />
   <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/chart?repos=sandichhuu/logic-tool&type=date&legend=top-left" />
   <img alt="Star History Chart" src="https://api.star-history.com/chart?repos=sandichhuu/logic-tool&type=date&legend=top-left" />
 </picture>
</a>
