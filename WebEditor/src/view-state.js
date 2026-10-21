// Helpers that keep an editor's place across a relaunch. The editor reports
// its scroll position and selection to the app, which keeps them with the
// window's restored state. After a relaunch the app sends them back.

// Returns a view state from a parsed value, with the selection inside a
// document of `size` positions, or null when the value is not a view state.
export function normalizeViewState(value, size) {
  if (!value || typeof value !== 'object') return null
  const number = (item) => (Number.isFinite(item) ? item : 0)
  const clamp = (position) => Math.max(0, Math.min(Math.round(number(position)), size))
  return { scrollTop: Math.max(0, number(value.scrollTop)), anchor: clamp(value.anchor), head: clamp(value.head) }
}

// Returns a function that reports the view state once scrolling or typing
// pauses for `delay` milliseconds. A state equal to the last report is not
// reported again.
export function createViewStateReporter(read, report, delay = 250, schedule = setTimeout, cancel = clearTimeout) {
  let timer
  let reported
  return () => {
    cancel(timer)
    timer = schedule(() => {
      const state = read()
      if (!state) return
      const json = JSON.stringify(state)
      if (json === reported) return
      reported = json
      report(json)
    }, delay)
  }
}

// Scrolls `scroller` to `scrollTop`. Diagrams load after the text and change
// the height of the page, so the position is set again as images load, until
// the user scrolls, types or clicks, or a few seconds have passed. An editor
// may also measure its lines after the first layout, which changes the
// height too, so the position is set again while the height changes.
// Image load events do not reach the window, so the document listens.
export function holdScrollPosition(scroller, scrollTop, target = document) {
  let stopped = false
  const apply = () => { if (!stopped) scroller.scrollTop = scrollTop }
  const inputs = ['wheel', 'keydown', 'mousedown']
  const stop = () => {
    stopped = true
    target.removeEventListener('load', apply, true)
    for (const name of inputs) target.removeEventListener(name, stop, true)
  }
  target.addEventListener('load', apply, true)
  for (const name of inputs) target.addEventListener(name, stop, true)
  setTimeout(stop, 4000)
  apply()
  requestAnimationFrame(apply)
  // Timers, not animation frames, as a window in the background may get no
  // frames.
  let height = scroller.scrollHeight
  const watch = () => {
    if (stopped) return
    if (scroller.scrollHeight !== height || scroller.scrollTop !== scrollTop) {
      height = scroller.scrollHeight
      apply()
    }
    setTimeout(watch, 50)
  }
  setTimeout(watch, 50)
}
