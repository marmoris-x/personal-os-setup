// The values the modus mod keeps with the conversation ($.state, lasts: 'transcript'):
// a rewind takes them back together with the transcript.
declare module 'claude-code' {
  interface PluginState {
    modus: {
      // The chosen mode and its thinking level ('' = the mode's default).
      mode: { mode: string; level: string }
      // The "mode|level" the main agent was last told about (prompt.submit context).
      announced: string
    }
  }
}
