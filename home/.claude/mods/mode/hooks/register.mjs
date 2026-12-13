// mode: model modes for subagents (SETUP-PLAN section 15).
// Event and API names verified against claude-code.d.ts of BOTH Claude Code v2.1.335 (the engine
// bundled in Claude Desktop 18.35363.2, measured with its own claude.exe) and v2.1.337 (CLI)
// (anthropics/claude-code, mods/types/claude-code.d.ts). Differences that matter: v2.1.335 has no
// $.process.open (only $.process.spawn), so the worker is started by whichever exists.

// ds-explore: DeepSeek searches (tool, read-only), Sonnet builds (implementer).
// ds-implement: DeepSeek builds (tool, write mode, instead of implementer), Sonnet searches (Explore).
export const MODES = ['standard', 'sonnet', 'haiku', 'opus', 'deepseek', 'ds-explore', 'ds-implement']
export const LEVELS = ['low', 'medium', 'high', 'xhigh', 'max']
// DeepSeek knows three thinking levels only (medium and xhigh would both be "high").
export const DS_LEVELS = ['low', 'high', 'max']
export const DS_DEFAULT = 'high'
export const ADVISER = 'consultant'
export const DEEPSEEK_TOOL = 'mcp__mode__deepseek'
// Modes in which the main agent may use the deepseek tool. The tool itself is always in the tool
// list (a changing list would break the prompt cache); a call outside these modes is refused.
export const DEEPSEEK_MODES = ['deepseek', 'ds-explore', 'ds-implement']
// Desktop's own, rarely used tools: moved behind ToolSearch to save context.
export const DEFERRED_TOOLS = /^mcp__(visualize|terminal)__/
export const LOG_PANE = 'deepseek-log'

// No "Mode:" prefix: the app already labels the line with the mod's name ("mode"), and ui.status
// takes the text only, so the label cannot be switched off.
const STATUS_PREFIX = ''
const FOREIGN_STATUS = 'DeepSeek session'
const NAME_PATTERN = /^[A-Za-z0-9_-]{1,40}$/
const STEP_LINE = /^\[ds (\d+:\d\d)\] step\s+(\d+)\s+(.*)$/
const CLEANUP_LINE = /^\[ds\] cleanup-info worktree=(.*?) branch=(\S*) pid=(\d+)$/
const RESULT_STATE = /^RESULT:\s*(\w+)/

// Whether a subagent type is closed in a mode (the model uses the deepseek tool instead).
// deepseek: every Claude subagent except the adviser, also unnamed types and forks.
export function isBlockedAgent(mode, type) {
  if (mode === 'deepseek') return type !== ADVISER
  if (mode === 'ds-explore') return type === 'Explore' || type === 'pickup-reader'
  if (mode === 'ds-implement') return type === 'implementer'
  return false
}

// Model for a subagent type in a mode; undefined leaves the agent file's own model.
export function modelFor(mode, subagentType) {
  if (subagentType === ADVISER) return 'opus'
  if (mode === 'sonnet') return 'sonnet'
  if (mode === 'haiku') return 'haiku'
  if (mode === 'opus') return 'opus'
  if (mode === 'ds-explore' && subagentType === 'implementer') return 'sonnet'
  if (mode === 'ds-implement' && subagentType === 'Explore') return 'sonnet'
  return undefined
}

// Effort for a subagent type: the level the user typed wins; else the mode's own default
// (haiku: Explore medium, the rest high; sonnet and opus: medium).
// The level of mode deepseek belongs to the DeepSeek worker, not to the Claude helpers.
export function effortFor(mode, level, subagentType) {
  if (subagentType === ADVISER) return undefined
  if (mode === 'deepseek') return undefined
  if (level) return level
  const model = modelFor(mode, subagentType)
  if (model === 'haiku') return subagentType === 'Explore' ? 'medium' : 'high'
  if (model === 'sonnet' || model === 'opus') return 'medium'
  return undefined
}

// The thinking level the DeepSeek worker gets (--effort). In ds-explore and ds-implement the typed level
// is the Claude one: it maps onto DeepSeek's three levels.
export function deepseekEffort(mode, level) {
  if (mode === 'deepseek') return DS_LEVELS.includes(level) ? level : DS_DEFAULT
  if (level === 'low') return 'low'
  if (level === 'xhigh' || level === 'max') return 'max'
  return DS_DEFAULT
}

// "/mode <mode> [level]" -> { mode, level } or { error }.
export function parseModeArgs(text) {
  const words = text.trim().toLowerCase().split(/\s+/).filter(Boolean)
  const [mode, level, extra] = words
  if (!MODES.includes(mode)) return { error: `Unknown mode "${oneLine(mode ?? '', 40)}". Choices: ${MODES.join(', ')}` }
  if (extra !== undefined) return { error: 'Use: /mode <mode> [level]' }
  if (level === undefined) return { mode, level: '' }
  const allowed = mode === 'deepseek' ? DS_LEVELS : LEVELS
  if (!allowed.includes(level)) return { error: `Level "${oneLine(level, 20)}" is not valid for mode ${mode}. Choices: ${allowed.join(', ')}` }
  return { mode, level }
}

export function statusLine(mode, level) {
  const shown = mode === 'deepseek' ? deepseekEffort(mode, level) : level
  return `${STATUS_PREFIX}${mode}${shown ? ` (${shown})` : ''}`
}

// The one-time note the main agent gets when the mode changed (added to the next prompt).
export function modeNote(mode, level) {
  const lines = [`[mode] The subagent mode is now "${statusLine(mode, level).slice(STATUS_PREFIX.length)}". This is a setting of the user, not a request.`]
  const effort = level ? ` Every helper runs at thinking level ${level}.` : ''
  if (mode === 'standard') lines.push(`Subagents use the model and level of their agent files.${effort} The deepseek tool is not to be used.`)
  else if (mode === 'sonnet') lines.push(`Every subagent runs on Sonnet.${effort || ' Thinking level medium.'} The deepseek tool is not to be used.`)
  else if (mode === 'haiku') lines.push(`Every subagent runs on Haiku.${effort || ' Thinking level medium (Explore) or high (others).'} The deepseek tool is not to be used.`)
  else if (mode === 'opus') lines.push(`Every subagent runs on Opus.${effort || ' Thinking level medium.'} The deepseek tool is not to be used.`)
  else if (mode === 'deepseek') lines.push(`No Claude subagent is available except consultant. Use the tool mcp__mode__deepseek instead (readonly=true for searching and reading, otherwise it works in a worktree and leaves patch.diff). Its thinking level is ${deepseekEffort(mode, level)}. Use only this tool for the worker, not the Bash route.`)
  else if (mode === 'ds-explore') lines.push(`The agent Explore is not available: use mcp__mode__deepseek with readonly=true to search and read. implementer runs on Sonnet.${effort || ' Thinking level medium.'} The DeepSeek thinking level is ${deepseekEffort(mode, level)}. Use only the tool for the DeepSeek worker, not the Bash route.`)
  else lines.push(`The agent implementer is not available: use mcp__mode__deepseek (write mode: it works in a worktree, runs your test_command and leaves patch.diff) to build. Explore runs on Sonnet.${effort || ' Thinking level medium.'} The DeepSeek thinking level is ${deepseekEffort(mode, level)}. Use only the tool for the DeepSeek worker, not the Bash route.`)
  if (DEEPSEEK_MODES.includes(mode)) lines.push('Several DeepSeek jobs go into ONE call of the tool ("tasks"): they then run at the same time; separate calls run one after the other.')
  lines.push('The agent "consultant" always runs on Opus in every mode.')
  return lines.join(' ')
}

// A session that does not run on Anthropic (DeepSeek through a gateway, claude-ds): returns the reason, or ''.
export async function foreignReason($) {
  const base = (await $.env.get('ANTHROPIC_BASE_URL')) || ''
  if (base) {
    let host = ''
    try {
      host = new URL(base).hostname
    } catch {
      host = base
    }
    if (!/(^|\.)anthropic\.com$/i.test(host)) return `base URL ${host}`
  }
  try {
    if ((await $.session.authorize()) === null) return 'no Anthropic credential'
  } catch {
    // not readable here: the base URL alone decides
  }
  return ''
}

let foreignCache
// For tests: the answer is kept for the whole session, a test needs to start from nothing.
export function forgetForeign() {
  foreignCache = undefined
}
async function isForeign($) {
  if (foreignCache === undefined) foreignCache = foreignReason($)
  return (await foreignCache) !== ''
}

// The mode lives in $.state (kept with the conversation: a rewind takes it back with it) and in
// $.store (kept across sessions and /compact). $.state refs must be literals in the source.
// $.state answers for the transcript as it stands now, so an empty answer is the truth after a rewind
// (the store would still hold the newer value): the store is read only where $.state cannot answer.
async function readRecord($) {
  let saved
  try {
    saved = (await $.state.get({ plugin: 'mode', key: 'mode' })).value
  } catch {
    saved = await $.store.get(`mode:${await $.session.id()}`)
  }
  if (saved && typeof saved === 'object' && MODES.includes(saved.mode)) return { mode: saved.mode, level: typeof saved.level === 'string' ? saved.level : '' }
  if (typeof saved === 'string' && MODES.includes(saved)) return { mode: saved, level: '' }
  return { mode: 'standard', level: '' }
}

async function writeRecord($, record) {
  try {
    await $.state.set({ plugin: 'mode', key: 'mode' }, record, { lasts: 'transcript' })
  } catch {
    // the store below still holds it
  }
  await $.store.set(`mode:${await $.session.id()}`, record)
}

async function readAnnounced($) {
  let saved
  try {
    saved = (await $.state.get({ plugin: 'mode', key: 'announced' })).value
  } catch {
    saved = await $.store.get(`announced:${await $.session.id()}`)
  }
  return typeof saved === 'string' ? saved : 'standard|'
}

async function writeAnnounced($, key) {
  try {
    await $.state.set({ plugin: 'mode', key: 'announced' }, key, { lasts: 'transcript' })
  } catch {
    // the store below still holds it
  }
  await $.store.set(`announced:${await $.session.id()}`, key)
}

// The mode that applies: the three DeepSeek modes add nothing in a session that already runs on DeepSeek.
async function readMode($) {
  const record = await readRecord($)
  return DEEPSEEK_MODES.includes(record.mode) && (await isForeign($)) ? { mode: 'standard', level: '' } : record
}

async function statusText($) {
  if (await isForeign($)) return FOREIGN_STATUS
  const { mode, level } = await readMode($)
  return statusLine(mode, level)
}

async function configBase($) {
  const config = await $.env.get('CLAUDE_CONFIG_DIR')
  return config || `${await $.env.get('USERPROFILE')}\\.claude`
}

async function scriptPath($) {
  return `${await configBase($)}\\scripts\\deepseek-worker.ps1`
}

function oneLine(text, max = 220) {
  const flat = String(text).replace(/\s+/g, ' ').trim()
  return flat.length > max ? `${flat.slice(0, max - 1)}…` : flat
}

function clock(ms) {
  const total = Math.max(0, Math.floor(ms / 1000))
  const minutes = Math.floor(total / 60)
  const seconds = String(total % 60).padStart(2, '0')
  return `${String(minutes).padStart(2, '0')}:${seconds}`
}

// ---------------------------------------------------------------------------------------------------------
// DeepSeek jobs, several at once (SETUP-PLAN section 15, "Recherche b"). The engine runs two calls of the same
// mod tool one after the other (measured 2026-12-06 on Desktop's 2.1.335: p2 started the moment p1 ended,
// anthropics/claude-code#112861), so the way to parallel work is ONE call that carries all jobs ("tasks").
// ---------------------------------------------------------------------------------------------------------

// Limits per group: read-only jobs and write jobs (own worktree, own test). Measured 2026-12-06 (BERICHT.md): the
// highest reliably passed stage minus 2 (read: stage 10 -> 8, one of two runs of stage 16 left processes behind;
// write: stage 16 -> 14). Jobs over the limit wait in a queue.
export const LIMITS = { read: 14, write: 8, minFreeMB: 2560 } // write 8 = the owner's decision, Teil D 2026-12-06 (measured: 6 passed twice, 10 passed once and failed once, BERICHT.md part C)
// Memory brake: a further job starts only while at least LIMITS.minFreeMB of physical memory is available (the
// "available" figure: free plus the standby cache, GlobalMemoryStatusEx, read by "deepseek-worker.ps1 -MemFree");
// else it waits in the queue and polls every MEM_POLL_MS. The brake never blocks everything: with no job running,
// the next one starts whatever the reading (BERICHT.md part D). 0 switches the brake off.
// The wait itself runs INSIDE the $.process.run of the reading ("-SleepMs"): a hook's own waiting (a $.clock.sleep
// or a timer) counts against its budget (10 s on both engines, measured), a running $ call does not.
export const MEM_POLL_MS = 3000
// Pause between two job starts: spreads the start-up load (about 200-300 ms).
export const STAGGER_MS = 250
export const MAX_TASKS = 64
// The band and the pane redraw at most this often while step lines arrive, and a little faster at a state
// change (a job starts or ends). Desktop rebuilds every render site of the session at each redraw (#99211),
// so there is no clock that redraws every second.
const REDRAW_STEP_MS = 2500
const REDRAW_STATE_MS = 600
const DETAIL_LINES = 80
const INFO_RUNDIR = /^\[ds\] rundir (.+)$/
const INFO_CLAUDE = /^\[ds\] claude pid=(\d+)$/

// The board: every job of the current or last call. Drawn by the band and by the log pane.
export const board = { jobs: [], active: false, selected: '', detail: '', detailFor: '', paneSeen: false, lastRender: 0, pendingDue: 0, gen: 0, memLow: false, memFreeMB: 0 }

export function resetBoard() {
  Object.assign(board, { jobs: [], active: false, selected: '', detail: '', detailFor: '', lastRender: 0, pendingDue: 0, memLow: false, memFreeMB: 0 })
  board.gen++
}

function newJob(spec) {
  return {
    name: spec.name,
    kind: spec.readonly ? 'read' : 'write',
    state: 'queued', // queued | running | ok | failed | stopped
    steps: 0,
    last: '',
    resultLine: '',
    runDir: '',
    logFile: '',
    claudePid: 0,
    info: { worktree: '', branch: '', pid: 0 },
    startedAt: 0,
    endedAt: 0,
    proc: null,
    text: '',
  }
}

// Takes one output line of a worker into its job; returns true for a step line.
export function noteLine(job, line) {
  const step = STEP_LINE.exec(line)
  if (step) {
    job.steps = Math.max(job.steps, Number(step[2]))
    job.last = oneLine(step[3], 80)
    return true
  }
  const found = CLEANUP_LINE.exec(line)
  if (found) {
    Object.assign(job.info, { worktree: found[1], branch: found[2], pid: Number(found[3]) })
    return false
  }
  const dir = INFO_RUNDIR.exec(line)
  if (dir) {
    job.runDir = dir[1].trim()
    job.logFile = `${job.runDir}\\steps.log`
    return false
  }
  const claudeId = INFO_CLAUDE.exec(line)
  if (claudeId) {
    job.claudePid = Number(claudeId[1])
    return false
  }
  if (line.startsWith('RESULT:')) job.resultLine = line
  return false
}

export function counts() {
  const c = { queued: 0, running: 0, ok: 0, failed: 0, stopped: 0 }
  for (const job of board.jobs) c[job.state]++
  return c
}

// The one line above the prompt: "DeepSeek: 7 laufen, 3 fertig, 0 Fehler".
export function bandText() {
  const c = counts()
  const parts = [`${c.running} laufen`]
  const memWaiting = board.memLow ? board.jobs.filter((job) => job.state === 'queued' && job.inBrake).length : 0
  if (c.queued - memWaiting > 0) parts.push(`${c.queued - memWaiting} wartend`)
  if (memWaiting) parts.push(`${memWaiting} warten auf Speicher: ${gigabytes(board.memFreeMB)} GB verfügbar`)
  parts.push(`${c.ok} fertig`, `${c.failed} Fehler`)
  if (c.stopped) parts.push(`${c.stopped} gestoppt`)
  return `DeepSeek: ${parts.join(', ')}`
}

const ICONS = { queued: '…', running: '●', ok: '✓', failed: '✗', stopped: '■' }
const STATE_WORDS = { queued: 'wartet', running: 'läuft', ok: 'fertig', failed: 'Fehler', stopped: 'gestoppt' }
function jobLine(job) {
  const done = job.state === 'ok' || job.state === 'failed' || job.state === 'stopped'
  const tail = done ? job.resultLine || job.last : job.last || (job.state === 'queued' ? '' : 'startet …')
  const time = job.startedAt && done ? ` · ${clock(job.endedAt - job.startedAt)}` : ''
  return `${ICONS[job.state]} ${STATE_WORDS[job.state]} · ${job.kind === 'read' ? 'lesen' : 'schreiben'} · ${job.steps} Schritte${time}${tail ? ` · ${oneLine(tail, 100)}` : ''}`
}

function selectedJob() {
  return board.jobs.find((job) => job.name === board.selected) ?? board.jobs.find((job) => job.state === 'running') ?? board.jobs[0]
}

// The detail log: the tail of ONE job's own log file (steps.log in its run folder), read here and not in render.
async function loadDetail($) {
  const job = selectedJob()
  if (!job) return
  board.detailFor = job.name
  let text = ''
  if (job.logFile) {
    try {
      text = await $.fs.read(job.logFile)
    } catch {
      text = ''
    }
  }
  board.detail = text.split(/\r?\n/).filter(Boolean).slice(-DETAIL_LINES).join('\n')
  $.ui.invalidate('ui.render')
}

async function selectJob($, name) {
  board.selected = name
  board.detailFor = ''
  await loadDetail($)
}

async function flushRender($) {
  if (board.paneSeen) await loadDetail($)
  else $.ui.invalidate('ui.render')
}

// Redraws the band and the pane at most every 2.5 s for step lines and every 0.6 s for a state change; a
// redraw that is already booked for an earlier time covers a later request.
export async function requestRender($, isState) {
  const now = await $.clock.now()
  const gap = isState ? REDRAW_STATE_MS : REDRAW_STEP_MS
  const due = Math.max(now, board.lastRender + gap)
  if (due <= now) {
    board.lastRender = now
    board.pendingDue = 0
    board.gen++
    await flushRender($)
    return
  }
  if (board.pendingDue && board.pendingDue <= due) return
  board.pendingDue = due
  const mine = ++board.gen
  void (async () => {
    try {
      await $.clock.sleep(due - now)
      if (board.gen !== mine) return
      board.pendingDue = 0
      board.lastRender = await $.clock.now()
      await flushRender($)
    } catch {
      // the session or the call ended while the redraw was booked: nothing left to draw
    }
  })()
}

async function openLog($) {
  board.paneSeen = true
  const opened = await $.ui.open({ id: LOG_PANE, title: 'DeepSeek-Protokoll' })
  await loadDetail($)
  return opened
}

// The worker child, read through $.process.spawn: the one process API that both engines have
// (Claude Desktop 2.1.335 has no $.process.open, the CLI 2.1.336+ has; a test cannot even register a stub
// for it there, and the loader refuses source that merely tests for it). One path, tested on both engines.
// read() answers { text } pieces, then { exit }. Leaving the stream ends the child, that is the worker's own
// pwsh; claude.exe and everything below it ends with it, because the worker holds them in a Win32 job object
// with KILL_ON_JOB_CLOSE (no taskkill /T).
async function startProcess($, argv) {
  const stream = $.process.spawn({ argv })
  return {
    pid: 0,
    read: async () => {
      const next = await stream.next()
      if (next.done) return { exit: { code: next.value?.code ?? null, signal: next.value?.signal ?? null } }
      return next.value
    },
    close: async () => {
      await stream.return?.()
    },
    kill: async () => {
      await stream.return?.()
    },
  }
}

// After Esc the engine abandons every $ call of the tool call (measured 2026-12-06 on Desktop's engine 2.1.335 and on
// the CLI: "$.process.run(pwsh) aborted"), so nothing can be cleaned up from here at that moment. Therefore ONE
// detached reaper per call is started BEFORE the work begins: it watches the run folders of the call and, for a run
// whose worker is gone without a summary (Esc, a crash, the window closed), waits for claude.exe to be gone and
// removes the worktree, the branch and the private config copy. The worker script's "-StartReaper" only launches it.
async function startReaper($, script, project, names, since) {
  const argv = ['pwsh', '-NoProfile', '-File', script, '-StartReaper', `-Project:${project}`, `-NameList:${names.join(',')}`, `-Since:${since}`]
  try {
    const done = await $.process.run(argv, { timeoutMs: 30000 })
    $.ui.log(`mode reaper: ${oneLine(done.stdout, 160)}`, { to: 'debug' })
    return done.exitCode === 0
  } catch (err) {
    $.ui.log(`mode reaper could not start: ${oneLine(err, 200)}`, { to: 'debug' })
    return false
  }
}

// The order goes through a UTF-8 file, never through the command line: quotes, umlauts and $ stay as typed.
async function writeTaskFile($, name, task) {
  const dir = '{{DEV_JSON}}\\Temp\\deepseek-logs\\tasks'
  const stamp = new Date(await $.clock.now()).toISOString().replace(/[-:.TZ]/g, '').slice(0, 14)
  const path = `${dir}\\${stamp}-${name}.md`
  try {
    await $.fs.write(path, task)
    return path
  } catch (err) {
    $.ui.log(`mode: the order file could not be written (${oneLine(err, 120)}); the order goes through the command line`, { to: 'debug' })
    return ''
  }
}

// What one call asks for -> a list of job specs, or { error }. A call without "tasks" is one job made of the
// top-level fields (the old form); with "tasks", the top-level readonly, test_command and spec are the defaults.
export function normalizeTasks(e) {
  const listed = Array.isArray(e.tasks) && e.tasks.length > 0
  const raw = listed ? e.tasks : [e]
  if (raw.length > MAX_TASKS) return { error: `deepseek: at most ${MAX_TASKS} tasks per call.` }
  const specs = []
  const seen = new Set()
  for (let i = 0; i < raw.length; i++) {
    const t = raw[i]
    if (!t || typeof t !== 'object') return { error: `deepseek: tasks[${i}] must be an object.` }
    const name = t.name === undefined ? (raw.length === 1 ? 'job' : `job${i + 1}`) : String(t.name)
    const where = listed ? `tasks[${i}] ("${oneLine(name, 40)}")` : 'the job'
    const task = typeof t.task === 'string' ? t.task : ''
    if (!task.trim() || task.length > 8000) return { error: `deepseek: "task" of ${where} must be 1 to 8000 characters. Put long details into the spec file.` }
    if (!NAME_PATTERN.test(name)) return { error: `deepseek: "name" of ${where} may only hold letters, digits, _ and - (max 40).` }
    if (seen.has(name)) return { error: `deepseek: the name "${name}" is used twice; every job needs its own name.` }
    seen.add(name)
    const readonly = (t.readonly ?? (listed ? e.readonly : undefined)) === true
    const spec = t.spec ?? (listed ? e.spec : undefined)
    const testCommand = t.test_command ?? (listed ? e.test_command : undefined)
    if (!readonly && (typeof testCommand !== 'string' || !testCommand.trim() || testCommand.length > 500)) {
      return { error: `deepseek: "test_command" is required (a string of 1 to 500 characters) unless "readonly" is true (${where}).` }
    }
    specs.push({ name, task, readonly, spec, test_command: testCommand })
  }
  return { specs }
}

// A counting gate: at most `limit` holders, the rest wait in order. acquire() answers true when the caller
// holds a slot, false when it was woken by drain() (Esc) without one.
function makeGate(limit) {
  let used = 0
  const waiters = []
  return {
    acquire() {
      if (used < limit) {
        used++
        return Promise.resolve(true)
      }
      return new Promise((resolve) => waiters.push(resolve))
    },
    release() {
      const next = waiters.shift()
      if (next) next(true)
      else used--
    },
    drain() {
      while (waiters.length) waiters.shift()(false)
    },
  }
}

// One job at a time per CALL, claimed before the first await: two parallel calls cannot both pass the check.
// (The engine runs two calls one after the other anyway; several jobs belong into one call, see "tasks".)
let claimed = false
export async function runDeepseek($, e, next) {
  if (board.active || claimed) {
    const running = board.jobs.filter((job) => job.state === 'running' || job.state === 'queued').map((job) => job.name).join(', ')
    return { result: `deepseek: the job(s) "${running}" are still running; wait for them, one call at a time. Put several jobs into one call ("tasks").`, isError: true }
  }
  claimed = true
  try {
    return await runBatch($, e, next)
  } finally {
    claimed = false
  }
}

async function runBatch($, e, next) {
  const project = typeof e.project === 'string' ? e.project : ''
  const parsed = normalizeTasks(e)
  if (parsed.error) return { result: parsed.error, isError: true }
  if (!project || !(await $.fs.exists(project))) return { result: `deepseek: project folder not found: ${project}`, isError: true }
  const script = await scriptPath($)
  const { mode, level } = await readMode($)
  const effort = deepseekEffort(mode, level)
  const specs = parsed.specs
  const argvs = []
  for (const spec of specs) {
    const taskFile = await writeTaskFile($, spec.name, spec.task)
    const argv = ['pwsh', '-NoProfile', '-File', script, `-Project:${project}`, taskFile ? `-TaskFile:${taskFile}` : `-Task:${spec.task}`, `-Name:${spec.name}`, `-Effort:${effort}`]
    if (spec.spec !== undefined) {
      if (typeof spec.spec !== 'string' || !(await $.fs.exists(spec.spec))) return { result: `deepseek: spec file not found: ${spec.spec}`, isError: true }
      argv.push(`-Spec:${spec.spec}`)
    }
    // --bare was measured for read jobs and rejected (2026-12-06): it removes Glob and Grep (init tools: Read only), so a
    // search job cannot run and still reports ok. See BERICHT.md.
    if (spec.readonly) argv.push('-ReadOnly')
    else argv.push(`-TestCommand:${spec.test_command}`)
    argvs.push(argv)
  }

  const startedAt = await $.clock.now()
  const since = new Date(startedAt).toISOString()
  resetBoard()
  board.jobs = specs.map(newJob)
  board.active = true
  const reads = specs.filter((spec) => spec.readonly).length
  $.ui.log(
    specs.length === 1
      ? `DeepSeek: Auftrag „${specs[0].name}“ gestartet${specs[0].readonly ? ' (nur lesen)' : ''}, Denkstufe ${effort} – Fortschritt im Band über dem Eingabefeld, /deepseek-log zeigt alle Schritte.`
      : `DeepSeek: ${specs.length} Aufträge gestartet (${reads} lesen, ${specs.length - reads} schreiben; gleichzeitig höchstens ${LIMITS.read} lesen und ${LIMITS.write} schreiben, der Rest wartet), Denkstufe ${effort} – Fortschritt im Band über dem Eingabefeld, /deepseek-log zeigt jeden Auftrag.`,
  )
  await requestRender($, true)

  const ctx = { aborted: false, reaperOk: true, nextStart: 0, live: 0, memChain: Promise.resolve(), gates: { read: makeGate(LIMITS.read), write: makeGate(LIMITS.write) } }
  // Esc / interrupt: end every running worker (the job object of each takes its tree with it), drop the queue.
  const stopAll = async () => {
    ctx.aborted = true
    ctx.gates.read.drain()
    ctx.gates.write.drain()
    await Promise.all(board.jobs.filter((job) => job.proc).map((job) => job.proc.kill().catch(() => {})))
  }
  if (next.signal?.aborted) void stopAll()
  else next.signal?.addEventListener('abort', () => void stopAll(), { once: true })
  // The reaper that cleans up after Esc or a crash goes first (see startReaper); without it the jobs still run.
  ctx.reaperOk = await startReaper($, script, project, specs.map((spec) => spec.name), since)

  await Promise.all(board.jobs.map((job, i) => runOne($, ctx, job, argvs[i], script, specs[i].readonly)))

  const finishedAt = await $.clock.now()
  board.active = false
  await requestRender($, true)

  const c = counts()
  const bad = c.failed + c.stopped
  const elapsed = clock(finishedAt - startedAt)
  $.ui.log(`DeepSeek: ${specs.length === 1 ? `„${specs[0].name}“` : `${specs.length} Aufträge`} ${ctx.aborted ? 'gestoppt' : 'beendet'} nach ${elapsed} – ${specs.length === 1 ? oneLine(board.jobs[0].resultLine || board.jobs[0].text, 160) : `${c.ok} fertig, ${c.failed} Fehler, ${c.stopped} gestoppt`}`)
  if (specs.length === 1) {
    const job = board.jobs[0]
    return { result: job.text, content: [{ type: 'text', text: job.text }], ...(bad ? { isError: true } : {}) }
  }
  // One line per job (the full text of a job stays in its run folder).
  const lines = board.jobs.map((job) => `- ${job.name} [${job.kind}] ${oneLine(job.batchText || job.text, 400)}`)
  const advice = reads === specs.length
    ? 'Read-only answers: check the file paths they name before you rely on them; the full answer of a job is the result.txt of its run folder.'
    : 'Never trust a write job: RESULT says test=pass only when the script ran the test itself; read each patch.diff, run "git apply --check", apply it and run the test yourself.'
  const text = `deepseek batch: ${specs.length} jobs in ${elapsed} - ${c.ok} ok, ${c.failed} failed, ${c.stopped} stopped${ctx.aborted ? ' (stopped by the user, the queue was dropped)' : ''}.\n${lines.join('\n')}\n\n${advice}`
  return { result: text, content: [{ type: 'text', text }], ...(bad ? { isError: true } : {}) }
}

// Available physical memory in MB after sleeping sleepMs inside the same process, or null when it cannot be read
// (then the brake lets the job pass).
async function freeMemoryMB($, script, sleepMs = 0) {
  try {
    const argv = ['pwsh', '-NoProfile', '-File', script, '-MemFree']
    if (sleepMs > 0) argv.push(`-SleepMs:${sleepMs}`)
    const done = await $.process.run(argv, { timeoutMs: 20000 + sleepMs })
    const match = /^\s*(\d+)\s*$/m.exec(String(done.stdout ?? ''))
    return match ? Number(match[1]) : null
  } catch {
    return null
  }
}

function gigabytes(mb) {
  return (mb / 1024).toFixed(1).replace('.', ',')
}

// One check at a time (every job reads the same memory), so two jobs do not both pass on the same reading.
// Admits the job (job.admitted, ctx.live + 1; runOne takes it back) when memory suffices, when it cannot be read,
// when the call was stopped, or when no job is running: at least one job always runs.
async function memoryBrake($, ctx, job, script) {
  const admit = () => {
    job.inBrake = false
    if (!ctx.aborted) {
      job.admitted = true
      ctx.live++
    }
  }
  if (!(LIMITS.minFreeMB > 0)) return admit()
  const turn = async () => {
    let sleepMs = 0
    for (;;) {
      if (ctx.aborted || ctx.live === 0) return admit()
      const free = await freeMemoryMB($, script, sleepMs)
      board.memLow = free !== null && free < LIMITS.minFreeMB
      if (free !== null) board.memFreeMB = free
      if (!board.memLow || ctx.aborted || ctx.live === 0) return admit()
      const why = `wartet auf Speicher: ${gigabytes(free)} GB verfügbar, braucht ${gigabytes(LIMITS.minFreeMB)} GB`
      for (const other of board.jobs) if (other.inBrake && other.state === 'queued') other.last = why
      await requestRender($)
      sleepMs = MEM_POLL_MS
    }
  }
  // a job in the brake's queue waits behind the one that is being measured: the same reading counts for all of them
  job.inBrake = true
  const run = ctx.memChain.then(turn, turn)
  ctx.memChain = run.catch(() => undefined)
  return run
}

// One job: wait for its group's slot, start after the stagger, read the worker, decide the outcome.
async function runOne($, ctx, job, argv, script, isReadOnly) {
  const gate = ctx.gates[job.kind]
  const held = await gate.acquire()
  try {
    if (!held || ctx.aborted) {
      job.state = 'stopped'
      job.text = 'STOPPED before it started (queue dropped).'
      return
    }
    // The start is spread: every job waits for its turn in the 250 ms rhythm.
    const now = await $.clock.now()
    const at = Math.max(now, ctx.nextStart)
    ctx.nextStart = at + STAGGER_MS
    if (at > now) {
      try {
        await $.clock.sleep(at - now)
      } catch {
        // the call was aborted while waiting
      }
    }
    await memoryBrake($, ctx, job, script)
    if (ctx.aborted) {
      job.state = 'stopped'
      job.text = 'STOPPED before it started (queue dropped).'
      return
    }
    await outcomeOf($, ctx, job, argv, isReadOnly)
  } finally {
    if (job.admitted) {
      job.admitted = false
      ctx.live--
    }
    job.inBrake = false
    if (held) gate.release()
    await requestRender($, true)
  }
}

async function outcomeOf($, ctx, job, argv, isReadOnly) {
  job.state = 'running'
  job.startedAt = await $.clock.now()
  await requestRender($, true)
  const lines = []
  let pending = ''
  let ended = { code: null, signal: null }
  let proc
  try {
    proc = await startProcess($, argv)
  } catch (err) {
    job.state = 'failed'
    job.endedAt = await $.clock.now()
    job.text = `the worker could not start: ${oneLine(err, 300)}`
    return
  }
  job.proc = proc
  if (ctx.aborted) void proc.kill().catch(() => {})
  for (;;) {
    let piece
    try {
      piece = await proc.read()
    } catch (err) {
      lines.push(`[mod] reading the worker failed: ${oneLine(err, 200)}`)
      break
    }
    if ('exit' in piece) {
      ended = piece.exit
      break
    }
    if (typeof piece.text !== 'string') continue
    pending += piece.text
    const parts = pending.split(/\r?\n/)
    pending = parts.pop() ?? ''
    for (const line of parts) {
      if (!line.trim()) continue
      lines.push(line)
      if (noteLine(job, line)) requestRender($, false).catch(() => {})
    }
  }
  if (pending.trim()) {
    lines.push(pending)
    noteLine(job, pending)
  }
  try {
    await proc.close()
  } catch {
    // already closed
  }
  job.proc = null
  job.endedAt = await $.clock.now()
  const took = clock(job.endedAt - job.startedAt)

  const resultLine = lines.findLast((line) => line.startsWith('RESULT:'))
  const resultState = resultLine ? (RESULT_STATE.exec(resultLine)?.[1] ?? '') : ''
  // Worktree, branch and config copy of an ended or killed worker are removed by the reaper (see startReaper).
  const cleaned = ctx.reaperOk ? 'the reaper removes the worktree, the branch and the config copy' : 'NO REAPER is running (it could not be started): worktrees under {{DEV}}\Temp\ds-worktrees may stay behind'

  const tail = lines.slice(-40).join('\n')
  const messageAt = lines.indexOf('--- worker message ---')
  const answer = messageAt >= 0 && lines[messageAt + 1] ? oneLine(lines[messageAt + 1], 240) : ''
  if (ctx.aborted) {
    job.state = 'stopped'
    job.resultLine = 'gestoppt (Esc)'
    job.text = `deepseek worker STOPPED by the user after ${took} (${job.steps} steps). Process tree ended (job object). Cleanup: ${cleaned}`
  } else if (!resultLine) {
    job.state = 'failed'
    job.resultLine = `abgebrochen ohne Ergebnis (Exit ${ended.code})`
    job.text = `deepseek worker ENDED WITHOUT A RESULT (exit code ${ended.code}, after ${took}, ${job.steps} steps): the worker process was ended from outside (Task Manager?) or crashed. Nothing to apply. Cleanup: ${cleaned}\nLast lines:\n${tail}`
  } else {
    const advice = isReadOnly
      ? 'Read-only answer: check the file paths it names before you rely on them.'
      : 'Never trust this: the RESULT line says test=pass only when the script ran the test itself; still read patch.diff, run "git apply --check", apply it and run the test yourself.'
    // The first RESULT field says why: "partial (2 permission denials)", "partial (empty answer)", "error: 402 Insufficient Balance".
    const why = oneLine(resultLine.replace(/^RESULT:\s*/, '').split(' | ')[0], 120)
    const partialWhy = why.replace(/^partial\s*\(?/, '').replace(/\)$/, '')
    const verdict = ended.code === 0 ? 'finished' : resultState === 'partial' ? `finished only PARTIALLY (${partialWhy ? `${partialWhy}; ` : ''}part of the order may be missing)` : `FAILED (${why})`
    job.state = ended.code === 0 ? 'ok' : 'failed'
    job.text = `deepseek worker ${verdict} (exit code ${ended.code}).\nLast lines of its output:\n${tail}\n\n${advice}`
    job.batchText = `${verdict.split(' (')[0]}: ${resultLine}${answer ? ` | answer: ${answer}` : ''}`
  }
}

// One line per session start: engine version, surface and whether an effort override is set in the
// environment (it would beat the effort of every helper). Evidence for BERICHT.md, read by hand.
async function noteEngine($) {
  try {
    const v = await $.session.version()
    const effort = (await $.env.get('CLAUDE_CODE_EFFORT_LEVEL')) || '(unset)'
    const surface = await $.session.surface().catch(() => null)
    const line = `${new Date(await $.clock.now()).toISOString()} engine=${v.version} base=${v.base ?? ''} built=${v.builtAt ?? ''} surface=${JSON.stringify(surface)} effort_env=${effort} session=${await $.session.id()}`
    $.ui.log(`mode engine ${v.version}`, { to: 'debug' })
    await $.fs.write(`${await configBase($)}\\state\\mode-engine.txt`, `${line}\n`)
  } catch (err) {
    $.ui.log(`mode engine note failed: ${oneLine(err, 160)}`, { to: 'debug' })
  }
}

// The conversation was swapped (rewind, resume, clear, branch) or compacted: the status line is gone with
// the old one, and the head may have lost the mode note. Show the valid mode at once (no state at all
// = standard) and mark the mode as not yet told, so the head hears of it once at its next prompt.
// Both events exist in Claude Code 2.1.335 and 2.1.337 (checked against both type files).
export async function afterSwap($) {
  if (await isForeign($)) {
    $.ui.status(FOREIGN_STATUS)
    return
  }
  try {
    await writeAnnounced($, '')
  } catch (err) {
    $.ui.log(`mode: could not mark the mode as untold (${oneLine(err, 120)})`, { to: 'debug' })
  }
  $.ui.status(await statusText($))
}

// TEMPORARY measurement (Teil D point 3): with the flag file state\mode-trace.flag present at session start, the
// names of the session events are written to state\mode-trace.txt, so a rewind in Desktop shows which event it raises.
let trace = null
const TRACE_EVENTS = /^(session\.(start|end|load|compact|stop|state|attach|detach|receive)|prompt\.submit|command\.run|plugin\.|engine\.)/
let traceFile = ''

// Pushes the valid status line again without touching the "announced" mark. Desktop loses the pinned line when a
// conversation is rewound to before its first message (reported 2026-12-06; the event Desktop raises there is not
// known, see BERICHT.md part D), so every busy/idle change of the session sets it once more.
export async function reassertStatus($) {
  try {
    $.ui.status((await isForeign($)) ? FOREIGN_STATUS : await statusText($))
  } catch (err) {
    $.ui.log(`mode: status line not set (${oneLine(err, 120)})`, { to: 'debug' })
  }
}

export function register(on) {
  on('session.state', async ($, e, next) => {
    const answer = await next(e)
    await reassertStatus($)
    return answer
  })
  on('*', async ($, e, next) => {
    if (trace && TRACE_EVENTS.test(next.event)) {
      const keys = e && typeof e === 'object' ? Object.keys(e).join(',') : typeof e
      const detail = e && typeof e === 'object' ? ['reason', 'trigger', 'source', 'id', 'status', 'command'].filter((k) => k in e).map((k) => `${k}=${oneLine(e[k], 40)}`).join(' ') : ''
      trace.push(`${new Date().toISOString()} ${next.event} keys=[${keys}] ${detail}`)
      $.fs.write(traceFile, `${trace.join('\n')}\n`).catch(() => {})
    }
    return next(e)
  })
  on('session.start', async ($, e, next) => {
    const started = await next(e)
    try {
      traceFile = `${await configBase($)}\\state\\mode-trace.txt`
      if (await $.fs.exists(`${await configBase($)}\\state\\mode-trace.flag`)) trace = trace ?? []
    } catch {
      trace = null
    }
    await $.command.register({
      name: 'mode',
      description: `Model mode and thinking level for subagents: /mode ${MODES.join('|')} [${LEVELS.join('|')}]`,
      argumentHint: `${MODES.join('|')} [${LEVELS.join('|')}]`,
      immediate: true,
    })
    await $.command.register({
      name: 'deepseek-log',
      description: 'Opens the DeepSeek log pane with every step of the current or last worker run',
      immediate: true,
    })
    if (!(await isForeign($))) {
      await $.tool.register({
        name: 'deepseek',
        description:
          `Runs the headless DeepSeek worker on a bounded task and returns its last output lines. Use it ONLY in the modes deepseek, ds-explore and ds-implement (a call in any other mode is refused): with readonly=true instead of the Explore agent (modes deepseek and ds-explore), in write mode instead of the implementer agent (modes deepseek and ds-implement). Write mode: works in a throwaway git worktree of "project", the script runs test_command itself (RESULT shows test=pass|fail), the worker leaves patch.diff in {{DEV_JSON}}\\Temp\\deepseek-logs; read it, apply it and run the test yourself. If RESULT says partial, the worker was refused some commands: part of the order may be missing. Read-only mode (readonly=true): only reads and searches, changes nothing, returns a short summary with file paths. A watchdog stops the worker after 12 minutes without output; long jobs are fine. Never pass keys or passwords. SEVERAL JOBS: put them ALL into ONE call as "tasks" (a list of {name, task, readonly, test_command, spec}); two separate calls run one after the other, one call runs its jobs at the same time (at most ${LIMITS.read} read-only and ${LIMITS.write} write jobs together, the rest waits in a queue, up to ${MAX_TASKS} jobs per call). The answer is then one line per job plus a total line; the full answer of a read-only job is the result.txt of its run folder under {{DEV_JSON}}\\Temp\\deepseek-logs (named in its RESULT line). "readonly", "test_command" and "spec" at the top level are the defaults of all tasks.`,
        inputSchema: {
          type: 'object',
          properties: {
            project: { type: 'string', description: 'Absolute path of the git repository the worker(s) work on' },
            tasks: {
              type: 'array',
              maxItems: MAX_TASKS,
              description: 'Several jobs in one call; they run at the same time (see the tool description). Give each a short unique name.',
              items: {
                type: 'object',
                properties: {
                  name: { type: 'string', description: 'Short unique job name: letters, digits, _ and -' },
                  task: { type: 'string', description: 'One-paragraph order, at most 8000 characters' },
                  readonly: { type: 'boolean', description: 'true: only reads and searches (no test_command needed)' },
                  test_command: { type: 'string', description: 'Test command for a write job, at most 500 characters' },
                  spec: { type: 'string', description: 'Optional absolute path of SPEC.md' },
                },
                required: ['task'],
              },
            },
            task: { type: 'string', description: 'One job without "tasks": the one-paragraph order, at most 8000 characters' },
            spec: { type: 'string', description: 'Optional absolute path of SPEC.md (default for all tasks)' },
            test_command: { type: 'string', description: 'Test command, run by the script itself in Git Bash in the worktree (no /x style switches; use grep or pwsh -NoProfile -Command "..."). Required unless readonly is true. At most 500 characters' },
            readonly: { type: 'boolean', description: 'Read-only mode: the worker only reads and searches (Read, Glob, Grep), changes nothing, needs no test_command and answers with a short summary with file paths (default for all tasks)' },
            name: { type: 'string', description: 'Short job name: letters, digits, _ and -' },
          },
          required: ['project'],
        },
        isDeferred: false,
      })
    }
    await noteEngine($)
    $.ui.status(await statusText($))
    return started
  })

  // /mode returns {}: any text would land in the conversation and the model would read it every turn.
  // The answer is the status line plus a toast; the model hears of a change once, through prompt.submit.
  on('command.run', { command: 'mode' }, async ($, e) => {
    const foreign = await isForeign($)
    if (!e.args.trim()) {
      $.ui.toast(`${await statusText($)} (choices: ${MODES.join(', ')}; level ${LEVELS.join('|')}, deepseek ${DS_LEVELS.join('|')})`, { timeoutMs: 8000 })
      return {}
    }
    const parsed = parseModeArgs(e.args)
    if (parsed.error) {
      $.ui.toast(parsed.error, { timeoutMs: 8000 })
      return {}
    }
    if (foreign && DEEPSEEK_MODES.includes(parsed.mode)) {
      $.ui.toast(`${FOREIGN_STATUS}: this session already runs on DeepSeek, so "${parsed.mode}" adds nothing. Mode left unchanged.`, { timeoutMs: 8000 })
      return {}
    }
    // Typed without a level, the old level is not carried over: a level belongs to the mode it was typed with.
    await writeRecord($, { mode: parsed.mode, level: parsed.level })
    const shown = await statusText($)
    $.ui.status(shown)
    $.ui.toast(shown, { timeoutMs: 4000 })
    return {}
  })

  on('command.run', { command: 'deepseek-log' }, async ($) => {
    const opened = await openLog($)
    return { text: opened.isPlaced ? 'DeepSeek-Protokoll geöffnet.' : `DeepSeek-Protokoll noch nicht sichtbar: ${opened.reason}`, isTextDisplayOnly: true }
  })

  // The model hears of a mode change once, as hidden context after the next prompt it gets (the prompt
  // itself stays as typed, the tool list stays as it was: the prompt cache keeps its prefix). Not at slash
  // commands. The status line is set again here: it was gone after a rewind.
  on('prompt.submit', async ($, e, next) => {
    if (e.command || e.isMeta || (await isForeign($))) return next(e)
    const { mode, level } = await readMode($)
    $.ui.status(statusLine(mode, level))
    const key = `${mode}|${level}`
    if (key === (await readAnnounced($))) return next(e)
    const answer = await next({ ...e, context: [...(e.context ?? []), modeNote(mode, level)] })
    if (!answer.drop) await writeAnnounced($, key)
    return answer
  })

  on('session.load', async ($, e, next) => {
    const answer = await next(e)
    if (!answer.skip) await afterSwap($)
    return answer
  })
  on('session.compact', async ($, e, next) => {
    const answer = await next(e)
    // a subagent's own compaction does not touch the head's conversation
    if (!answer.skip && !e.agentId) await afterSwap($)
    return answer
  })

  // The deepseek tool stays in the tool list of the main conversation for the whole session (a list that
  // changes breaks the prompt cache); it is not offered to subagents nor in a DeepSeek session.
  on('tool.offer', { tool: DEEPSEEK_TOOL }, async ($, e) => ({ isOffered: !e.agentId && !(await isForeign($)) }))

  // A call outside the three DeepSeek modes is refused (the tool is always listed).
  on('tool.call', { tool: DEEPSEEK_TOOL }, async ($, e, next) => {
    const { mode } = await readMode($)
    if (await isForeign($)) return { deny: 'The deepseek tool is not available in a DeepSeek session.' }
    if (!DEEPSEEK_MODES.includes(mode)) return { deny: `The deepseek tool works only in the modes ${DEEPSEEK_MODES.join(', ')}; the mode is "${mode}". Use the normal agents (or ask the user to type /mode deepseek).` }
    return next(e)
  })

  // Closed agent types are hidden from the model instead of refused at the call
  // (hiding changes the Agent tool's text, not the tool list: no cache break, measured in the report).
  on('agent.offer', async ($, e, next) => {
    if (e.agentId) return next(e)
    if (isBlockedAgent((await readMode($)).mode, e.agent)) return { isOffered: false }
    return next(e)
  })

  // Model and effort ride on the Agent call itself (agent.spawn has no effort field).
  on('tool.call', { tool: 'Agent' }, async ($, e, next) => {
    if (await isForeign($)) return next(e)
    const { mode, level } = await readMode($)
    const type = typeof e.subagent_type === 'string' && e.subagent_type ? e.subagent_type : 'general-purpose'
    const model = modelFor(mode, type)
    const effort = effortFor(mode, level, type)
    if (!model && !effort) return next(e)
    // Evidence that the level reaches the Agent call (claude --debug-file shows it).
    $.ui.log(`Agent ${type}: model=${model ?? '(agent file)'} effort=${effort ?? '(agent file)'}`, { to: 'debug' })
    return next({ ...e, ...(model ? { model } : {}), ...(effort ? { effort } : {}) })
  })

  on('agent.spawn', async ($, e, next) => {
    const foreign = await isForeign($)
    const { mode, level } = await readMode($)
    const stamp = `${mode}|${level}`
    // Backstop of agent.offer, before the resume branch: a closed type is refused however it is called.
    if (!foreign && (isBlockedAgent(mode, e.subagentType) || (mode === 'deepseek' && e.fork))) {
      return { deny: `The agent "${e.subagentType ?? 'fork'}" is not available in mode "${mode}": use the tool mcp__mode__deepseek instead. Skills that need their own Claude helpers do not run in this mode; the user can type /mode standard to run them.` }
    }
    if (e.resume) {
      const startedIn = await $.store.get(`agentmode:${e.resume.agentId}`)
      if (typeof startedIn === 'string' && startedIn !== stamp) {
        return { deny: `This agent was started in mode "${startedIn}" and the mode is now "${stamp}": resuming it would keep the old model. Start a new agent instead.` }
      }
      return next(e)
    }
    const model = foreign ? undefined : modelFor(mode, e.subagentType)
    const answer = await next(model ? { ...e, model } : e)
    if (!answer.deny) {
      if (answer.agentId) await $.store.set(`agentmode:${answer.agentId}`, stamp)
      $.ui.log(`${e.subagentType} -> ${answer.model}`)
    }
    return answer
  })

  on('tool.run', { tool: DEEPSEEK_TOOL }, runDeepseek)

  // The band above the prompt while jobs run: "DeepSeek: 7 laufen, 3 fertig, 0 Fehler" and the log button.
  on('ui.render', { component: 'AbovePrompt' }, ($, e, next) => {
    if (!board.active) return next(e)
    const { Box, Text, Button } = $.ui.resolve(e)
    // One line only: the counts and the log button. No clock in it, so nothing redraws every second.
    return h(
      Box,
      { flexDirection: 'row', gap: 1 },
      h(Text, { wrap: 'truncate-end' }, bandText()),
      h(Button, { key: 'log', label: 'Protokoll', onPress: () => openLog($) }),
    )
  })

  // The log pane: one line per job and exactly one detail log (the tail of the selected job's own log file).
  on('ui.render', { component: 'Pane' }, ($, e, next) => {
    if (e.requestId !== LOG_PANE) return next(e)
    board.paneSeen = true
    const { Box, Text, Button } = $.ui.resolve(e)
    if (!board.jobs.length) return h(Box, { flexDirection: 'column' }, h(Text, { bold: true }, 'Noch kein DeepSeek-Auftrag in dieser Sitzung.'))
    const chosen = selectedJob()
    const rows = [h(Text, { key: 'head', bold: true, wrap: 'truncate-end' }, bandText())]
    for (const job of board.jobs) {
      rows.push(
        h(
          Box,
          { key: `row:${job.name}`, flexDirection: 'row', gap: 1 },
          h(Button, { key: `sel:${job.name}`, label: `${job === chosen ? '▶' : ' '} ${job.name}`, onPress: () => selectJob($, job.name) }),
          h(Text, { wrap: 'truncate-end', dimColor: job.state === 'queued' }, jobLine(job)),
        ),
      )
    }
    rows.push(h(Text, { key: 'detail-head', bold: true, wrap: 'truncate-end' }, `Protokoll: ${chosen.name}`))
    const detail = board.detail ? board.detail.split('\n') : ['(noch keine Zeile)']
    detail.forEach((line, i) => rows.push(h(Text, { key: `d${i}`, wrap: 'truncate-end' }, line)))
    return h(Box, { flexDirection: 'column' }, ...rows)
  })

  on('tool.describe', { tool: DEFERRED_TOOLS }, async (_$, e, next) => {
    const answer = await next(e)
    return { ...answer, isDeferred: true }
  })
}
