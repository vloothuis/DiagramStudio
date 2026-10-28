// The sample diagrams. Every theme renders the same ones.
// PlantUML samples have no @startuml line; build.mjs adds it with the theme.

export const plantuml = [
  {
    id: 'sequence',
    name: 'Sequence',
    source: `title Sign in
actor User
participant "Mac app" as App
participant "Auth service" as Auth
database Keychain
User -> App: Enter password
activate App
App -> Auth: POST /session
alt valid password
  Auth --> App: token
  App -> Keychain: Store token
else wrong password
  Auth --> App: 401
  App --> User: Show error
end
note right of Auth: Rate limited\\nto 5 per minute
App --> User: Signed in
deactivate App`,
  },
  {
    id: 'class',
    name: 'Class',
    source: `interface Renderer {
  +render(source: String) : SVG
}
abstract class Engine {
  #timeout : Duration
  +start()
  +stop()
}
class PlantUMLEngine
class MermaidEngine {
  -webView : WKWebView
}
class RenderCache {
  -limit : Int
  +lookup(key: Key) : SVG?
}
enum Appearance {
  light
  dark
}
Renderer <|.. Engine
Engine <|-- PlantUMLEngine
Engine <|-- MermaidEngine
Engine o-- RenderCache : uses
Engine --> Appearance
note bottom of RenderCache : Least recently\\nused goes first`,
  },
  {
    id: 'activity',
    name: 'Activity',
    source: `start
:Open document;
if (Cached?) then (yes)
  :Show cached SVG;
else (no)
  partition Render {
    :Parse source;
    :Lay out diagram;
  }
  :Store in cache;
endif
:Show preview;
stop`,
  },
  {
    id: 'component',
    name: 'Component',
    source: `package "Diagram Studio" {
  [Editor] as E
  [Preview] as P
  component Engines {
    [PlantUML]
    [Mermaid]
  }
}
database "Render cache" as C
cloud "iCloud Drive" as D
interface "Quick Look" as Q
E --> P
P --> Engines
Engines ..> C : read and write
E --> D
Q - P`,
  },
  {
    id: 'c4',
    name: 'C4 container',
    source: `!include <C4/C4_Container>
Person(user, "Writer", "Edits diagrams")
System_Boundary(app, "Diagram Studio") {
  Container(editor, "Editor", "SwiftUI", "Edits Markdown and diagrams")
  Container(engines, "Engines", "WebKit", "Renders PlantUML and Mermaid")
  ContainerDb(cache, "Render cache", "Files", "Stores SVGs")
}
System_Ext(ql, "Quick Look", "Finder previews")
Rel(user, editor, "Writes")
Rel(editor, engines, "Renders with")
Rel(engines, cache, "Reads and writes")
Rel(ql, cache, "Reads")`,
  },
]

export const mermaid = [
  {
    id: 'flowchart',
    name: 'Flowchart',
    source: `flowchart LR
  A([Open file]) --> B{Cached?}
  B -- yes --> C[Show SVG]
  B -- no --> D[Render]
  subgraph Engines
    D --> E[(Cache)]
  end
  E --> C`,
  },
  {
    id: 'sequence',
    name: 'Sequence',
    source: `sequenceDiagram
  actor U as User
  participant A as App
  participant S as Server
  U->>A: Save
  A->>+S: Upload
  alt success
    S-->>A: 200 OK
  else failure
    S-->>-A: Error
  end
  Note over A,S: Retries 3 times
  A-->>U: Saved`,
  },
  {
    id: 'state',
    name: 'State',
    source: `stateDiagram-v2
  [*] --> Idle
  Idle --> Rendering : edit
  state Rendering {
    [*] --> Parse
    Parse --> Layout
  }
  Rendering --> Ready : done
  Rendering --> Failed : error
  Failed --> Rendering : retry
  Ready --> [*]`,
  },
  {
    id: 'class',
    name: 'Class',
    source: `classDiagram
  class Engine {
    <<abstract>>
    +Duration timeout
    +render(source) SVG
  }
  class PlantUMLEngine
  class MermaidEngine
  class RenderCache {
    -Int limit
    +lookup(key) SVG
  }
  Engine <|-- PlantUMLEngine
  Engine <|-- MermaidEngine
  Engine o-- RenderCache`,
  },
]
