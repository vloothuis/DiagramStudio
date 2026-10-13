# Diagram Studio sample

This document demonstrates ordinary Markdown alongside live PlantUML diagrams.

## Request flow

The client sends a request to the service. Click the diagram in the preview to focus it, edit its source, and return to this document.

```plantuml
@startuml
actor Client
participant Service
database Store

Client -> Service: Submit request
Service -> Store: Save
Store --> Service: Saved
Service --> Client: Confirm
@enduml
```

## Processing states

Each diagram is independently focusable and editable in place.

```plantuml
@startuml
[*] --> Queued
Queued --> Processing: worker picks up
Processing --> Complete: success
Processing --> Failed: error
Failed --> Queued: retry
Complete --> [*]
@enduml
```

Markdown formatting, lists, and inline `code` render around the diagrams as part of the full document.
