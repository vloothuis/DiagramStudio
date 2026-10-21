// What VoiceOver reads for the diagram cards of the Markdown editor. A card
// is a button that opens the diagram in the inspector. Its image has no text
// that VoiceOver can read, so the app describes the diagram from its source
// and sends the description with the render: `label` is the title or the
// kind, and `text` adds the kind and the first names, such as "Checkout,
// PlantUML sequence diagram with Customer and Shop".

// The name of a card before the app has described it.
export function fallbackDiagramLabel(language) {
  return language === 'mermaid' ? 'Mermaid diagram' : 'PlantUML diagram'
}

// The name of a card: the description, or the label with the failure.
export function diagramCardLabel(description, failed) {
  return failed ? `${description.label}, could not be rendered` : description.text
}

// The name of a card with no source yet, and the text that it shows.
export function emptyDiagramLabel(language) {
  return `Empty ${fallbackDiagramLabel(language)}`
}
export function emptyDiagramText(language) {
  return `${emptyDiagramLabel(language)}. Click to edit.`
}

// The id of the hidden text that tells what a card does.
export const diagramCardHintID = 'diagram-card-hint'
export const diagramCardHint = 'Opens the diagram source in the inspector.'
