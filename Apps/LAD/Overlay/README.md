# LAD overlay

Swift files here are compiled into the LAD module only. Nothing under
`../Upstream` is ever edited.

| File | What it pins, and why |
| --- | --- |
| `AgentSearch.swift` | `URL.appendingPathComponent` for the one component LAD's Codex search appends inside the editor extension, which Windows lays out differently. Docs/process-and-sandbox.md, "Finding the agents". |
| `AgentMessages.swift` | `JSONSerialization.data(withJSONObject:options:)` and `jsonObject(with:options:)` for the messages of LAD's agent protocols (Codex's app server, Claude Code's stream-json input, MCP over HTTP): paths go to the agents in Windows' form, and a Windows drive path they send back is read in the Mac form. Docs/path-form.md, "LAD's agents". |

Each pin is `@_disfavoredOverload`: inside the LAD module it is the only
candidate, and LAD's tests, which see it beside Foundation's through
`@testable import`, keep Foundation's.
