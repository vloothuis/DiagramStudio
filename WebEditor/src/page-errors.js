// Reports page errors to the app and marks images that did not load. It is
// imported first, so it runs before the editor's modules. The page's content
// security policy allows no inline scripts, so this is not in index.html.
document.addEventListener('error', (event) => {
  if (event.target instanceof HTMLImageElement) {
    event.target.classList.add('image-unavailable')
    event.target.alt = event.target.alt || 'Image unavailable'
  }
}, true)
window.addEventListener('unhandledrejection', (event) => {
  window.webkit?.messageHandlers?.milkdownFailed?.postMessage(`Unhandled editor error: ${event.reason?.stack || event.reason || 'unknown'}`)
})
