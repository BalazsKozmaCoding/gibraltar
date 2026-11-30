// gibraltar-managed: written by `gibraltar guard install opencode`; replaced by the next install,
// removed by `gibraltar guard uninstall opencode`.
//
// gibraltar guard for OpenCode (V2 plugin API), installed per project as
// <project>/.opencode/plugins/gibraltar.js. Before each tool call it hands the call to gibraltar's guard
// (claude/guard.py, in the shape Claude Code hooks use) and blocks the call when the guard denies it, so the
// rules about what is a system change are the same code for every coding agent.
// The guard is found through the `gibraltar` (or `sysaudit`) command on PATH or in ~/.local/bin, so this
// file holds no machine-specific path. SYSAUDIT_GUARD=off turns it off, like the Claude Code hook.
// Known limit: the `patch` tool is not checked (its file paths are inside the patch text).
import { spawnSync } from "node:child_process"
import { existsSync, realpathSync } from "node:fs"
import { homedir } from "node:os"
import { delimiter, dirname, join } from "node:path"

const TOOL_NAMES = { bash: "Bash", shell: "Bash", write: "Write", edit: "Edit", multiedit: "MultiEdit" }

function findGuard(env) {
  const dirs = (env.PATH || "").split(delimiter).concat(join(homedir(), ".local", "bin"))
  for (const dir of dirs) {
    for (const name of ["gibraltar", "sysaudit"]) {
      const cmd = join(dir || ".", name)
      if (!existsSync(cmd)) continue
      const guard = join(dirname(realpathSync(cmd)), "claude", "guard.py")
      if (existsSync(guard)) return guard
    }
  }
  return null
}

// OpenCode tool call -> the payload claude/guard.py reads, or null for tools the guard does not check.
function payload(tool, input, sessionID, cwd) {
  const name = TOOL_NAMES[tool]
  if (!name) return null
  const i = { ...(input || {}) }
  if (i.filePath && !i.file_path) i.file_path = i.filePath
  if (i.path && !i.file_path && name !== "Bash") i.file_path = i.path
  return { tool_name: name, tool_input: i, session_id: sessionID || "", cwd }
}

// The guard's reason when it denies the call, else null. A guard that fails to run lets the call through
// (it is a guard rail; a broken guard must not stop all work), as with the Claude Code hook.
function denial(guard, p) {
  const r = spawnSync("python3", ["-I", guard], { input: JSON.stringify(p), encoding: "utf8", timeout: 10000 })
  if (r.error || !r.stdout) return null
  try {
    const h = JSON.parse(r.stdout).hookSpecificOutput || {}
    return h.permissionDecision === "deny" ? h.permissionDecisionReason || "gibraltar guard: denied" : null
  } catch {
    return null
  }
}

export default {
  id: "gibraltar",
  async setup(ctx) {
    // OpenCode may run as one background service for many projects: the project is ctx.location.directory.
    const cwd = (ctx.location && ctx.location.directory) || process.cwd()
    let warned = false
    await ctx.tool.hook("execute.before", async (e) => {
      if (process.env.SYSAUDIT_GUARD === "off") return
      const p = payload(e.tool, e.input, e.sessionID, cwd)
      if (!p) return
      const guard = findGuard(process.env)
      if (!guard) {
        if (!warned) console.error("gibraltar: guard not found (no gibraltar command on PATH); tool calls are not checked")
        warned = true
        return
      }
      const reason = denial(guard, p)
      if (reason) throw new Error(reason)
    })
  },
  // For tests only (tests/run.sh); OpenCode uses id and setup.
  _test: { findGuard, payload, denial },
}
