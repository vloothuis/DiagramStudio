// Edit > Find for both editors. A finder keeps the search string and options,
// shows a find bar like the one in TextEdit or Xcode, and drives an editor
// through an adapter. The source editor adapts CodeMirror and the Markdown
// editor adapts ProseMirror, so both behave the same.
//
// The adapter has these functions:
//   showBar(dom), hideBar()   adds the bar to the page or removes it
//   setQuery(query, open)     the query to find; matches are highlighted while the bar is open
//   find(direction, from)     selects the next (1) or previous (-1) match and scrolls to it;
//                             `from` 'start' searches from the start of the selection
//   replace(), replaceAll()   replace the selected match, or every match, as one undo step each
//   status()                  { count, current }: the matches, and the number of the selected one or 0
//   selectedText(), revealSelection(), focus()

// The status text of the bar, such as "2 of 5" or "Not found".
export function findStatus({ count, current }, search) {
  if (!search) return ''
  if (count === 0) return 'Not found'
  if (current > 0) return `${current} of ${count}`
  return count === 1 ? '1 match' : `${count} matches`
}

// The query that the editors search with. Case is ignored by default.
export function createFindQuery() {
  return { search: '', replace: '', caseSensitive: false, wholeWord: false }
}

// Returns the finder of an editor. `onSearchString` gets the search string
// when the user changes it, so the app can share it with other apps.
export function createFinder(editor, { onSearchString = () => {} } = {}) {
  const query = createFindQuery()
  let bar = null
  let open = false
  // The last search string shared with the app, so a string from the app
  // replaces the bar's only when it changed there.
  let shared = null

  const refresh = () => {
    if (!bar) return
    bar.setStatus(findStatus(editor.status(), query.search))
  }
  const setSearch = (search) => {
    query.search = search
    bar?.setSearch(search)
  }
  const apply = () => editor.setQuery({ ...query }, open)
  const share = () => {
    shared = query.search
    onSearchString(query.search)
  }
  // Moves to a match and tells whether there was one.
  const find = (direction, from) => {
    if (!query.search) return false
    const found = editor.find(direction, from)
    refresh()
    return found
  }

  const handlers = {
    // Typing searches as you type, from the start of the selection, so the
    // match grows with the search string.
    input(change) {
      Object.assign(query, change)
      apply()
      if ('search' in change || 'caseSensitive' in change || 'wholeWord' in change) find(1, 'start')
      if ('search' in change) share()
      refresh()
    },
    next() { find(1) },
    previous() { find(-1) },
    replace() {
      if (!query.search) return
      editor.replace()
      refresh()
    },
    replaceAll() {
      if (!query.search) return
      editor.replaceAll()
      refresh()
    },
    close() { hide(true) },
  }

  function show(withReplace) {
    bar ??= createFindBar(query, handlers)
    if (!open) {
      open = true
      editor.showBar(bar.dom)
    }
    bar.showReplace(withReplace)
    apply()
    refresh()
    bar.focusSearch()
  }

  function hide(focusEditor) {
    if (!open) return
    open = false
    apply()
    editor.hideBar()
    if (focusEditor) editor.focus()
  }

  return {
    get isOpen() { return open },
    // Runs a command of the Edit menu's Find submenu. `sharedSearch` is the
    // search string that the app shares with other apps, or null. Returns
    // the search string when the command changed it.
    perform(action, sharedSearch = null) {
      if (typeof sharedSearch === 'string' && sharedSearch !== shared) {
        shared = sharedSearch
        setSearch(sharedSearch)
        apply()
      }
      switch (action) {
        case 'show': show(false); break
        case 'showReplace': show(true); break
        case 'hide': hide(true); break
        case 'next':
        case 'previous':
          if (!query.search) show(false)
          else find(action === 'next' ? 1 : -1)
          break
        case 'useSelection': {
          const text = editor.selectedText()
          if (!text) return null
          setSearch(text)
          apply()
          refresh()
          shared = text
          return text
        }
        case 'jumpToSelection': editor.revealSelection(); break
      }
      return null
    },
    // Updates the status after the editor changed, such as after typing.
    update() { if (open) refresh() },
    // Sets the query again after the editor got a new state, such as new text from the app.
    restore() {
      if (!open) return
      apply()
      refresh()
    },
    // Notes that the editor removed the bar itself.
    detach() { open = false },
  }
}

// The bar's elements. It uses WebKit's standard controls, so it looks like
// a Mac find bar and follows the appearance.
function createFindBar(query, handlers) {
  const element = (tag, properties = {}, children = []) => {
    const node = document.createElement(tag)
    Object.assign(node, properties)
    node.append(...children)
    return node
  }
  const field = (properties) => {
    // Search strings get no spelling checks or smart quotes.
    const input = element('input', { spellcheck: false, autocomplete: 'off', ...properties })
    input.setAttribute('autocorrect', 'off')
    input.setAttribute('autocapitalize', 'off')
    return input
  }
  const button = (text, label, onClick) => {
    const node = element('button', { type: 'button', textContent: text, title: label })
    node.setAttribute('aria-label', label)
    node.addEventListener('click', onClick)
    return node
  }
  const checkbox = (label, checked, onChange) => {
    const input = element('input', { type: 'checkbox', checked })
    input.addEventListener('change', () => onChange(input.checked))
    return { input, label: element('label', {}, [input, ` ${label}`]) }
  }

  const searchField = field({ type: 'search', placeholder: 'Find', value: query.search })
  searchField.setAttribute('aria-label', 'Find')
  // CodeMirror focuses the field with this attribute when the bar is open.
  searchField.setAttribute('main-field', 'true')
  const replaceField = field({ type: 'text', placeholder: 'Replace', value: query.replace })
  replaceField.setAttribute('aria-label', 'Replace')
  const status = element('span', { className: 'find-bar-status' })
  status.setAttribute('aria-live', 'polite')
  const ignoreCase = checkbox('Ignore Case', !query.caseSensitive, checked => handlers.input({ caseSensitive: !checked }))
  const wholeWords = checkbox('Whole Words', query.wholeWord, checked => handlers.input({ wholeWord: checked }))
  const replaceToggle = checkbox('Replace', false, checked => setReplace(checked, true))
  const replaceRow = element('div', { className: 'find-bar-row' }, [
    replaceField,
    button('Replace', 'Replace', handlers.replace),
    button('All', 'Replace All', handlers.replaceAll),
  ])
  const dom = element('div', { className: 'find-bar' }, [
    element('div', { className: 'find-bar-row' }, [
      searchField,
      status,
      element('span', { className: 'find-bar-arrows' }, [
        button('‹', 'Previous Match', handlers.previous),
        button('›', 'Next Match', handlers.next),
      ]),
      ignoreCase.label,
      wholeWords.label,
      replaceToggle.label,
      button('Done', 'Done', handlers.close),
    ]),
    replaceRow,
  ])
  dom.setAttribute('role', 'search')
  dom.setAttribute('aria-label', 'Find bar')

  function setReplace(visible, focus = false) {
    replaceToggle.input.checked = visible
    replaceRow.hidden = !visible
    if (visible && focus) replaceField.focus()
  }

  searchField.addEventListener('input', () => handlers.input({ search: searchField.value }))
  replaceField.addEventListener('input', () => handlers.input({ replace: replaceField.value }))
  // Return finds the next match and ⇧Return the previous one. In the replace
  // field Return replaces, as in TextEdit. Escape closes the bar.
  dom.addEventListener('keydown', (event) => {
    if (event.key === 'Escape') handlers.close()
    else if (event.key === 'Enter' && event.target === searchField) (event.shiftKey ? handlers.previous : handlers.next)()
    else if (event.key === 'Enter' && event.target === replaceField) handlers.replace()
    else return
    event.preventDefault()
    event.stopPropagation()
  })

  return {
    dom,
    setSearch(text) { searchField.value = text },
    setStatus(text) { status.textContent = text },
    showReplace(visible) { setReplace(visible) },
    focusSearch() {
      searchField.focus()
      searchField.select()
    },
  }
}
