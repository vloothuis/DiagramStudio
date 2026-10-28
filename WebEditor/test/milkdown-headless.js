// Milkdown's own Markdown parser and serializer, with the CommonMark and GFM
// presets that the editor uses, but without an editor view, for tests in
// Node. Milkdown's timers use the window's events, and ProseMirror reads the
// document when it loads, so this gives Node the few parts they use. The
// editor view never starts: its timer fails at once.
const events = new EventTarget()
globalThis.document ??= { body: {}, documentElement: { style: {} } }
globalThis.addEventListener ??= events.addEventListener.bind(events)
globalThis.removeEventListener ??= events.removeEventListener.bind(events)
globalThis.dispatchEvent ??= events.dispatchEvent.bind(events)

const { Editor, editorViewTimerCtx, SerializerReady, parserCtx, remarkCtx, serializerCtx, schemaCtx } = await import('@milkdown/kit/core')
const { createTimer } = await import('@milkdown/kit/ctx')
const { commonmark } = await import('@milkdown/kit/preset/commonmark')
const { gfm } = await import('@milkdown/kit/preset/gfm')

let ready
// The schema, the remark processor, `parse` (Markdown to a document) and `serialize` (a document
// to Markdown) of the Markdown editor.
export function milkdown() {
  ready ??= new Promise((resolve) => {
    const noView = createTimer('NoEditorView', 1)
    const editor = Editor.make().use(commonmark).use(gfm).use((ctx) => {
      ctx.record(noView)
      ctx.update(editorViewTimerCtx, timers => [...timers, noView])
      return async () => {
        await ctx.wait(SerializerReady)
        resolve({ schema: ctx.get(schemaCtx), remark: ctx.get(remarkCtx), parse: ctx.get(parserCtx), serialize: ctx.get(serializerCtx) })
      }
    })
    editor.create().catch(() => {})
  })
  return ready
}
