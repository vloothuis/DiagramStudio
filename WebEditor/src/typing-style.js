// The typing style of the Markdown editor. ⌘B, ⌘I and the toolbar with no
// selection set the style of the text typed next, as in TextEdit and Pages;
// ProseMirror keeps it as stored marks. ProseMirror drops stored marks on
// any selection change, also when WebKit reports the same cursor again, as
// it can when the window is in front. This keeps the style until the cursor
// really moves or the text changes.
import { Plugin } from '@milkdown/kit/prose/state'

export function typingStylePlugin() {
  return new Plugin({
    appendTransaction(transactions, oldState, state) {
      if (!oldState.storedMarks || state.storedMarks) return null
      if (transactions.some(tr => tr.docChanged || tr.storedMarksSet)) return null
      if (!state.selection.empty || !state.selection.eq(oldState.selection)) return null
      return state.tr.setStoredMarks(oldState.storedMarks)
    },
  })
}
