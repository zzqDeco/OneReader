# Source Notes

Source notes record narrow file ownership and invariants. They are not a second
architecture document.

| Source area | Note |
| --- | --- |
| Source, Snapshot, adapter, and evidence contracts | [Domain models](Sources/OneReader/Domain/Models.swift.md) |
| Source-bound translation contracts and segmentation | [Translation models](Sources/OneReader/Domain/TranslationModels.swift.md) |
| Serial cache-first bilingual UI and source progress | [Bilingual reader](Sources/OneReader/App/BilingualReadingModel.swift.md) |
| Versioned derived translation cache and transactional commit | [Translation persistence](Sources/OneReader/Persistence/TranslationPersistence.swift.md) |
| Reader annotations, progress, presentation, and preferences | [Reader workspace models](Sources/OneReader/Domain/ReaderWorkspaceModels.swift.md) |
| Application state, evidence preview and intent continuation | [App model](Sources/OneReader/App/AppModel.swift.md) |
| In-reader find orchestration and contained link navigation | [Reader find and links](Sources/OneReader/App/AppModel+ReaderFind.swift.md) |
| Capture/import and Space organization contracts | [Capture models](Sources/OneReader/Domain/CaptureModels.swift.md) |
| Atomic capture handoff | [Capture staging](Sources/OneReader/Persistence/CaptureStagingStore.swift.md) |
| Inbox migration and attempt fencing | [Capture persistence](Sources/OneReader/Persistence/CapturePersistence.swift.md) |
| Unified host capture/import orchestration | [Capture coordinator](Sources/OneReader/App/CaptureCoordinator.swift.md) |
| Native CloudKit sync engine, Schema v15, and blob archiver | [Sync subsystem](Sources/OneReader/Sync/SyncCoordinator.swift.md) |
| Native bounded iPhone/iPad sharing | [Share Extension](Apps/OneReaderShareExtension/ShareViewController.swift.md) |
| Shared executable entry | [OneReader app main](Apps/OneReaderApp/OneReaderAppMain.swift.md) |
| Generated Apple application targets | [XcodeGen project](project.yml.md) |
| Visual design system tokens and pure UI components | [Design system](Sources/OneReader/Design/DesignSystem.md) |
| Native workspace composition, lifecycle dialogs and responsive Inspector | [Workspace view](Sources/OneReader/UI/Workspace/WorkspaceView.swift.md) |
| Stable reading surface, header/footer chrome, and appearance panel | [Reader surface](Sources/OneReader/UI/Reader/ReaderSurfaceView.swift.md) |
| Debounced Notes display and localized annotation state | [Notes presentation](Sources/OneReader/UI/Notes/NotesPresentation.swift.md) |
| Notes read outcomes and fenced opening errors | [Notes query lifecycle](Sources/OneReader/App/NotesCenterModel.swift.md) |
| Native selectable Markdown | [Markdown renderer](Sources/OneReader/UI/Surfaces/NativeMarkdownRenderer.swift.md) |
| Reader persistence | [Reader persistence](Sources/OneReader/Persistence/ReaderPersistence.swift.md) |
| Global annotation queries, tags, routes and Markdown export | [Notes center](Sources/OneReader/Persistence/NotesPersistence.swift.md) |
| Application Support layout | [Library paths](Sources/OneReader/Persistence/ApplicationSupportLayout.swift.md) |
| Database core and transactions | [Library database](Sources/OneReader/Persistence/LibraryDatabase.swift.md) |
| Atomic managed import and removal | [Managed Library](Sources/OneReader/Persistence/ManagedLibrary.swift.md) |
| Content-addressed blob staging and GC | [Content blob store](Sources/OneReader/Persistence/ContentBlobStore.swift.md) |
| Adapter probing and capability routing | [Adapter registry](Sources/OneReader/Adapters/AdapterRegistry.swift.md) |
| Local recognition and original-image evidence | [OCR adapter](Sources/OneReader/Adapters/OCRAdapter.swift.md) |
| Bounded atomic search-index orchestration | [Adapter coordinator](Sources/OneReader/Adapters/AdapterCoordinator.swift.md) |
| Text chunks, navigation, and stable ranges | [Text adapters](Sources/OneReader/Adapters/TextAdapters.swift.md) |
| Secure ZIP/EPUB extraction | [Secure archive extractor](Sources/OneReader/Adapters/SecureArchiveExtractor.swift.md) |
| Remote web and GitHub snapshots | [Remote source importer](Sources/OneReader/Sources/RemoteSourceImporter.swift.md) |
| Unified native presentation routing | [Adapter presentation](Sources/OneReader/UI/Surfaces/AdapterPresentationView.swift.md) |
| Cross-platform native surface bridges | [Presentation surfaces](Sources/OneReader/UI/Surfaces/PresentationSurfaces.swift.md) |
| Shared PDF viewport capture and restore | [PDF reading position](Sources/OneReader/UI/Surfaces/PDFReadingPosition.swift.md) |
| Live PDF zoom and fit-width ownership | [PDF zoom controller](Sources/OneReader/UI/Surfaces/PDFZoomController.swift.md) |
| Reading Agent session and turn lifecycle | [Reading Agent runtime](Sources/OneReader/Agent/ReadingAgentRuntime.swift.md) |
| Agent domain records and hard budgets | [Agent models](Sources/OneReader/Agent/AgentModels.swift.md) |
| Native Agent projection, wire clients, and bounded driver | [Native Agent model driver](Sources/OneReader/Agent/NativeAgentModelDriver.swift.md) |
| Apple Foundation Models trust separation | [Apple on-device model](Sources/OneReader/Agent/AppleOnDeviceLanguageModel.swift.md) |
| Agent budgets and context projection | [Runtime control](Sources/OneReader/Agent/RuntimeControl.swift.md) |
| Provider validation and disclosure identity | [Provider policy](Sources/OneReader/Agent/ProviderPolicy.swift.md) |
| Provider capability probe and revision CAS | [Provider connection tester](Sources/OneReader/Agent/ProviderConnectionTester.swift.md) |
| Provider endpoint and redirect boundary | [Provider endpoint transport](Sources/OneReader/Agent/ProviderEndpointTransport.swift.md) |
| Read-only model tool boundary | [Reading tools](Sources/OneReader/Agent/ReadingTools.swift.md) |
| Structured-output evidence gate | [Agent output validator](Sources/OneReader/Agent/AgentOutputValidator.swift.md) |
| Agent audit and Provider persistence | [Agent persistence](Sources/OneReader/Persistence/AgentPersistence.swift.md) |

Add a source note when a file owns a durable contract, security boundary,
persistence format, or cross-feature orchestration responsibility.
