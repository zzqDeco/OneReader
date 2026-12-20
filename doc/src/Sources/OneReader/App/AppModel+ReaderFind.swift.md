# `Sources/OneReader/App/AppModel+ReaderFind.swift`

Owns in-reader document find orchestration (`⌘F` / `⌘G` / `⇧⌘G` / `Esc`) and
presentation-link navigation across native text, Markdown, code, PDF, EPUB, and
sanitized HTML surfaces.

## Contracts and invariants

- **Generation and scope fencing**: every find scan captures
  `workspaceGeneration`, `selectedSourceID`, `currentPresentationToken`, and
  `readerFindGeneration`. Results are discarded if the Space, source, snapshot,
  or loaded presentation changes before completion.
- **Off-main-actor scanning and cancellation**: native text/code, rendered
  Markdown, HTML, and PDF scans run on detached background workers bridged with
  `withTaskCancellationHandler` and check `Task.checkCancellation()` between
  matches so large documents do not block reader input.
- **Rendered Markdown fidelity**: Markdown find searches `NativeMarkdownRenderer`
  output rather than raw source markup so hidden link/image destinations do not
  produce unmappable hits; matched ranges map back to source UTF-16 offsets via
  `MarkdownSourceMap` when available and retain `renderedStartUTF16` plus
  rendered `TextQuote` context for reliable anchoring.
- **Same-document navigation**: cycling hits inside the currently loaded
  presentation updates the active locator in place without resetting the reader
  surface to `.loading` or dropping find-bar focus; cross-chapter EPUB or
  multi-file directory jumps open through `openLocator` while preserving the
  active match list.
- **Contained link navigation**: `openPresentationLink` resolves
  `onereader-content:` snapshot links (EPUB chapters and directory HTML files,
  preserving `#fragment` anchors) and `onereader-link:` Markdown links (same-file
  `#anchor` headings and intra-repository relative paths, carrying pending
  fragments across target file loads) without leaving managed snapshot bounds.
