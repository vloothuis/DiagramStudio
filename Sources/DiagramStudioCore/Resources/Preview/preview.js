// Shows a diagram in the preview pane. The SVG is shown as an image, so
// nothing in it can run scripts or load other resources. The image gets the
// width and height of the zoom, so WebKit draws the SVG at that scale and it
// stays sharp.
//
// The app calls `showDiagram` with new SVG, the zoom, the description that
// VoiceOver reads for the image and the scroll position to start at, and
// `setZoom` with a zoom from the View menu; zero fits the diagram to the
// pane. The app's pinch and smart zoom call `zoomAt` and `smartZoom` with the
// pointer's place. ⌘-scroll zooms around the pointer too. The page reports
// each zoom that it makes itself, the scale that Fit shows and the scroll
// position. A diagram larger than the pane scrolls; a smaller one is centred.
// The pane takes the keyboard focus, so the arrow keys and Page Up and Page
// Down scroll. Hold Space, or press on the empty space around the diagram,
// and drag to move a zoomed diagram; a drag of the diagram itself still
// drags it to other apps. Escape tells the app, which closes an expanded
// diagram. A click on the diagram tells the app where, so it can show the
// clicked element in the source.

const viewport = document.getElementById('viewport')
const image = document.getElementById('diagram')
// Keep these in step with `PreviewZoom.range` in the app.
const minimumZoom = 0.05
const maximumZoom = 8
// The space that Fit leaves around the diagram: the stage's padding and a little more.
const fitMargin = 28
const reducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)')
let size = { width: 0, height: 0 }
let fitMode = true
let scale = 1
let fitScale = 1
let objectURL = null
let shownOnce = false
let animation = null
let spaceDown = false
let pan = null

const post = (name, value) => window.webkit?.messageHandlers?.[name]?.postMessage(value)

// The diagram's size in CSS pixels, from its viewBox or its width and
// height. The parsed document is inert.
function naturalSize(svg) {
  const root = new DOMParser().parseFromString(svg, 'image/svg+xml').documentElement
  const box = root.viewBox?.baseVal
  const width = box?.width || parseFloat(root.getAttribute('width')) || 0
  const height = box?.height || parseFloat(root.getAttribute('height')) || 0
  return { width, height }
}

// The scale that shows the whole diagram in the pane. It uses the pane's
// full size, because a fitted diagram needs no scroll bars.
function computeFitScale() {
  if (!size.width || !size.height) return 1
  const scale = Math.min((viewport.offsetWidth - fitMargin) / size.width, (viewport.offsetHeight - fitMargin) / size.height)
  return Math.max(0.01, Math.min(maximumZoom, scale))
}

// A pinch can zoom out to Fit when Fit is below the smallest zoom.
const clampZoom = (zoom) => Math.min(maximumZoom, Math.max(Math.min(minimumZoom, fitScale), zoom))

function canPan() {
  return viewport.scrollWidth > viewport.clientWidth + 1 || viewport.scrollHeight > viewport.clientHeight + 1
}

function updateCursor() {
  viewport.classList.toggle('can-pan', canPan())
  viewport.classList.toggle('space', spaceDown)
}

// Pins the part of the diagram under `anchor`, a point in the pane, as
// fractions of the diagram's width and height.
function pin(anchor) {
  const box = image.getBoundingClientRect()
  if (!box.width || !box.height) return null
  return { anchor, x: (anchor.x - box.left) / box.width, y: (anchor.y - box.top) / box.height }
}

// Draws the diagram at `next`. With a pin, the pinned part of the diagram
// stays under its point; the browser keeps the scroll position within the
// content, and the stage centres a diagram that is smaller than the pane.
// A glide keeps the pin of its start, so rounding does not add up.
function applyScale(next, pinned) {
  scale = next
  // A fitted diagram needs no scroll bars. Without this, scroll bars that
  // show at all times could stay and take the room that Fit counted on.
  viewport.classList.toggle('fitted', fitMode && scale <= fitScale + 0.0001)
  image.style.width = `${size.width * scale}px`
  image.style.height = `${size.height * scale}px`
  if (pinned) {
    const after = image.getBoundingClientRect()
    viewport.scrollLeft += after.left + pinned.x * after.width - pinned.anchor.x
    viewport.scrollTop += after.top + pinned.y * after.height - pinned.anchor.y
  }
  updateCursor()
}

// Works out Fit again, as after a new diagram or a change of the pane's
// size, and draws the diagram at the zoom.
function layout() {
  if (!size.width || !size.height) return
  const fit = computeFitScale()
  if (fit !== fitScale) {
    fitScale = fit
    // The app's Zoom In and Zoom Out start from the scale that Fit shows.
    post('fitScale', fitScale)
  }
  if (!animation) applyScale(fitMode ? fitScale : clampZoom(scale))
}

function centre() {
  const box = viewport.getBoundingClientRect()
  return { x: box.left + viewport.clientWidth / 2, y: box.top + viewport.clientHeight / 2 }
}

function finishAnimation() {
  if (!animation) return
  const { target, pinned, frame, timer } = animation
  cancelAnimationFrame(frame)
  clearTimeout(timer)
  animation = null
  applyScale(target, pinned)
}

// Zooms to `target` around `anchor`. The zoom glides for a moment, unless
// Reduce Motion is on or the diagram has not shown yet. A timer ends the
// glide when WebKit pauses animation frames, as in a hidden window.
function zoomTo(target, anchor) {
  finishAnimation()
  const from = scale
  const pinned = pin(anchor)
  if (reducedMotion.matches || image.hidden || !shownOnce || Math.abs(target - from) < 0.0001) {
    applyScale(target, pinned)
    return
  }
  const duration = 160
  const start = performance.now()
  const step = (now) => {
    if (!animation) return
    const t = Math.min(1, (now - start) / duration)
    const eased = 1 - Math.pow(1 - t, 3)
    if (t >= 1) return finishAnimation()
    applyScale(from * Math.pow(target / from, eased), pinned)
    animation.frame = requestAnimationFrame(step)
  }
  animation = { target, pinned, frame: requestAnimationFrame(step), timer: setTimeout(finishAnimation, duration + 100) }
}

function report() {
  post('zoom', fitMode ? 0 : animation?.target ?? scale)
}

// From the app's View menu and zoom buttons: zooms around the middle of the pane.
window.setZoom = (zoom) => {
  const wasFit = fitMode
  fitMode = zoom === 0
  if (!size.width || !size.height) {
    if (!fitMode) scale = zoom
    return
  }
  fitScale = computeFitScale()
  const target = fitMode ? fitScale : clampZoom(zoom)
  if (wasFit === fitMode && Math.abs(target - (animation?.target ?? scale)) < 0.0001) return
  zoomTo(target, centre())
}

// A pinch or ⌘-scroll: multiplies the zoom by `factor` around the point
// (x, y) of the pane, and reports the new zoom.
window.zoomAt = (factor, x, y) => {
  if (!size.width || !size.height || !(factor > 0)) return
  finishAnimation()
  fitMode = false
  applyScale(clampZoom(scale * factor), pin({ x, y }))
  report()
}

// A two-finger double tap: from Fit to actual size at the point, and from
// any other zoom back to Fit. A diagram that Fit shows at actual size
// goes to 200%.
window.smartZoom = (x, y) => {
  if (!size.width || !size.height) return
  if (fitMode || Math.abs(scale - fitScale) < 0.01) {
    fitMode = false
    zoomTo(Math.abs(fitScale - 1) < 0.01 ? 2 : 1, { x, y })
  } else {
    fitMode = true
    zoomTo(fitScale, { x, y })
  }
  report()
}

// The zoom and scroll state, for tests and the debug server.
window.previewState = () => {
  const box = viewport.getBoundingClientRect()
  const shown = image.getBoundingClientRect()
  return {
    fit: fitMode, scale: animation?.target ?? scale, fitScale,
    scrollX: viewport.scrollLeft, scrollY: viewport.scrollTop,
    maxScrollX: viewport.scrollWidth - viewport.clientWidth, maxScrollY: viewport.scrollHeight - viewport.clientHeight,
    viewportWidth: viewport.clientWidth, viewportHeight: viewport.clientHeight,
    imageX: shown.left - box.left, imageY: shown.top - box.top, imageWidth: shown.width, imageHeight: shown.height,
    canPan: canPan(), animating: animation !== null,
  }
}

// A new render keeps the zoom and the scroll position. `scroll` is where a
// new preview starts, as after an error, when the app made a new pane.
window.showDiagram = (svg, zoom, description = 'Diagram', scroll = null) => {
  size = naturalSize(svg)
  image.alt = description
  fitMode = zoom === 0
  if (!fitMode) scale = zoom
  const previous = objectURL
  objectURL = URL.createObjectURL(new Blob([svg], { type: 'image/svg+xml' }))
  const first = !shownOnce
  image.onload = () => {
    if (!size.width || !size.height) size = { width: image.naturalWidth, height: image.naturalHeight }
    image.hidden = false
    layout()
    if (first && scroll) viewport.scrollTo(scroll.x, scroll.y)
    shownOnce = true
    if (previous) URL.revokeObjectURL(previous)
  }
  image.src = objectURL
  layout()
  if (first && scroll) viewport.scrollTo(scroll.x, scroll.y)
}

window.addEventListener('resize', layout)

// The app keeps the scroll position, for a new pane after an error.
let scrollTimer = 0
viewport.addEventListener('scroll', () => {
  clearTimeout(scrollTimer)
  scrollTimer = setTimeout(() => post('scroll', [viewport.scrollLeft, viewport.scrollTop]), 150)
})

// A press on the diagram lets the app prepare a drag of it. When WebKit
// starts to drag the image, the app drags the diagram as PNG, PDF and a file.
image.addEventListener('mousedown', (event) => {
  if (event.button === 0) post('diagramPress', true)
})
image.addEventListener('dragstart', (event) => { event.dataTransfer.effectAllowed = 'copy' })

// A plain click on the diagram asks the app to show the clicked element in
// the source. The page reports the point as a fraction of the diagram; the
// app finds the element. A drag, a drag with Space held and a click with a
// modifier key do not count.
image.addEventListener('click', (event) => {
  if (event.button !== 0 || spaceDown || event.metaKey || event.ctrlKey || event.altKey || event.shiftKey) return
  const box = image.getBoundingClientRect()
  if (!box.width || !box.height) return
  post('diagramClick', { x: (event.clientX - box.left) / box.width, y: (event.clientY - box.top) / box.height })
})

// A double-click on the diagram asks the app to rename the element there.
// It also reports the point in the page, where the app shows the field.
image.addEventListener('dblclick', (event) => {
  if (event.button !== 0 || spaceDown || event.metaKey || event.ctrlKey || event.altKey || event.shiftKey) return
  const box = image.getBoundingClientRect()
  if (!box.width || !box.height) return
  post('diagramDoubleClick', { x: (event.clientX - box.left) / box.width, y: (event.clientY - box.top) / box.height, pageX: event.clientX, pageY: event.clientY })
})

// Moving a zoomed diagram: a drag with Space held, or a drag that starts on
// the empty space around the diagram. Presses on the scroll bars are left alone.
viewport.addEventListener('mousedown', (event) => {
  if (event.button !== 0 || !canPan() || (event.target === image && !spaceDown)) return
  const box = viewport.getBoundingClientRect()
  if (event.clientX - box.left >= viewport.clientWidth || event.clientY - box.top >= viewport.clientHeight) return
  event.preventDefault()
  event.stopPropagation()
  viewport.focus({ preventScroll: true })
  pan = { x: event.clientX, y: event.clientY, left: viewport.scrollLeft, top: viewport.scrollTop }
  viewport.classList.add('panning')
}, true)
window.addEventListener('mousemove', (event) => {
  if (!pan) return
  viewport.scrollLeft = pan.left - (event.clientX - pan.x)
  viewport.scrollTop = pan.top - (event.clientY - pan.y)
})
window.addEventListener('mouseup', () => {
  pan = null
  viewport.classList.remove('panning')
})

viewport.addEventListener('wheel', (event) => {
  if (!event.metaKey) return
  event.preventDefault()
  window.zoomAt(Math.exp(-Math.max(-50, Math.min(50, event.deltaY)) * 0.01), event.clientX, event.clientY)
}, { passive: false })

window.addEventListener('keydown', (event) => {
  if (event.metaKey || event.ctrlKey || event.altKey) return
  // Space shows the open hand; it does not scroll a page down.
  if (event.key === ' ') {
    event.preventDefault()
    if (!spaceDown) {
      spaceDown = true
      updateCursor()
    }
    return
  }
  if (event.key !== 'Escape' || event.defaultPrevented) return
  event.preventDefault()
  post('escape', true)
})
window.addEventListener('keyup', (event) => {
  if (event.key !== ' ') return
  spaceDown = false
  updateCursor()
})
window.addEventListener('blur', () => {
  spaceDown = false
  updateCursor()
})
