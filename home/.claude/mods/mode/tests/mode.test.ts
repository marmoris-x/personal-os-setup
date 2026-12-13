import { expect, test } from 'claude-code/testing'
import { afterSwap, reassertStatus, bandText, board, counts, deepseekEffort, forgetForeign, LIMITS, MAX_TASKS, noteLine, normalizeTasks, parseModeArgs, requestRender, resetBoard, runDeepseek, STAGGER_MS } from '../hooks/register.mjs'

// These tests must pass under BOTH engines: the CLI (2.1.337) and the one bundled in Claude Desktop
// (2.1.335, no $.process.open). Run `plugin test` with each claude.exe (see docs/setup/modes.md).

type World = {
  status: string[]
  toast: string[]
  log: string[]
  invalidated: string[]
  env: Record<string, string>
  auth: unknown
  files: Record<string, string>
  state: Map<string, unknown>
  stateBroken: boolean
  registered: any[]
}

// Answers the world beneath the mod: session id, an in-memory store and state, env, sign-in and the UI/registration calls.
function stubWorld(on: any, world: Partial<World> = {}) {
  const calls: World = { status: [], toast: [], log: [], invalidated: [], env: {}, auth: { handle: 'h', kind: 'bearer' }, files: {}, state: new Map(), stateBroken: false, registered: [], ...world }
  const saved = new Map<string, unknown>()
  on('session.id', () => ({ value: 'test-session' }))
  on('session.authorize', () => ({ value: calls.auth }))
  on('session.version', () => ({ value: { version: '2.1.335', base: '2.1.335' } }))
  on('session.surface', () => ({ value: 'desktop' }))
  on('env.get', ($: any, e: any) => ({ value: calls.env[e.name] }))
  on('store.get', ($: any, e: any) => ({ value: saved.get(e.key) }))
  on('store.set', ($: any, e: any) => {
    saved.set(e.key, e.value)
    return { value: undefined }
  })
  on('state.get', ($: any, e: any) => {
    if (calls.stateBroken) return { deny: 'no state here' }
    return { value: { value: calls.state.get(e.key), version: 1 } }
  })
  on('state.set', ($: any, e: any) => {
    calls.state.set(e.key, e.value)
    return { value: { isSet: true, version: 1 } }
  })
  on('ui.status', ($: any, e: any) => {
    calls.status.push(e.text)
    return { value: undefined }
  })
  on('ui.toast', ($: any, e: any) => {
    calls.toast.push(e.text)
    return { value: undefined }
  })
  on('ui.log', ($: any, e: any) => {
    calls.log.push(e.text)
    return { value: undefined }
  })
  on('ui.invalidate', ($: any, e: any) => {
    calls.invalidated.push(e.event)
    return { value: undefined }
  })
  on('fs.write', ($: any, e: any) => {
    calls.files[e.path] = e.text
    return { value: undefined }
  })
  on('clock.now', () => ({ value: 1_000_000 }))
  on('command.register', () => ({ value: undefined }))
  on('tool.register', ($: any, e: any) => {
    calls.registered.push(e)
    return { value: undefined }
  })
  // Core offers every agent type.
  on('agent.offer', () => ({ isOffered: true }))
  return calls
}

const PRESENT = { origin: { kind: 'composer' }, presentation: { isFullscreen: false, columns: 100 } }
const runMode = ($: any, args: string) => $.command.run({ command: 'mode', args, ...PRESENT })

const spawnInput = (subagentType: string, extra: Record<string, unknown> = {}) => ({
  tool_use_id: 't1',
  prompt: 'p',
  description: 'd',
  subagentType,
  provider: { plugin: 'engine', tier: 'core' },
  parentModel: 'claude-opus-5-5',
  background: false,
  fork: false,
  ...extra,
})

const offerAgent = ($: any, agent: string) =>
  $.agent.offer({ agent, description: 'd', source: 'userSettings', provider: { plugin: 'engine', tier: 'core' } })
const offerTool = ($: any, extra: Record<string, unknown> = {}) =>
  $.tool.offer({ tool: 'mcp__mode__deepseek', provider: { plugin: 'mode', tier: 'user' }, for: 'list', ...extra })

test('/mode returns nothing (no text in the conversation), sets the status line and a toast', async ($, on) => {
  const calls = stubWorld(on)
  const set = await runMode($, 'haiku')
  expect(set.text).toBeUndefined()
  expect(calls.status.at(-1)).toBe('haiku')
  expect(calls.toast.at(-1)).toBe('haiku')
  await runMode($, '')
  expect(calls.toast.at(-1)).toContain('haiku')
  expect((await runMode($, 'turbo')).text).toBeUndefined()
  expect(calls.toast.at(-1)).toContain('Unknown mode')
  expect(calls.status.at(-1)).toBe('haiku')
  await runMode($, 'opus')
  expect(calls.status.at(-1)).toBe('opus')
})

test('levels: Claude modes take low..max, deepseek only low|high|max with high as default', async ($, on) => {
  const calls = stubWorld(on)
  await runMode($, 'sonnet xhigh')
  expect(calls.status.at(-1)).toBe('sonnet (xhigh)')
  await runMode($, 'deepseek')
  expect(calls.status.at(-1)).toBe('deepseek (high)')
  await runMode($, 'deepseek max')
  expect(calls.status.at(-1)).toBe('deepseek (max)')
  await runMode($, 'deepseek xhigh')
  expect(calls.toast.at(-1)).toContain('not valid for mode deepseek')
  expect(calls.status.at(-1)).toBe('deepseek (max)')
  await runMode($, 'standard bogus')
  expect(calls.toast.at(-1)).toContain('not valid')
  expect(parseModeArgs('ds-explore low')).toEqual({ mode: 'ds-explore', level: 'low' })
  expect(parseModeArgs('ds-implement xhigh')).toEqual({ mode: 'ds-implement', level: 'xhigh' })
  expect(deepseekEffort('deepseek', '')).toBe('high')
  expect(deepseekEffort('ds-explore', 'xhigh')).toBe('max')
  expect(deepseekEffort('ds-implement', 'low')).toBe('low')
  expect(deepseekEffort('ds-implement', 'medium')).toBe('high')
})

test('mix is gone: no alias, no second names', async ($, on) => {
  const calls = stubWorld(on)
  expect((parseModeArgs('mix') as any).error).toContain('Unknown mode')
  await runMode($, 'mix')
  expect(calls.toast.at(-1)).toContain('Unknown mode')
  expect(calls.toast.at(-1)).toContain('Choices: standard, sonnet, haiku, opus, deepseek, ds-explore, ds-implement')
  expect(calls.status.length).toBe(0)
})

test('agent.spawn sets the model per mode and consultant stays opus', async ($, on) => {
  const calls = stubWorld(on)
  on('agent.spawn', ($: any, e: any) => ({ model: e.model ?? 'engine-default', agentId: `a-${e.subagentType}` }))

  expect((await $.agent.spawn(spawnInput('Explore'))).model).toBe('engine-default')
  expect((await $.agent.spawn(spawnInput('consultant'))).model).toBe('opus')

  await runMode($, 'haiku')
  expect((await $.agent.spawn(spawnInput('implementer'))).model).toBe('haiku')
  expect((await $.agent.spawn(spawnInput('consultant'))).model).toBe('opus')

  await runMode($, 'sonnet')
  expect((await $.agent.spawn(spawnInput('Explore'))).model).toBe('sonnet')
  expect(calls.log.at(-1)).toBe('Explore -> sonnet')

  await runMode($, 'opus')
  expect((await $.agent.spawn(spawnInput('Explore'))).model).toBe('opus')
  expect((await $.agent.spawn(spawnInput('reviewer'))).model).toBe('opus')

  await runMode($, 'ds-explore')
  expect((await $.agent.spawn(spawnInput('implementer'))).model).toBe('sonnet')
  expect((await $.agent.spawn(spawnInput('reviewer'))).model).toBe('engine-default')

  await runMode($, 'ds-implement')
  expect((await $.agent.spawn(spawnInput('Explore'))).model).toBe('sonnet')
  expect((await $.agent.spawn(spawnInput('reviewer'))).model).toBe('engine-default')
})

test('tool.call on Agent sets model and effort per mode and level', async ($, on) => {
  stubWorld(on)
  const seen: any[] = []
  on('tool.call', ($: any, e: any) => {
    seen.push(e)
    return { result: 'ran' }
  })
  const call = (subagent_type: string) => $.tool.call({ tool: 'Agent', subagent_type, prompt: 'x', description: 'x' })

  await call('Explore')
  expect(seen.at(-1).model).toBeUndefined()
  expect(seen.at(-1).effort).toBeUndefined()

  await runMode($, 'haiku')
  await call('Explore')
  expect(seen.at(-1).model).toBe('haiku')
  expect(seen.at(-1).effort).toBe('medium')
  await call('implementer')
  expect(seen.at(-1).effort).toBe('high')
  await call('consultant')
  expect(seen.at(-1).model).toBe('opus')
  expect(seen.at(-1).effort).toBeUndefined()

  await runMode($, 'sonnet')
  await call('reviewer')
  expect(seen.at(-1).model).toBe('sonnet')
  expect(seen.at(-1).effort).toBe('medium')

  await runMode($, 'sonnet max')
  await call('reviewer')
  expect(seen.at(-1).model).toBe('sonnet')
  expect(seen.at(-1).effort).toBe('max')
  await call('consultant')
  expect(seen.at(-1).model).toBe('opus')
  expect(seen.at(-1).effort).toBeUndefined()

  // opus without a level: every helper medium (consultant stays free)
  await runMode($, 'opus')
  await call('Explore')
  expect(seen.at(-1).model).toBe('opus')
  expect(seen.at(-1).effort).toBe('medium')
  await call('implementer')
  expect(seen.at(-1).effort).toBe('medium')
  await call('consultant')
  expect(seen.at(-1).effort).toBeUndefined()

  await runMode($, 'opus xhigh')
  await call('Explore')
  expect(seen.at(-1).model).toBe('opus')
  expect(seen.at(-1).effort).toBe('xhigh')

  await runMode($, 'standard low')
  await call('Explore')
  expect(seen.at(-1).model).toBeUndefined()
  expect(seen.at(-1).effort).toBe('low')

  await runMode($, 'ds-explore')
  await call('implementer')
  expect(seen.at(-1).model).toBe('sonnet')
  expect(seen.at(-1).effort).toBe('medium')

  await runMode($, 'ds-implement')
  await call('Explore')
  expect(seen.at(-1).model).toBe('sonnet')
  expect(seen.at(-1).effort).toBe('medium')
  await runMode($, 'ds-implement high')
  await call('Explore')
  expect(seen.at(-1).effort).toBe('high')

  // The level of mode deepseek is the worker's: Claude helpers keep their own.
  await runMode($, 'deepseek max')
  await call('reviewer')
  expect(seen.at(-1).effort).toBeUndefined()
})

test('the deepseek tool is always in the list, never changes it, and is refused outside the three DeepSeek modes', async ($, on) => {
  stubWorld(on)
  let reached = 0
  on('tool.call', () => {
    reached++
    return { result: 'ran' }
  })
  const call = () => $.tool.call({ tool: 'mcp__mode__deepseek', project: 'C:\\p', task: 't', readonly: true } as any)
  expect((await offerAgent($, 'Explore')).isOffered).toBe(true)
  for (const mode of ['standard', 'deepseek', 'ds-explore', 'ds-implement', 'sonnet', 'deepseek']) {
    await runMode($, mode)
    const offer = await offerTool($)
    expect(offer.isOffered).toBe(true)
    expect(offer.breakPromptCache).toBeUndefined()
    expect((await offerTool($, { agentId: 'sub1', subagentType: 'reviewer' })).isOffered).toBe(false)
  }
  await runMode($, 'standard')
  expect((await call()).deny).toContain('only in the modes deepseek, ds-explore, ds-implement')
  await runMode($, 'sonnet')
  expect((await call()).deny).toContain('only in the modes deepseek, ds-explore, ds-implement')
  expect(reached).toBe(0)
  for (const mode of ['ds-explore', 'ds-implement', 'deepseek']) {
    await runMode($, mode)
    expect((await call()).deny).toBeUndefined()
  }
  expect(reached).toBe(3)
})

test('no mode change invalidates the tool list', async ($, on) => {
  const calls = stubWorld(on)
  for (const mode of ['deepseek', 'standard', 'ds-explore', 'ds-implement', 'haiku', 'deepseek high', 'standard']) await runMode($, mode)
  expect(calls.invalidated.filter((event) => event === 'tool.offer')).toEqual([])
})

test('the DeepSeek modes hide agents; a hidden agent called anyway is denied', async ($, on) => {
  stubWorld(on)
  on('agent.spawn', ($: any, e: any) => ({ model: e.model ?? 'engine-default', agentId: `a-${e.subagentType}` }))
  expect((await offerAgent($, 'Explore')).isOffered).toBe(true)
  await runMode($, 'deepseek')
  expect((await offerAgent($, 'Explore')).isOffered).toBe(false)
  expect((await offerAgent($, 'implementer')).isOffered).toBe(false)
  for (const type of ['reviewer', 'general-purpose', 'claude', 'pickup-reader', 'web-researcher', 'made-up-later']) {
    expect((await offerAgent($, type)).isOffered).toBe(false)
    expect((await $.agent.spawn(spawnInput(type))).deny).toContain('mcp__mode__deepseek')
  }
  expect((await $.agent.spawn(spawnInput(undefined as any))).deny).toContain('mcp__mode__deepseek')
  expect((await offerAgent($, 'consultant')).isOffered).toBe(true)
  expect((await $.agent.spawn(spawnInput('consultant'))).deny).toBeUndefined()
  expect((await $.agent.spawn(spawnInput('Explore'))).deny).toContain('mcp__mode__deepseek')
  await runMode($, 'ds-explore')
  expect((await offerAgent($, 'pickup-reader')).isOffered).toBe(false)
  expect((await offerAgent($, 'Explore')).isOffered).toBe(false)
  expect((await offerAgent($, 'implementer')).isOffered).toBe(true)
  expect((await $.agent.spawn(spawnInput('implementer'))).deny).toBeUndefined()
  expect((await $.agent.spawn(spawnInput('Explore'))).deny).toContain('mcp__mode__deepseek')
  await runMode($, 'ds-implement')
  expect((await offerAgent($, 'Explore')).isOffered).toBe(true)
  expect((await offerAgent($, 'implementer')).isOffered).toBe(false)
  expect((await offerAgent($, 'reviewer')).isOffered).toBe(true)
  expect((await $.agent.spawn(spawnInput('Explore'))).deny).toBeUndefined()
  expect((await $.agent.spawn(spawnInput('implementer'))).deny).toContain('mcp__mode__deepseek')
  await runMode($, 'standard')
  expect((await $.agent.spawn(spawnInput('Explore'))).deny).toBeUndefined()
})

test('a fork is refused in mode deepseek, consultant included, and allowed in mode standard', async ($, on) => {
  stubWorld(on)
  on('agent.spawn', ($: any, e: any) => ({ model: e.model ?? 'engine-default', agentId: `a-${e.subagentType}` }))
  await runMode($, 'standard')
  expect((await $.agent.spawn(spawnInput('Explore', { fork: true }))).deny).toBeUndefined()
  expect((await $.agent.spawn(spawnInput('consultant', { fork: true }))).deny).toBeUndefined()
  await runMode($, 'deepseek')
  expect((await $.agent.spawn(spawnInput('consultant', { fork: true }))).deny).toContain('mcp__mode__deepseek')
  expect((await $.agent.spawn(spawnInput('Explore', { fork: true }))).deny).toContain('mcp__mode__deepseek')
  expect((await $.agent.spawn(spawnInput('reviewer', { fork: true }))).deny).toContain('mcp__mode__deepseek')
  expect((await $.agent.spawn(spawnInput(undefined as any, { fork: true }))).deny).toContain('mcp__mode__deepseek')
})

test('the main agent hears of a mode change once, through prompt.submit context, not at slash commands', async ($, on) => {
  const calls = stubWorld(on)
  const contexts: (readonly string[] | undefined)[] = []
  on('prompt.submit', ($: any, e: any) => {
    contexts.push(e.context)
    return { text: e.text, context: e.context }
  })
  const submit = (text: string, extra: Record<string, unknown> = {}) => $.prompt.submit({ text, ...extra } as any)

  await submit('first')
  expect(contexts.at(-1)).toBeUndefined()
  await runMode($, 'deepseek max')
  await submit('second')
  expect(contexts.at(-1)?.length).toBe(1)
  expect(contexts.at(-1)?.[0]).toContain('deepseek (max)')
  expect(contexts.at(-1)?.[0]).toContain('mcp__mode__deepseek')
  await submit('third')
  expect(contexts.at(-1)).toBeUndefined()
  // a slash command's prompt passes untouched and the note waits for the next real prompt
  await runMode($, 'standard')
  await submit('/context', { command: { name: 'context', args: '' } })
  expect(contexts.at(-1)).toBeUndefined()
  await submit('fourth')
  expect(contexts.at(-1)?.[0]).toContain('"standard"')
  await submit('fifth')
  expect(contexts.at(-1)).toBeUndefined()
  // the status line is set again at every prompt (it was lost after a rewind)
  calls.status.length = 0
  await submit('sixth')
  expect(calls.status.at(-1)).toBe('standard')
})

test('rewind: mode and note come back with the transcript state, the store never overrules it', async ($, on) => {
  const calls = stubWorld(on)
  const contexts: (readonly string[] | undefined)[] = []
  on('prompt.submit', ($: any, e: any) => {
    contexts.push(e.context)
    return { text: e.text, context: e.context }
  })
  await runMode($, 'haiku')
  const afterChange = new Map(calls.state) // the state a rewind to "mode set, head not told yet" puts back
  await $.prompt.submit({ text: 'a' } as any)
  expect(contexts.at(-1)?.length).toBe(1)
  await $.prompt.submit({ text: 'a2' } as any)
  expect(contexts.at(-1)).toBeUndefined()
  // rewind to before the note: the transcript lost the note, so the head must hear of the mode again
  calls.state.clear()
  for (const [key, value] of afterChange) calls.state.set(key, value)
  await $.prompt.submit({ text: 'b' } as any)
  expect(calls.status.at(-1)).toBe('haiku')
  expect(contexts.at(-1)?.[0]).toContain('"haiku"')
  // rewind to before the first /mode: no state at all means standard, whatever the store still holds
  calls.state.clear()
  await $.prompt.submit({ text: 'c' } as any)
  expect(calls.status.at(-1)).toBe('standard')
  expect(contexts.at(-1)).toBeUndefined()
})

// After a rewind, a resume, a clear or a /compact the engine swaps the conversation and the status line is
// gone with it: the mod shows the valid mode at once (no state at all = standard) and marks it as untold, so
// the head hears of it once. The kit cannot answer session.load / session.compact as the engine does (their
// answer is core's alone), so afterSwap is driven with a hand-made $ here; the hook wiring is the two tests below.
function swapWorld(env: Record<string, string> = {}) {
  const status: string[] = []
  const state = new Map<string, unknown>()
  const $ = {
    env: { get: async (name: string) => env[name] },
    session: { id: async () => 'fake', authorize: async () => ({ handle: 'h' }) },
    state: {
      get: async (k: any) => ({ value: state.get(k.key), version: 1 }),
      set: async (k: any, v: unknown) => {
        state.set(k.key, v)
        return { isSet: true, version: 1 }
      },
    },
    store: { get: async () => undefined, set: async () => undefined },
    ui: { status: (text: string) => void status.push(text), log: () => {} },
  }
  return { $, status, state }
}

test('afterSwap: the mode shows at once and is marked untold; no state at all means standard', async () => {
  forgetForeign()
  const world = swapWorld()
  world.state.set('mode', { mode: 'opus', level: 'high' })
  world.state.set('announced', 'opus|high')
  await afterSwap(world.$)
  expect(world.status.at(-1)).toBe('opus (high)')
  expect(world.state.get('announced')).toBe('')
  // rewound to before the first /mode: no state at all
  world.state.clear()
  await afterSwap(world.$)
  expect(world.status.at(-1)).toBe('standard')
  expect(world.state.get('announced')).toBe('')
})

test('reassertStatus sets the line again (no state = standard) and leaves the announced mark alone', async () => {
  forgetForeign()
  const world = swapWorld()
  world.state.set('announced', 'opus|high')
  await reassertStatus(world.$)
  expect(world.status.at(-1)).toBe('standard')
  expect(world.state.get('announced')).toBe('opus|high')
})

test('afterSwap in a DeepSeek session shows the DeepSeek line', async () => {
  const world = swapWorld({ ANTHROPIC_BASE_URL: 'https://api.deepseek.com/anthropic' })
  forgetForeign()
  await afterSwap(world.$)
  expect(world.status.at(-1)).toBe('DeepSeek session')
  forgetForeign()
})

test('a mode marked untold is told to the head once, standard included', async ($, on) => {
  const calls = stubWorld(on)
  const contexts: (readonly string[] | undefined)[] = []
  on('prompt.submit', ($: any, e: any) => {
    contexts.push(e.context)
    return { text: e.text, context: e.context }
  })
  await runMode($, 'sonnet')
  await $.prompt.submit({ text: 'a' } as any)
  await $.prompt.submit({ text: 'b' } as any)
  expect(contexts.at(-1)).toBeUndefined()
  calls.state.set('announced', '') // what afterSwap writes
  await $.prompt.submit({ text: 'c' } as any)
  expect(contexts.at(-1)?.[0]).toContain('"sonnet"')
  await $.prompt.submit({ text: 'd' } as any)
  expect(contexts.at(-1)).toBeUndefined()
})

test('a vetoed swap or compaction passes through the mod (hooks are registered on both engines)', async ($, on) => {
  const calls = stubWorld(on)
  on('session.load', () => ({ skip: 'on hold' }))
  on('session.compact', () => ({ skip: 'off' }))
  await runMode($, 'sonnet')
  calls.status.length = 0
  expect(await $.session.load({ messages: [] })).toEqual({ skip: 'on hold' })
  expect(await $.session.compact({ trigger: 'manual', messages: [{ role: 'user', text: 's', toolUses: [] }] })).toEqual({ skip: 'off' })
  expect(calls.status.length).toBe(0)
})

test('where $.state cannot answer, the store keeps the mode', async ($, on) => {
  const calls = stubWorld(on)
  calls.stateBroken = true
  await runMode($, 'opus high')
  expect(calls.status.at(-1)).toBe('opus (high)')
  await $.prompt.submit({ text: 'x' } as any).catch(() => undefined)
  expect(calls.status.at(-1)).toBe('opus (high)')
})

test('two deepseek calls at once: the second is refused, not started (the engine runs calls one after the other anyway)', async ($, on) => {
  stubWorld(on)
  const worker = fakeWorkers(on, { result: 'RESULT: ok | test=skipped | steps=7', code: 0 })
  const call = () => $.tool.run({ tool: 'mcp__mode__deepseek', project: 'C:\\p', task: 't', readonly: true, name: 'j' } as any)
  const first = call()
  const second: any = await call()
  expect(second.isError).toBe(true)
  expect(second.result).toContain('one call at a time')
  expect(second.result).toContain('"tasks"')
  worker.release()
  await first
  expect(worker.started.length).toBe(1)
})

test('a subagent resumed after a mode change is refused', async ($, on) => {
  stubWorld(on)
  on('agent.spawn', ($: any, e: any) => ({ model: e.model ?? 'engine-default', agentId: e.resume?.agentId ?? 'a1' }))
  await runMode($, 'haiku')
  await $.agent.spawn(spawnInput('implementer'))
  const same = await $.agent.spawn(spawnInput('implementer', { resume: { agentId: 'a1' } }))
  expect(same.deny).toBeUndefined()
  await runMode($, 'sonnet')
  const changed = await $.agent.spawn(spawnInput('implementer', { resume: { agentId: 'a1' } }))
  expect(changed.deny).toContain('mode is now "sonnet|"')
})

test('a DeepSeek session: status says so, the DeepSeek modes add nothing, no tool, no hiding, no note', async ($, on) => {
  const calls = stubWorld(on, { env: { ANTHROPIC_BASE_URL: 'https://api.deepseek.com/anthropic' } })
  const contexts: (readonly string[] | undefined)[] = []
  on('prompt.submit', ($: any, e: any) => {
    contexts.push(e.context)
    return { text: e.text, context: e.context }
  })
  await runMode($, 'ds-implement')
  expect(calls.toast.at(-1)).toContain('DeepSeek session')
  expect(calls.status.every((line) => line === 'DeepSeek session')).toBe(true)
  expect((await offerTool($)).isOffered).toBe(false)
  expect((await offerAgent($, 'Explore')).isOffered).toBe(true)
  await $.prompt.submit({ text: 'x' } as any)
  expect(contexts.at(-1)).toBeUndefined()
  await runMode($, '')
  expect(calls.toast.at(-1)).toContain('DeepSeek session')
})

test('no Anthropic credential counts as a foreign session too', async ($, on) => {
  stubWorld(on, { auth: null })
  await runMode($, 'deepseek')
  expect((await offerTool($)).isOffered).toBe(false)
})

test('session start writes the engine version, effort variable and surface to the state file', async ($, on) => {
  const calls = stubWorld(on, { env: { USERPROFILE: 'C:\\Users\\x', CLAUDE_CODE_EFFORT_LEVEL: 'max' } })
  on('session.start', () => ({ cwd: 'C:\\p' }))
  await $.session.start({ cwd: 'C:\\p', source: 'startup' } as any)
  const written = Object.entries(calls.files).find(([path]) => path.endsWith('mode-engine.txt'))
  expect(written?.[1]).toContain('engine=2.1.335')
  expect(written?.[1]).toContain('effort_env=max')
  expect(calls.status.at(-1)).toBe('standard')
})

test('normalizeTasks: the old single form, tasks with defaults, and the refusals', () => {
  const single = normalizeTasks({ project: 'C:\\p', task: 't', readonly: true, name: 'j' })
  expect(single.specs).toEqual([{ name: 'j', task: 't', readonly: true, spec: undefined, test_command: undefined }])
  const noName = normalizeTasks({ project: 'C:\\p', task: 't', test_command: 'true' })
  expect(noName.specs?.[0].name).toBe('job')
  const many = normalizeTasks({ project: 'C:\\p', readonly: true, tasks: [{ task: 'a' }, { name: 'b2', task: 'b' }, { task: 'c', readonly: false, test_command: 'make' }] })
  expect(many.specs?.map((s: any) => [s.name, s.readonly, s.test_command])).toEqual([['job1', true, undefined], ['b2', true, undefined], ['job3', false, 'make']])
  expect(normalizeTasks({ project: 'C:\\p', tasks: [{ name: 'x', task: 'a', readonly: true }, { name: 'x', task: 'b', readonly: true }] }).error).toContain('used twice')
  expect(normalizeTasks({ project: 'C:\\p', tasks: [{ name: 'bad name', task: 'a', readonly: true }] }).error).toContain('letters, digits')
  expect(normalizeTasks({ project: 'C:\\p', tasks: [{ name: 'w', task: 'a' }] }).error).toContain('test_command')
  expect(normalizeTasks({ project: 'C:\\p', tasks: [{ name: 'e', task: ' ', readonly: true }] }).error).toContain('1 to 8000')
  expect(normalizeTasks({ project: 'C:\\p', task: 'x'.repeat(8001), readonly: true }).error).toContain('1 to 8000')
  const over = normalizeTasks({ project: 'C:\\p', readonly: true, tasks: Array.from({ length: MAX_TASKS + 1 }, (_, i) => ({ name: `n${i}`, task: 't' })) })
  expect(over.error).toContain('at most')
})

test('worker lines feed one job: step count, last action, files; the band is one line of counts', () => {
  resetBoard()
  board.jobs = [normalizeTasks({ project: 'C:\\p', tasks: [{ name: 'a', task: 't', readonly: true }, { name: 'b', task: 't', readonly: true }] }).specs!.map((s: any) => ({
    name: s.name, kind: 'read', state: 'running', steps: 0, last: '', resultLine: '', runDir: '', logFile: '', claudePid: 0, info: { worktree: '', branch: '', pid: 0 }, startedAt: 0, endedAt: 0, proc: null, text: '',
  }))].flat() as any
  board.active = true
  const [a, b] = board.jobs as any[]
  expect(noteLine(a, '[ds 00:03] step  1  Read: C:/x/a.txt')).toBe(true)
  expect(noteLine(a, '[ds 00:09] step  2  Grep: needle')).toBe(true)
  expect(noteLine(a, '[ds] start  name=a')).toBe(false)
  expect(noteLine(a, '[ds] rundir {{DEV_JSON}}\\Temp\\deepseek-logs\\20261206-000000-a')).toBe(false)
  expect(noteLine(a, '[ds] claude pid=777')).toBe(false)
  expect(noteLine(a, '[ds] cleanup-info worktree=C:\\w branch=ds/a-1 pid=42')).toBe(false)
  noteLine(a, 'RESULT: ok | test=skipped | steps=2')
  expect([a.steps, a.last, a.logFile, a.claudePid, a.info.pid, a.info.branch]).toEqual([2, 'Grep: needle', '{{DEV_JSON}}\\Temp\\deepseek-logs\\20261206-000000-a\\steps.log', 777, 42, 'ds/a-1'])
  expect(a.resultLine).toContain('RESULT: ok')
  expect(bandText()).toBe('DeepSeek: 2 laufen, 0 fertig, 0 Fehler')
  a.state = 'ok'
  b.state = 'failed'
  expect(bandText()).toBe('DeepSeek: 0 laufen, 1 fertig, 1 Fehler')
  b.state = 'queued'
  a.state = 'stopped'
  expect(bandText()).toBe('DeepSeek: 0 laufen, 1 wartend, 0 fertig, 0 Fehler, 1 gestoppt')
  board.active = false
})

const BAND = {
  component: 'AbovePrompt' as const,
  props: { hasSurvey: false, isCollapsed: false, isWorking: true, maxRows: 12, bodyColumns: 100, scroll: { bodyRows: 11, offset: 0, isScrolledBack: false }, view: {} } as any,
}
const PANE = { component: 'Pane' as const, requestId: 'deepseek-log', props: { title: 'DeepSeek-Protokoll', isFocused: false, bodyColumns: 80, placement: 'dock' } as any }

async function mountWhen($: any, surface: string, text: RegExp) {
  for (let i = 0; i < 200; i++) {
    const ui = await $.ui.mount({ plugin: 'mode', surface, ...BAND })
    if (await ui.find({ type: 'Text', text })) return ui
    await ui.unmount()
  }
  throw new Error(`never drawn: ${text}`)
}

// Fake workers for a whole call. Each job: rundir, cleanup-info and claude-pid lines, three steps, then it waits
// for the gate; released it prints its RESULT (or nothing) and ends. A job that is killed (the consumer leaves the
// stream) ends at its next heartbeat. It answers through $.process.spawn, the process API both engines have.
type Ending = { result: string | null; code: number }
function makeFake(ending: Ending | ((name: string) => Ending), beat = false) {
  let released = false
  const oneOut = new Set<string>()
  const nextOut = () => {
    const name = started.map((a) => a.find((x) => x.startsWith('-Name:'))!.slice(6)).find((n) => !oneOut.has(n))
    if (name) oneOut.add(name)
  }
  let open = () => {}
  const gate = new Promise<void>((resolve) => (open = resolve))
  const live = { now: 0, max: 0 }
  const started: string[][] = []
  const killed: string[] = []
  const cleanups: string[][] = []
  const reapers: string[][] = []
  const memChecks: string[][] = []
  const memReadings: number[] = []
  const sleeps: number[] = []
  const files: Record<string, string> = {}
  const runCall = (argv: string[]) => (argv.includes('-StartReaper') ? reapers : cleanups).push(argv)
  // the memory brake's reading: the next value of memReadings, else plenty
  const memRun = (argv: string[]) => (memChecks.push(argv), String(memReadings.length ? memReadings.shift() : 16000))
  // One worker as a stream of pieces, then { code, signal }. A kill (the consumer leaves the stream) is taken at
  // the next piece, so the worker sends a heartbeat (a bare newline) while it waits.
  async function* stream(argv: string[]) {
    started.push(argv)
    const name = argv.find((a) => a.startsWith('-Name:'))!.slice(6)
    const end = typeof ending === 'function' ? ending(name) : ending
    live.now++
    live.max = Math.max(live.max, live.now)
    const lines = [`[ds] rundir C:\\logs\\${name}`, `[ds] cleanup-info worktree={{DEV_JSON}}\\Temp\\ds-worktrees\\p-${name} branch=ds/${name}-1 pid=42`, '[ds] claude pid=4242']
    for (let i = 1; i <= 3; i++) lines.push(`[ds 00:0${i}] step  ${i}  Read: ${name}${i}.txt`)
    files[`C:\\logs\\${name}\\steps.log`] = lines.concat(`detail-of-${name}`).join('\n')
    let finished = false
    try {
      for (const line of lines) yield { stream: 'stdout', text: `${line}\n` }
      if (beat) {
        // hand-made $: a kill is taken at the next piece, so wait in heartbeats
        for (let i = 0; i < 200000 && !released && !oneOut.has(name); i++) {
          yield { stream: 'stdout', text: '\n' }
          if (i % 20 === 19) await new Promise((resolve) => setTimeout(resolve, 1)) // lets timers and the test's own waits run
        }
      } else {
        // through the kit's hooks (their own environment, no timers there): wait on the gate
        await gate
      }
      if (end.result) {
        yield { stream: 'stdout', text: '--- worker message ---\n' }
        yield { stream: 'stdout', text: `the answer of ${name}\n` }
        yield { stream: 'stdout', text: `${end.result}\n` }
      }
      finished = true
    } finally {
      live.now--
      if (!finished) killed.push(name)
    }
    return { code: end.code, signal: null }
  }
  return { release: () => ((released = true), open()), releaseOne: nextOut, live, started, killed, cleanups, reapers, runCall, memChecks, memReadings, memRun, sleeps, files, stream }
}

// The fake behind the test kit's hooks (a call through $.tool.run).
function fakeWorkers(on: any, ending: Ending | ((name: string) => Ending) = { result: 'RESULT: ok | test=skipped | steps=3 | readonly, answer in C:\\logs\\x\\result.txt', code: 0 }) {
  const fake = makeFake(ending)
  on('clock.sleep', (_$: any, e: any) => {
    fake.sleeps.push(e.ms)
    return { value: undefined }
  })
  on('fs.exists', () => ({ value: true }))
  on('fs.read', (_$: any, e: any) => ({ value: fake.files[e.path] ?? '' }))
  on('process.spawn', async function* (_$: any, e: any) {
    return { value: yield* fake.stream(e.argv) }
  })
  on('process.run', (_$: any, e: any) => {
    if (e.argv.includes('-MemFree')) return { value: { exitCode: 0, stdout: fake.memRun(e.argv), stderr: '' } }
    fake.runCall(e.argv)
    return { value: { exitCode: 0, stdout: '[ds-reaper] started pid=1 for x', stderr: '' } }
  })
  on('ui.open', () => ({ value: { isPlaced: true } }))
  return fake
}

// A hand-made $ for the tests that call the mod's own functions with a signal or a clock of their own (the kit's
// $ answers only through hooks). Mode deepseek, an Anthropic session.
function handMade$(fake: ReturnType<typeof makeFake>) {
  forgetForeign()
  const state = { t: 5_000_000, timers: [] as (() => void)[], invalidated: [] as string[], logs: [] as string[] }
  const $: any = {
    fs: { exists: async () => true, write: async () => undefined, read: async (path: string) => fake.files[path] ?? '' },
    clock: {
      now: async () => state.t,
      sleep: async (ms: number) => {
        fake.sleeps.push(ms)
      },
    },
    ui: { log: (text: string) => state.logs.push(text), invalidate: (event: string) => state.invalidated.push(event), status: () => undefined, open: async () => ({ isPlaced: true }) },
    process: {
      spawn: ({ argv }: { argv: string[] }) => fake.stream(argv),
      run: async (argv: string[]) => {
        if (argv.includes('-MemFree')) {
          if (fake.memReadings.length) await new Promise((resolve) => setTimeout(resolve, 1)) // a scripted reading takes real time and lets other work run
          return { exitCode: 0, stdout: fake.memRun(argv), stderr: '' }
        }
        fake.runCall(argv)
        return { exitCode: 0, stdout: '[ds-reaper] started pid=1 for x', stderr: '' }
      },
    },
    env: { get: async () => '' },
    state: { get: async () => ({ value: { mode: 'deepseek', level: '' } }) },
    store: { get: async () => undefined, set: async () => undefined },
    session: { id: async () => 's', authorize: async () => ({ handle: 'h' }) },
  }
  return { $, state }
}

const callTool = ($: any, input: Record<string, unknown>) => $.tool.run({ tool: 'mcp__mode__deepseek', project: 'C:\\p', ...input } as any)
const jobs = (n: number, extra: Record<string, unknown> = {}) => Array.from({ length: n }, (_, i) => ({ name: `j${i + 1}`, task: `task ${i + 1}`, readonly: true, ...extra }))
const settle = async () => {
  for (let i = 0; i < 400; i++) await Promise.resolve()
}
// Waits on real timers: a call through the kit's $.tool.run crosses into the hooks' own environment.
const until = async (what: string, ok: () => boolean) => {
  for (let i = 0; i < 300; i++) {
    if (ok()) return
    await new Promise((resolve) => setTimeout(resolve, 10))
  }
  throw new Error('never happened: ' + what)
}

test('one call with five read jobs starts them all at once and answers one line per job plus a total', async ($, on) => {
  const calls = stubWorld(on)
  const worker = fakeWorkers(on)
  const running = callTool($, { tasks: jobs(5) })
  await until('five workers started', () => worker.started.length === 5)
  expect(worker.started.length).toBe(5)
  expect(worker.live.max).toBe(5)
  expect(worker.started.every((argv) => argv.includes('-ReadOnly') && !argv.includes('-Bare') && argv.some((a) => a.startsWith('-TaskFile:')))).toBe(true)
  expect(worker.sleeps.filter((ms) => ms === STAGGER_MS).length).toBeGreaterThan(0)
  const ui = await mountWhen($, 'desktop', /DeepSeek: 5 laufen, 0 fertig, 0 Fehler/)
  await ui.unmount()
  worker.release()
  const answer: any = await running
  expect(answer.isError).toBeUndefined()
  const rows = answer.result.split('\n').filter((l: string) => l.startsWith('- '))
  expect(rows.length).toBe(5)
  expect(rows[0]).toContain('- j1 [read] finished')
  expect(rows[0]).toContain('RESULT: ok')
  expect(rows[0]).toContain('answer: the answer of j1')
  expect(answer.result).toContain('deepseek batch: 5 jobs')
  expect(answer.result).toContain('5 ok, 0 failed, 0 stopped')
  expect(worker.cleanups.length).toBe(0)
  expect(calls.log.filter((line) => line.startsWith('DeepSeek')).length).toBe(2)
  expect(calls.log.some((line) => line.includes('Read: j'))).toBe(false)
  const idle = await $.ui.mount({ plugin: 'mode', surface: 'desktop', ...BAND })
  expect(await idle.find({ type: 'Text', text: /DeepSeek:/ })).toBeUndefined()
})

test('the groups have their own limits and the rest waits in a queue, in order', async () => {
  const worker = makeFake({ result: 'RESULT: ok | test=skipped | steps=3', code: 0 })
  const { $ } = handMade$(worker)
  const saved = { ...LIMITS }
  LIMITS.read = 2
  LIMITS.write = 1
  try {
    const tasks = [...jobs(4), { name: 'w1', task: 'x', readonly: false, test_command: 'true' }, { name: 'w2', task: 'y', readonly: false, test_command: 'true' }]
    const running = runDeepseek($, { project: 'C:\p', tasks }, {})
    await settle()
    // two reads and one write run, two reads and one write wait; reads are not held up by the write job
    expect(worker.live.now).toBe(3)
    expect(worker.started.map((argv) => argv.find((a) => a.startsWith('-Name:'))!.slice(6)).sort()).toEqual(['j1', 'j2', 'w1'])
    expect(bandText()).toBe('DeepSeek: 3 laufen, 3 wartend, 0 fertig, 0 Fehler')
    worker.release()
    const answer: any = await running
    expect(worker.live.max).toBe(3)
    expect(worker.started.length).toBe(6)
    expect(answer.result).toContain('6 ok')
    expect(answer.result.split('\n').filter((l: string) => l.startsWith('- ')).map((l: string) => l.split(' ')[1])).toEqual(['j1', 'j2', 'j3', 'j4', 'w1', 'w2'])
    expect(worker.started.filter((argv) => argv.some((a) => a.startsWith('-TestCommand:'))).length).toBe(2)
    expect(bandText()).toBe('DeepSeek: 0 laufen, 6 fertig, 0 Fehler')
  } finally {
    Object.assign(LIMITS, saved)
  }
})

test('Esc ends every running job without taskkill and drops the queue; the one reaper started up front does the cleaning', async () => {
  const worker = makeFake({ result: 'RESULT: ok | test=skipped | steps=3', code: 0 }, true)
  const { $, state } = handMade$(worker)
  const saved = { ...LIMITS }
  LIMITS.read = 3
  try {
    const stop = new AbortController()
    const running = runDeepseek($, { project: 'C:\\p', tasks: jobs(5) }, { signal: stop.signal })
    await settle()
    expect(worker.live.now).toBe(3)
    stop.abort()
    const answer: any = await running
    expect(answer.isError).toBe(true)
    expect(answer.result).toContain('0 ok, 0 failed, 5 stopped')
    expect(answer.result).toContain('queue was dropped')
    expect(worker.killed.sort()).toEqual(['j1', 'j2', 'j3'])
    expect(worker.started.length).toBe(3)
    expect(worker.live.now).toBe(0)
    // nothing runs after Esc (the engine abandons every $ call of the call): ONE reaper, started before the work
    expect(worker.cleanups.length).toBe(0)
    expect(worker.reapers.length).toBe(1)
    const reaper = worker.reapers[0].join(' ')
    expect(reaper).toContain('-StartReaper')
    expect(reaper).toContain('-NameList:j1,j2,j3,j4,j5')
    expect(reaper).toContain('-Project:C:\\p')
    expect(reaper).toMatch(/-Since:/)
    expect([...worker.started, ...worker.reapers, ...worker.cleanups].some((argv) => argv.join(' ').toLowerCase().includes('taskkill'))).toBe(false)
    expect(state.logs.some((line) => line.includes('gestoppt'))).toBe(true)
    expect(bandText()).toBe('DeepSeek: 0 laufen, 0 fertig, 0 Fehler, 5 gestoppt')
  } finally {
    Object.assign(LIMITS, saved)
  }
})

test('Esc before a call has started a job: nothing starts', async () => {
  const worker = makeFake({ result: 'RESULT: ok | test=skipped | steps=3', code: 0 }, true)
  const { $ } = handMade$(worker)
  const stop = new AbortController()
  stop.abort()
  const answer: any = await runDeepseek($, { project: 'C:\\p', tasks: jobs(3) }, { signal: stop.signal })
  expect(answer.isError).toBe(true)
  expect(answer.result).toContain('3 stopped')
  expect(worker.started.length).toBe(0)
  expect(worker.cleanups.length).toBe(0)
})

test('memory brake: the first job starts at once, a further job waits INSIDE the reading process (never in a hook timer), then starts', async () => {
  const worker = makeFake({ result: 'RESULT: ok | test=skipped | steps=3', code: 0 }, true)
  const { $ } = handMade$(worker)
  worker.memReadings.push(1000, 1000, 9000)
  const running = runDeepseek($, { project: 'C:\\p', tasks: jobs(2) }, {})
  await until('both started', () => worker.started.length === 2)
  expect(worker.memChecks.length).toBe(3) // job 1 needed no reading (nothing ran yet); job 2 read three times
  expect(worker.memChecks[0].join(' ')).toContain('-MemFree')
  expect(worker.memChecks[0].some((a) => a.startsWith('-SleepMs'))).toBe(false)
  expect(worker.memChecks[1]).toContain('-SleepMs:3000')
  expect(worker.memChecks[2]).toContain('-SleepMs:3000')
  // The measured cause of "no hook answered this call" (BERICHT.md part D): a hook's own waiting burns its 10 s budget.
  expect(worker.sleeps.filter((ms) => ms === 3000).length).toBe(0)
  worker.release()
  const answer: any = await running
  expect(answer.isError).toBeUndefined()
})

test('memory brake: far too little memory never blocks everything - one job runs at a time, the band names the reason', async () => {
  const worker = makeFake({ result: 'RESULT: ok | test=skipped | steps=3', code: 0 }, true)
  const { $ } = handMade$(worker)
  worker.memReadings.push(...Array(100000).fill(1434))
  const running = runDeepseek($, { project: 'C:\\p', tasks: jobs(3) }, {})
  await until('the first job runs', () => worker.started.length === 1)
  await until('the others were measured', () => worker.memChecks.length >= 3)
  expect(worker.started.length).toBe(1)
  expect(counts().running).toBe(1)
  expect(bandText()).toBe('DeepSeek: 1 laufen, 2 warten auf Speicher: 1,4 GB verfügbar, 0 fertig, 0 Fehler')
  expect(board.jobs[1].last).toContain('wartet auf Speicher: 1,4 GB verfügbar, braucht 2,5 GB')
  // the first ends: nothing runs, so the next one starts although the memory is still low
  worker.releaseOne()
  await until('the second job started', () => worker.started.length === 2)
  expect(worker.started.length).toBe(2)
  worker.release()
  const answer: any = await running
  expect(answer.isError).toBeUndefined()
  expect(worker.started.length).toBe(3)
  expect(worker.live.max).toBe(1)
  expect(answer.result).toContain('3 ok, 0 failed, 0 stopped')
})

test('memory brake: 0 switches it off and nothing is read', async () => {
  const worker = makeFake({ result: 'RESULT: ok | test=skipped | steps=3', code: 0 }, true)
  const { $ } = handMade$(worker)
  const saved = { ...LIMITS }
  LIMITS.minFreeMB = 0
  try {
    worker.memReadings.push(1)
    worker.release()
    const answer: any = await runDeepseek($, { project: 'C:\\p', tasks: jobs(2) }, {})
    expect(answer.isError).toBeUndefined()
    expect(worker.started.length).toBe(2)
    expect(worker.memChecks.length).toBe(0)
  } finally {
    Object.assign(LIMITS, saved)
  }
})

test('the pane has one line per job and exactly one detail log, read from the log file of the chosen job', async ($, on) => {
  stubWorld(on)
  const worker = fakeWorkers(on)
  const running = callTool($, { tasks: jobs(3) })
  await until('three workers started', () => worker.started.length === 3)
  worker.release()
  await running
  const pane = async (text: RegExp) => {
    for (let i = 0; i < 100; i++) {
      await $.command.run({ command: 'deepseek-log', args: '', ...PRESENT })
      const ui = await $.ui.mount({ plugin: 'mode', surface: 'desktop', ...PANE })
      if (await ui.find({ type: 'Text', text })) return ui
      await ui.unmount()
    }
    throw new Error(`pane never showed ${text}`)
  }
  const first = await pane(/detail-of-j1/)
  expect(await first.find({ type: 'Text', text: /Protokoll: j1/ })).toBeDefined()
  expect(await first.find({ type: 'Text', text: /detail-of-j2/ })).toBeUndefined()
  expect(await first.find({ type: 'Text', text: /detail-of-j3/ })).toBeUndefined()
  for (const name of ['j1', 'j2', 'j3']) expect(await first.find({ type: 'Button', key: `sel:${name}` })).toBeDefined()
  expect(await first.find({ type: 'Text', text: /^DeepSeek: 0 laufen, 3 fertig, 0 Fehler/ })).toBeDefined()
  await first.press({ key: 'sel:j3' })
  await first.unmount()
  const third = await pane(/detail-of-j3/)
  expect(await third.find({ type: 'Text', text: /Protokoll: j3/ })).toBeDefined()
  expect(await third.find({ type: 'Text', text: /detail-of-j1/ })).toBeUndefined()
  await third.unmount()
})

test('redraws are throttled: many step lines make few redraws, and a state change is not held for 2.5 s', async () => {
  const worker = makeFake({ result: null, code: 0 }, true)
  const { $, state } = handMade$(worker)
  const timers: (() => void)[] = []
  // a clock whose timers fire only when the test lets them
  $.clock.sleep = (ms: number) => {
    worker.sleeps.push(ms)
    return new Promise<void>((resolve) => timers.push(resolve))
  }
  resetBoard()
  const draws = () => state.invalidated.filter((event) => event === 'ui.render').length
  for (let i = 0; i < 50; i++) await requestRender($, false)
  expect(draws()).toBe(1)
  expect(worker.sleeps).toEqual([2500])
  state.t += 2500
  timers.shift()!()
  await settle()
  expect(draws()).toBe(2)
  // a state change right after: booked for 600 ms after the last redraw, not for 2.5 s
  await requestRender($, true)
  expect(worker.sleeps[worker.sleeps.length - 1]).toBe(600)
  expect(draws()).toBe(2)
  state.t += 600
  timers.shift()!()
  await settle()
  expect(draws()).toBe(3)
})

test('the deepseek tool takes tasks, needs only the project, and its text names the limits', async ($, on) => {
  const calls = stubWorld(on, { env: { USERPROFILE: 'C:\\Users\\x' } })
  on('session.start', () => ({ cwd: 'C:\\p' }))
  await $.session.start({ cwd: 'C:\\p', source: 'startup' } as any)
  const registered: any = calls.registered.find((e: any) => e.name === 'deepseek')
  expect(registered.inputSchema.required).toEqual(['project'])
  expect(registered.inputSchema.properties.tasks.type).toBe('array')
  expect(registered.inputSchema.properties.tasks.maxItems).toBe(MAX_TASKS)
  expect(registered.inputSchema.properties.tasks.items.required).toEqual(['task'])
  for (const key of ['name', 'task', 'readonly', 'test_command', 'spec']) expect(registered.inputSchema.properties.tasks.items.properties[key]).toBeDefined()
  expect(registered.description).toContain(`at most ${LIMITS.read} read-only and ${LIMITS.write} write jobs`)
  expect(registered.description).toContain('ONE call')
})

test('the worker gets the DeepSeek level of the mode (-Effort)', async ($, on) => {
  stubWorld(on)
  const worker = fakeWorkers(on)
  await runMode($, 'deepseek max')
  const running = callTool($, { task: 't', readonly: true, name: 'j' })
  worker.release()
  await running
  expect(worker.started[0].join(' ')).toContain('-Effort:max')
})

test('one job keeps the old, full answer', async ($, on) => {
  const calls = stubWorld(on)
  const worker = fakeWorkers(on, { result: 'RESULT: ok | test=skipped | steps=7', code: 0 })
  worker.release()
  const answer: any = await callTool($, { task: 't', readonly: true, name: 'j' })
  expect(answer.isError).toBeUndefined()
  expect(answer.result).toContain('finished (exit code 0)')
  expect(answer.result).toContain('Last lines of its output')
  expect(worker.cleanups.length).toBe(0)
  expect(worker.reapers.length).toBe(1)
  expect(worker.started[0].join(' ')).toContain('-Effort:high')
  expect(worker.started[0].join(' ')).toContain('-TaskFile:')
  expect(Object.values(calls.files).some((text) => text === 't')).toBe(true)
  expect(calls.log.some((line) => line.includes('gestartet'))).toBe(true)
  expect(calls.log.some((line) => line.includes('RESULT: ok'))).toBe(true)
})

test('a partial result (permission denials) is reported as partial, not as finished', async ($, on) => {
  stubWorld(on)
  const worker = fakeWorkers(on, { result: 'RESULT: partial (2 permission denials) | test=pass (exit 0) | steps=7', code: 1 })
  worker.release()
  const answer: any = await callTool($, { task: 't', test_command: 'true', name: 'j' })
  expect(answer.isError).toBe(true)
  expect(answer.result).toContain('PARTIALLY')
})

test('an API error (402) is reported as FAILED with its reason, never as finished', async ($, on) => {
  stubWorld(on)
  const worker = fakeWorkers(on, { result: 'RESULT: error: 402 Insufficient Balance | test=skipped | steps=0', code: 1 })
  worker.release()
  const answer: any = await callTool($, { task: 't', test_command: 'true', name: 'j' })
  expect(answer.isError).toBe(true)
  expect(answer.result).toContain('FAILED (error: 402 Insufficient Balance)')
  expect(answer.result).not.toContain('finished')
})

test('a partial result with an empty answer names its reason', async ($, on) => {
  stubWorld(on)
  const worker = fakeWorkers(on, { result: 'RESULT: partial (empty answer) | test=skipped | steps=2', code: 1 })
  worker.release()
  const answer: any = await callTool($, { task: 't', test_command: 'true', name: 'j' })
  expect(answer.isError).toBe(true)
  expect(answer.result).toContain('PARTIALLY (empty answer; part of the order may be missing)')
})

test('in a batch one failed job does not hide the others, and a worker killed from outside is left to the reaper', async ($, on) => {
  stubWorld(on)
  const worker = fakeWorkers(on, (name) => (name === 'j2' ? { result: null, code: 1 } : name === 'j3' ? { result: 'RESULT: testfail | test=fail (exit 1) | steps=3', code: 1 } : { result: 'RESULT: ok | test=skipped | steps=3', code: 0 }))
  worker.release()
  const answer: any = await callTool($, { tasks: jobs(3) })
  expect(answer.isError).toBe(true)
  expect(answer.result).toContain('1 ok, 2 failed, 0 stopped')
  expect(answer.result).toContain('- j1 [read] finished')
  expect(answer.result).toContain('- j2 [read] deepseek worker ENDED WITHOUT A RESULT')
  expect(answer.result).toContain('- j3 [read] FAILED')
  expect(answer.result).toContain('the reaper removes the worktree')
  expect(worker.cleanups.length).toBe(0)
  expect(worker.reapers.length).toBe(1)
  expect(worker.reapers[0].join(' ')).toContain('-NameList:j1,j2,j3')
})

test('a worker killed from outside (no RESULT line) gives a clear error and leaves the cleaning to the reaper', async ($, on) => {
  stubWorld(on)
  const worker = fakeWorkers(on, { result: null, code: 1 })
  worker.release()
  const answer: any = await callTool($, { task: 't', test_command: 'true', name: 'j' })
  expect(answer.isError).toBe(true)
  expect(answer.result).toContain('ENDED WITHOUT A RESULT')
  expect(worker.cleanups.length).toBe(0)
  expect(worker.reapers.length).toBe(1)
})

test('tool.describe defers the visualize and terminal tools only', async ($, on) => {
  stubWorld(on)
  on('tool.describe', ($: any, e: any) => ({ description: e.description }))
  const viz = await $.tool.describe({ tool: 'mcp__visualize__show_widget', description: 'd', provider: { plugin: 'x', tier: 'user' } })
  expect(viz.isDeferred).toBe(true)
  const term = await $.tool.describe({ tool: 'mcp__terminal__run_in_terminal', description: 'd', provider: { plugin: 'x', tier: 'user' } })
  expect(term.isDeferred).toBe(true)
  const other = await $.tool.describe({ tool: 'Bash', description: 'd', provider: { plugin: 'engine', tier: 'core' } })
  expect(other.isDeferred).toBeUndefined()
})
