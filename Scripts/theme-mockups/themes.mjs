// Ten candidate default themes. Each theme has design tokens for light and
// dark; build.mjs turns them into a PlantUML <style> block and a Mermaid
// configuration.
//
// Tokens per appearance:
//   text, muted          label and secondary label colours
//   bg                   diagram background, or null for transparent
//   fill, line           default element fill and border
//   arrow                connector colour
//   accent               start and stop nodes, sequence numbers, spots
//   noteFill, noteLine   notes
//   groupFill, groupLine packages, partitions, clusters, alt groups
//   kinds                optional per element kind: { fill, line, text }
//   gradTo               optional second fill colour for a gradient
// Shared tokens: font, mono, fontSize, radius, stroke, arrowWidth,
// shadow, bold, look (Mermaid look: classic or neo), dash (lifelines).

export const themes = [
  {
    id: 'freeform',
    c4: { person: '#3F72C4', container: '#5B8FE0', component: '#7FA8EA' },
    name: 'Freeform',
    description: 'Soft pastel cards in system tints, one hue per kind of element, like a Freeform board.',
    font: 'system-ui', fontSize: 13, radius: 14, stroke: 1, arrowWidth: 1, shadow: false, look: 'classic',
    light: {
      text: '#1D1D1F', muted: '#6E6E73', bg: null,
      fill: '#EAF3FF', line: '#A9CBF2', arrow: '#8E8E93', accent: '#007AFF',
      noteFill: '#FFF6C7', noteLine: '#EBD77A', groupFill: '#F5F5F7', groupLine: '#D2D2D7',
      kinds: {
        participant: { fill: '#E3F0FF', line: '#A9CBF2' },
        class: { fill: '#F1E9FB', line: '#CDB6EC' },
        activity: { fill: '#E6F6EA', line: '#A8DCB5' },
        component: { fill: '#FFF1DC', line: '#F2C98F' },
        database: { fill: '#FDE7EF', line: '#F0B1C8' },
      },
    },
    dark: {
      text: '#F5F5F7', muted: '#A1A1A6', bg: null,
      fill: '#1D3350', line: '#3D6597', arrow: '#8E8E93', accent: '#0A84FF',
      noteFill: '#3D3618', noteLine: '#7D6E2A', groupFill: '#262628', groupLine: '#48484A',
      kinds: {
        participant: { fill: '#1D3350', line: '#3D6597' },
        class: { fill: '#33284A', line: '#6A55A0' },
        activity: { fill: '#1E3A28', line: '#3F7A52' },
        component: { fill: '#40301A', line: '#8A6730' },
        database: { fill: '#45222F', line: '#8F4762' },
      },
    },
  },
  {
    id: 'notes',
    c4: { person: '#7D6230', container: '#A88438', external: '#8C8578', arrow: '#9C9486', boundary: '#9C9486' },
    name: 'Notes',
    description: 'Warm paper neutrals with a Notes-yellow accent; quiet and readable.',
    font: 'system-ui', fontSize: 13, radius: 10, stroke: 1, arrowWidth: 1, shadow: false, look: 'classic',
    light: {
      text: '#2B2A27', muted: '#7A746A', bg: null,
      fill: '#FFFDF7', line: '#DDD5C3', arrow: '#9C9486', accent: '#D9A400',
      noteFill: '#FFF3B0', noteLine: '#E8CF5E', groupFill: '#F8F4EA', groupLine: '#E3DCCB',
      kinds: { participant: { fill: '#FBF5E6', line: '#D9CFB8' } },
    },
    dark: {
      text: '#ECE7DC', muted: '#A39C8E', bg: null,
      fill: '#2C2A26', line: '#4D483F', arrow: '#8A8378', accent: '#FFCC33',
      noteFill: '#4A3F12', noteLine: '#8A7522', groupFill: '#252320', groupLine: '#3E3A33',
      kinds: { participant: { fill: '#34312B', line: '#575146' } },
    },
  },
  {
    id: 'graphite',
    c4: { person: '#3A3A3C', container: '#636366', external: '#8E8E93' },
    name: 'Graphite',
    description: 'Monochrome system greys with hairline borders; the colour comes only from your own styling.',
    font: 'system-ui', fontSize: 13, radius: 8, stroke: 0.75, arrowWidth: 0.75, shadow: false, look: 'classic',
    light: {
      text: '#1D1D1F', muted: '#6E6E73', bg: null,
      fill: '#FFFFFF', line: '#C7C7CC', arrow: '#636366', accent: '#3A3A3C',
      noteFill: '#F2F2F7', noteLine: '#D1D1D6', groupFill: '#FAFAFC', groupLine: '#D1D1D6',
      kinds: { participant: { fill: '#F2F2F7', line: '#C7C7CC' } },
    },
    dark: {
      text: '#F5F5F7', muted: '#98989D', bg: null,
      fill: '#2C2C2E', line: '#48484A', arrow: '#8E8E93', accent: '#D1D1D6',
      noteFill: '#3A3A3C', noteLine: '#545458', groupFill: '#242426', groupLine: '#3A3A3C',
      kinds: { participant: { fill: '#3A3A3C', line: '#545458' } },
    },
  },
  {
    id: 'accent',
    c4: { person: '#0058D0', container: '#007AFF' },
    name: 'Accent',
    description: 'Neutral boxes tinted with the system accent colour (blue here), with solid accent headers.',
    font: 'system-ui', fontSize: 13, radius: 10, stroke: 1, arrowWidth: 1, shadow: false, look: 'classic',
    light: {
      text: '#1D1D1F', muted: '#6E6E73', bg: null,
      fill: '#EEF5FF', line: '#A6C8FF', arrow: '#3478F6', accent: '#007AFF',
      noteFill: '#F2F2F7', noteLine: '#D1D1D6', groupFill: '#F7FAFF', groupLine: '#C4DBFF',
      kinds: { participant: { fill: '#007AFF', line: '#007AFF', text: '#FFFFFF' } },
    },
    dark: {
      text: '#F5F5F7', muted: '#A1A1A6', bg: null,
      fill: '#13294A', line: '#2D5F9E', arrow: '#4C9AFF', accent: '#0A84FF',
      noteFill: '#2C2C2E', noteLine: '#48484A', groupFill: '#141C27', groupLine: '#24456E',
      kinds: { participant: { fill: '#0A84FF', line: '#0A84FF', text: '#FFFFFF' } },
    },
  },
  {
    id: 'glass',
    c4: { person: '#3A6FD8', container: '#5B8DEF' },
    name: 'Glass',
    description: 'Liquid Glass inspired: large radii, pale cool fills, and in Mermaid the neo look with gradient borders and soft shadows. PlantUML gets flat fills, because its browser build draws no gradients or shadows.',
    font: 'system-ui', fontSize: 13, radius: 16, stroke: 1, arrowWidth: 1, shadow: true, look: 'neo',
    light: {
      text: '#1D1D1F', muted: '#6E6E73', bg: null,
      fill: '#FFFFFF', gradTo: '#E9EEF6', line: '#D3D9E3', arrow: '#8E8E93', accent: '#007AFF',
      noteFill: '#FBF9FF', noteGradTo: '#ECE6FA', noteLine: '#DCD3F5', groupFill: '#F6F8FB', groupLine: '#E1E5EC',
    },
    dark: {
      text: '#F5F5F7', muted: '#A1A1A6', bg: null,
      fill: '#404046', gradTo: '#2A2A2F', line: '#5A5A61', arrow: '#98989D', accent: '#0A84FF',
      noteFill: '#3D3852', noteGradTo: '#2B283A', noteLine: '#5A5377', groupFill: '#232326', groupLine: '#3A3A3F',
    },
  },
  {
    id: 'keynote',
    c4: { person: '#0040DD', container: '#0071E3', component: '#5856D6', external: '#6E6E73' },
    name: 'Keynote',
    description: 'Bold solid fills in deep system colours with white semibold text and 2 pt lines, for slides.',
    font: 'system-ui', fontSize: 14, radius: 12, stroke: 2, arrowWidth: 2, shadow: false, bold: true, look: 'classic',
    light: {
      text: '#1D1D1F', muted: '#3A3A3C', bg: null,
      fill: '#0071E3', line: '#0071E3', arrow: '#1D1D1F', accent: '#1D1D1F',
      noteFill: '#FFD60A', noteLine: '#FFD60A', groupFill: '#F2F2F7', groupLine: '#3A3A3C',
      kinds: {
        participant: { fill: '#0071E3', line: '#0071E3', text: '#FFFFFF' },
        class: { fill: '#5856D6', line: '#5856D6', text: '#FFFFFF' },
        activity: { fill: '#0071E3', line: '#0071E3', text: '#FFFFFF' },
        component: { fill: '#C93400', line: '#C93400', text: '#FFFFFF' },
        database: { fill: '#248A3D', line: '#248A3D', text: '#FFFFFF' },
      },
      fillText: '#FFFFFF',
    },
    dark: {
      text: '#F5F5F7', muted: '#D1D1D6', bg: null,
      fill: '#0A84FF', line: '#0A84FF', arrow: '#F5F5F7', accent: '#F5F5F7',
      noteFill: '#FFD60A', noteLine: '#FFD60A', groupFill: '#2C2C2E', groupLine: '#8E8E93',
      kinds: {
        participant: { fill: '#0A84FF', line: '#0A84FF', text: '#FFFFFF' },
        class: { fill: '#5E5CE6', line: '#5E5CE6', text: '#FFFFFF' },
        activity: { fill: '#0A84FF', line: '#0A84FF', text: '#FFFFFF' },
        component: { fill: '#E8590C', line: '#E8590C', text: '#FFFFFF' },
        database: { fill: '#28A745', line: '#28A745', text: '#FFFFFF' },
      },
      fillText: '#FFFFFF', noteText: '#1D1D1F',
    },
  },
  {
    id: 'xcode',
    c4: { person: '#9B2393', container: '#0F68A0', component: '#3E8087', external: '#6C7986' },
    name: 'Xcode',
    description: 'SF Mono-style system monospace with Xcode syntax colours as borders; technical and compact.',
    font: 'ui-monospace', mono: true, fontSize: 12, radius: 4, stroke: 1, arrowWidth: 1, shadow: false, look: 'classic',
    light: {
      text: '#262626', muted: '#5D6C79', bg: null,
      fill: '#FFFFFF', line: '#C9C9CF', arrow: '#262626', accent: '#AD3DA4',
      noteFill: '#F5F5F5', noteLine: '#C9C9CF', groupFill: '#FAFAFA', groupLine: '#C9C9CF',
      kinds: {
        participant: { fill: '#F8F0F8', line: '#AD3DA4' },
        class: { fill: '#F4EFFA', line: '#703DAA' },
        activity: { fill: '#EEF5FA', line: '#0F68A0' },
        component: { fill: '#EDF6F5', line: '#3E8087' },
        database: { fill: '#FBEFEC', line: '#D12F1B' },
      },
    },
    dark: {
      text: '#DFDFE0', muted: '#7F8C98', bg: null,
      fill: '#292A30', line: '#414453', arrow: '#DFDFE0', accent: '#FC5FA3',
      noteFill: '#2F3037', noteLine: '#53606E', groupFill: '#232429', groupLine: '#414453',
      kinds: {
        participant: { fill: '#352838', line: '#FC5FA3' },
        class: { fill: '#2D2A3D', line: '#D0A8FF' },
        activity: { fill: '#1F2E3B', line: '#5DD8FF' },
        component: { fill: '#1F3330', line: '#67B7A4' },
        database: { fill: '#3B2523', line: '#FC6A5D' },
      },
    },
  },
  {
    id: 'contrast',
    c4: { person: '#000000', container: '#0040DD', external: '#3A3A3C', arrow: '#6E6E73', boundary: '#6E6E73' },
    name: 'Increased Contrast',
    description: 'Black on white (white on black in dark), 2 pt borders, bold labels; meets WCAG AAA text contrast.',
    font: 'system-ui', fontSize: 14, radius: 6, stroke: 2, arrowWidth: 1.5, shadow: false, bold: true, look: 'classic',
    light: {
      text: '#000000', muted: '#1D1D1F', bg: null,
      fill: '#FFFFFF', line: '#000000', arrow: '#000000', accent: '#000000',
      noteFill: '#FFF1A8', noteLine: '#000000', groupFill: '#FFFFFF', groupLine: '#000000',
    },
    dark: {
      text: '#FFFFFF', muted: '#F2F2F7', bg: null,
      fill: '#000000', line: '#FFFFFF', arrow: '#FFFFFF', accent: '#FFFFFF',
      noteFill: '#3D3300', noteLine: '#FFFFFF', groupFill: '#000000', groupLine: '#FFFFFF',
    },
  },
  {
    id: 'blueprint',
    c4: { person: '#1F5FA8', container: '#2F6DB5', external: '#5F7FA6', arrow: '#6E9BD0', boundary: '#6E9BD0' },
    name: 'Blueprint',
    description: 'Line drawing on blueprint paper in monospace; pale paper in light, deep navy in dark.',
    font: 'ui-monospace', mono: true, fontSize: 12, radius: 2, stroke: 1, arrowWidth: 1, shadow: false, look: 'classic',
    light: {
      text: '#1B4F8A', muted: '#3F6FA6', bg: '#EAF2FB',
      fill: '#F4F8FD', line: '#2F6DB5', arrow: '#2F6DB5', accent: '#2F6DB5',
      noteFill: '#EAF2FB', noteLine: '#2F6DB5', groupFill: '#E1ECF8', groupLine: '#6E9BD0',
    },
    dark: {
      text: '#E6F0FB', muted: '#B5CFEE', bg: '#0F3057',
      fill: '#143A66', line: '#A9CBF2', arrow: '#A9CBF2', accent: '#E6F0FB',
      noteFill: '#0F3057', noteLine: '#A9CBF2', groupFill: '#11355F', groupLine: '#5F95D3',
    },
  },
  {
    id: 'playground',
    c4: { person: '#C93400', container: '#5856D6', component: '#00857D', external: '#8E8E93' },
    name: 'Playground',
    description: 'Wildcard: SF Pro Rounded, pill-shaped boxes and bright system colour outlines, like Swift Playgrounds.',
    font: 'ui-rounded', fontSize: 14, radius: 22, stroke: 2, arrowWidth: 1.5, shadow: false, look: 'classic',
    light: {
      text: '#1D1D1F', muted: '#636366', bg: null,
      fill: '#E2F1FF', line: '#007AFF', arrow: '#3A3A3C', accent: '#FF9500',
      noteFill: '#FFF7CC', noteLine: '#FFCC00', groupFill: '#F7F7FA', groupLine: '#D1D1D6',
      kinds: {
        participant: { fill: '#FFE9D6', line: '#FF9500' },
        class: { fill: '#E9E7FF', line: '#5856D6' },
        activity: { fill: '#DDF7F4', line: '#00C7BE' },
        component: { fill: '#FFE3EA', line: '#FF2D55' },
        database: { fill: '#E2F1FF', line: '#007AFF' },
      },
    },
    dark: {
      text: '#F5F5F7', muted: '#AEAEB2', bg: null,
      fill: '#10304F', line: '#0A84FF', arrow: '#C7C7CC', accent: '#FF9F0A',
      noteFill: '#3D3510', noteLine: '#FFD60A', groupFill: '#232325', groupLine: '#48484A',
      kinds: {
        participant: { fill: '#3D2A14', line: '#FF9F0A' },
        class: { fill: '#25234A', line: '#5E5CE6' },
        activity: { fill: '#103C39', line: '#63E6E2' },
        component: { fill: '#45172A', line: '#FF375F' },
        database: { fill: '#10304F', line: '#0A84FF' },
      },
    },
  },
]
