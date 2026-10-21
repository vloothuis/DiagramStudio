// Records what the content security policy blocks and what the page tries
// to load, so the spike can report which features reach files or the network.
window.spikeViolations = []
window.spikeErrors = []
document.addEventListener('securitypolicyviolation', (event) => {
  window.spikeViolations.push(`${event.effectiveDirective} ${event.blockedURI}`)
})
window.addEventListener('error', (event) => {
  window.spikeErrors.push(String(event.message || event.target?.src || event.type))
}, true)
