// Engine test of the memory brake (Teil D, 2026-12-06): runs a REAL engine headless with a copy of the mod whose brake
// threshold is absurdly high (999 GB), so every further job has to wait for memory. Before the fix the engine ended the
// whole tool call after about 15 s with "no hook answered this call" (a hook's own waiting burns its 10 s budget).
// Needs: three tiny read-only DeepSeek jobs (a few cents), the head model Haiku, about 30 s.
//
// Run:  node engine-brake.check.mjs <claude.exe> [<plugin folder>]     (default plugin: the folder above this one)
// Prints only failures plus one summary line; exit 1 on any failure. Use both engines: Desktop's bundled claude.exe
// (%LOCALAPPDATA%\Claude-Data\...\claude-code\<version>\...\claude.exe) and the CLI (~\.local\bin\claude.exe).
import { execFileSync, spawn } from 'node:child_process'
import { cpSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const [engine, pluginArg] = process.argv.slice(2)
if (!engine) {
  console.log('usage: node engine-brake.check.mjs <claude.exe> [<plugin folder>]')
  process.exit(2)
}
const source = pluginArg ?? join(here, '..')
const work = mkdtempSync(join(tmpdir(), 'modus-brake-'))
const copy = join(work, 'modus')
cpSync(source, copy, { recursive: true, filter: (p) => !/BERICHT/.test(p) })
const regFile = join(copy, 'hooks', 'register.mjs')
const src = readFileSync(regFile, 'utf8')
if (!/minFreeMB: \d+/.test(src)) throw new Error('minFreeMB not found in register.mjs')
writeFileSync(regFile, src.replace(/minFreeMB: \d+/, 'minFreeMB: 999000'))

// A tiny throwaway git repo for the read-only jobs.
const project = join(work, 'proj')
mkdirSync(project)
writeFileSync(join(project, 'package.json'), '{"name":"brake-test","version":"1.0.0"}\n')
const git = (...args) => execFileSync('git', ['-C', project, '-c', 'user.name=t', '-c', 'user.email=t@example.invalid', ...args], { stdio: ['ignore', 'pipe', 'pipe'], env: Object.fromEntries(Object.entries(process.env).filter(([k]) => k !== 'MSYS_NO_PATHCONV')) })
git('init', '-q')
git('add', '-A')
git('commit', '-q', '-m', 'init')

const env = { ...process.env }
delete env.CLAUDECODE
delete env.CLAUDE_CODE_ENTRYPOINT
const child = spawn(engine, ['-p', '--input-format', 'stream-json', '--output-format', 'stream-json', '--verbose', '--model', 'haiku', '--permission-mode', 'bypassPermissions', '--plugin-dir', copy], { stdio: ['pipe', 'pipe', 'pipe'], env, cwd: project })

const toolResults = []
let waitingResult = null
let buffer = ''
child.stdout.on('data', (d) => {
  buffer += d
  const lines = buffer.split('\n')
  buffer = lines.pop()
  for (const line of lines) {
    let j
    try {
      j = JSON.parse(line)
    } catch {
      continue
    }
    if (j.type === 'user' && Array.isArray(j.message?.content)) {
      for (const part of j.message.content) if (part.type === 'tool_result') toolResults.push(typeof part.content === 'string' ? part.content : JSON.stringify(part.content))
    }
    if (j.type === 'result' && waitingResult) {
      const done = waitingResult
      waitingResult = null
      done()
    }
  }
})
child.stderr.on('data', () => {})

const say = (text) =>
  new Promise((resolve) => {
    waitingResult = resolve
    child.stdin.write(JSON.stringify({ type: 'user', message: { role: 'user', content: text } }) + '\n')
    setTimeout(() => {
      if (waitingResult) {
        waitingResult = null
        resolve()
      }
    }, 150000)
  })

const started = Date.now()
await say('/modus deepseek')
await say(`Call the tool mcp__modus__deepseek exactly once with project ${project} and tasks: three read-only jobs named a1, a2, a3. Each task: Read package.json and say the package name. Then report the tool answer verbatim.`)
child.stdin.end()
setTimeout(() => child.kill(), 2000)
const secs = Math.round((Date.now() - started) / 1000)

const answer = toolResults.find((t) => /deepseek batch|no hook answered|deepseek:/.test(t)) ?? ''
const failures = []
if (!answer) failures.push('the head never got an answer from the deepseek tool')
if (/no hook answered/.test(answer)) failures.push(`the engine ended the call: ${answer.slice(0, 160)}`)
if (answer && !/3 ok, 0 failed, 0 stopped/.test(answer)) failures.push(`not all three jobs ended ok: ${answer.slice(0, 300)}`)
for (const f of failures) console.log(`FAIL ${f}`)
console.log(`engine-brake check (${engine.split(/[\\/]/).slice(-4, -1).join('/')}): ${failures.length} failed, ${secs} s`)
try {
  rmSync(work, { recursive: true, force: true })
} catch {
  // a worker's last file handle may still be open for a moment; the folder is in the temp folder
}
process.exit(failures.length ? 1 : 0)
