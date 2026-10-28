// Shows a diagram in the preview pane. The SVG is shown as an image, so
// nothing in it can run scripts or load other resources. The app calls
// `showDiagram` with new SVG, the zoom and the description that VoiceOver
// reads for the image, and `setZoom` with the zoom; zero fits the diagram
// to the pane. ⌘-scroll zooms and reports the zoom to the app, and Fit
// reports the scale that it shows. The pane
// takes the keyboard focus, so the arrow keys scroll a large diagram.
// Escape tells the app, which closes an expanded diagram.

const viewport = document.getElementById('viewport')
const image = document.getElementById('diagram')
let size = { width: 0, height: 0 }
let fitMode = true
let scale = 1
let objectURL = null

// The diagram's size in CSS pixels, from its viewBox or its width and
// height. The parsed document is inert.
function naturalSize(svg) {
  const root = new DOMParser().parseFromString(svg, 'image/svg+xml').documentElement
  const box = root.viewBox?.baseVal
  const width = box?.width || parseFloat(root.getAttribute('width')) || 0
  const height = box?.height || parseFloat(root.getAttribute('height')) || 0
  return { width, height }
}

window.setZoom = (zoom) => {
  fitMode = zoom === 0
  if (!size.width || !size.height) return
  scale = fitMode ? Math.min((viewport.clientWidth - 28) / size.width, (viewport.clientHeight - 28) / size.height) : zoom
  scale = Math.max(0.1, Math.min(scale, 4))
  // The app's Zoom In and Zoom Out start from the scale that Fit shows.
  if (fitMode) window.webkit?.messageHandlers?.fitScale?.postMessage(scale)
  image.style.width = `${size.width * scale}px`
  image.style.height = `${size.height * scale}px`
}

window.showDiagram = (svg, zoom, description = 'Diagram') => {
  size = naturalSize(svg)
  image.alt = description
  const previous = objectURL
  objectURL = URL.createObjectURL(new Blob([svg], { type: 'image/svg+xml' }))
  image.onload = () => {
    if (!size.width || !size.height) size = { width: image.naturalWidth, height: image.naturalHeight }
    image.hidden = false
    window.setZoom(fitMode ? 0 : scale)
    if (previous) URL.revokeObjectURL(previous)
  }
  image.src = objectURL
  window.setZoom(zoom)
}

window.addEventListener('resize', () => { if (fitMode) window.setZoom(0) })
// A press on the diagram lets the app prepare a drag of it. When WebKit
// starts to drag the image, the app drags the diagram as PNG, PDF and a file.
image.addEventListener('mousedown', (event) => {
  if (event.button === 0) window.webkit?.messageHandlers?.diagramPress?.postMessage(true)
})
image.addEventListener('dragstart', (event) => { event.dataTransfer.effectAllowed = 'copy' })
viewport.addEventListener('wheel', (event) => {
  if (!event.metaKey) return
  event.preventDefault()
  window.setZoom(Math.max(0.1, Math.min(4, scale * (event.deltaY < 0 ? 1.1 : 0.9))))
  window.webkit?.messageHandlers?.zoom?.postMessage(scale)
}, { passive: false })
window.addEventListener('keydown', (event) => {
  if (event.key !== 'Escape' || event.defaultPrevented || event.metaKey || event.ctrlKey || event.altKey) return
  event.preventDefault()
  window.webkit?.messageHandlers?.escape?.postMessage(true)
})
