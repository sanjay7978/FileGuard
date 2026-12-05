<!-- Source of truth: the user's master prompt, saved verbatim (converted from Prompt.md.rtf on 2026-12-05; list bullets flattened to lines). Do not edit the requirements here; record decisions in docs/adr/ and PROJECT_STATE.md. -->

FILEGUARD — MASTER PROJECT SPECIFICATION
1. Role and responsibilities
Act as a senior macOS software architect, Swift engineer, cybersecurity engineer, database architect, UI/UX designer and software quality engineer.
We are building a production-quality native macOS application called FileGuard.
I am a BTech Information Security student developing this application as a serious portfolio project with the intention of releasing it publicly and attracting real users.
Do not treat this as a simple academic demonstration. Build it with production-quality architectural decisions, maintainability, security, performance, reliability and user experience in mind.
Explain important engineering decisions in language that an intermediate computer science student can understand.
2. Product description
FileGuard is a privacy-first macOS file activity monitoring, investigation and recovery assistance application.
Think of it as a personal black box recorder for files.
The application continuously observes filesystem changes within user-authorized folders, records relevant metadata, reconstructs file histories, detects unusual activity and helps users locate or safely recover files.
The core questions FileGuard should answer are:
What happened to my file?
Where was my file previously located?
Was it renamed, moved, modified or deleted?
When was a change observed?
Which files disappeared unexpectedly?
Is this amount of file activity unusual?
Is a recoverable copy available?
What changed during my development session?
The application is not an antivirus or a replacement for Time Machine. It should complement existing macOS security and backup functionality.
3. Target users
Students who frequently work with assignments and projects.
Software developers and users of AI coding agents.
Creators managing large collections of documents and media.
Professionals working with important files.
General Mac users who want visibility into unexpected filesystem changes.
4. Platform and technology requirements
Use the following initial technology stack:
Native macOS application.
Swift using a stable version supported by the installed Xcode.
SwiftUI for the primary interface.
AppKit where native macOS integration requires it.
FSEvents for filesystem notifications.
SQLite using GRDB.swift, subject to dependency review.
Swift Concurrency for background processing.
CryptoKit for optional file identity and integrity checks.
UserNotifications for alerts.
OSLog for application diagnostics.
XCTest or Swift Testing for automated tests.
Git for version control.
Initial deployment target: macOS 15 or later.
Primary test platform: Apple Silicon, particularly MacBook Air M3.
Do not use Electron or build the core application as a web application.
Do not add external AI APIs to the MVP.
Keep the application fully functional without internet access.
5. Product principles
The application must be:
Privacy-first.
Local-first.
Lightweight.
Reliable.
Non-destructive by default.
Easy for nontechnical users.
Transparent about monitoring and recovery limitations.
Modular and maintainable.
Native to the macOS ecosystem.
Tested before new features are introduced.
Do not claim that FileGuard guarantees complete event capture or permanent file recovery.
Clearly distinguish observed facts, inferred events, uncertain conclusions and monitoring gaps.
6. Core product modules
Design the application around these logical modules:
FileMonitoringEngine
SnapshotEngine
EventNormalizationEngine
FileIdentityEngine
DatabaseLayer
HistoryEngine
SearchEngine
IncidentDetectionEngine
InvestigationEngine
RecoveryEngine
DeveloperSessionEngine
CloudDiagnostics
PermissionManager
NotificationManager
SettingsManager
DiagnosticsManager
NativeUserInterface
Start with logical separation inside a simple project. Introduce separate Swift packages or targets only where they provide clear architectural or testing benefits.
Avoid unnecessary abstractions and premature overengineering.
7. Proposed repository structure
Use a structure similar to:
FileGuard/
FileGuard.xcodeproj
FileGuard/
App/
Core/
Models/
Monitoring/
Snapshots/
FileIdentity/
Events/
Database/
Permissions/
Features/
Dashboard/
Activity/
Search/
Investigation/
Incidents/
Recovery/
Developer/
Settings/
Services/
Shared/
Resources/
FileGuardTests/
FileGuardIntegrationTests/
FileGuardUITests/
scripts/
docs/
README.md
AGENTS.md
CLAUDE.md
ROADMAP.md
PROJECT_STATE.md
CHANGELOG.md
SECURITY.md
CONTRIBUTING.md
.gitignore
Adjust the exact structure if there is a justified engineering reason.
Document any significant departure from the proposed architecture.
8. Persistent project context
This project will be developed across multiple AI coding sessions. Context loss must not cause architectural drift.
Create and maintain the following files.
AGENTS.md:
Coding conventions.
Architecture boundaries.
Security rules.
Build commands.
Test commands.
Development workflow.
Definition of done.
Instructions for future coding agents.
CLAUDE.md:
Reference the shared AGENTS.md instructions using the appropriate supported import mechanism if required by the installed Claude Code version.
Avoid maintaining duplicate and conflicting instructions.
PROJECT_STATE.md:
Current phase.
Completed tasks.
In-progress tasks.
Pending tasks.
Important design decisions.
Known bugs.
Technical debt.
Exact next steps.
Most recent verified build and test results.
ROADMAP.md:
Complete development roadmap.
Dependencies between phases.
Acceptance criteria.
Phase completion status.
docs/ARCHITECTURE.md:
Architecture overview.
Component responsibilities.
Data flow.
Concurrency model.
Database design.
Error handling.
Permission model.
docs/PRODUCT_REQUIREMENTS.md:
User problems.
Personas.
Feature requirements.
MVP boundaries.
User journeys.
Success metrics.
docs/TEST_PLAN.md:
Unit tests.
Integration tests.
Manual tests.
Performance tests.
Security tests.
Regression tests.
docs/adr/:
Architecture decision records explaining important decisions and trade-offs.
Update PROJECT_STATE.md and relevant documentation after every meaningful development milestone.
Never rely exclusively on conversation history or AI agent memory.
At the beginning of each new session, read the repository instructions, current project state and relevant source files before implementing anything.
9. Development roadmap
PHASE 0 — Research and technical feasibility
Objective:
Validate that FileGuard can solve a meaningful user problem and that macOS supports the required operations.
Tasks:
Research existing tools, including FSMonitor, Chronos, Retrace, Watchtower and Time Machine.
Verify their current capabilities using official documentation or available source code.
Create a competitor comparison matrix.
Do not invent competitor limitations or claim that FileGuard is entirely unique.
Identify potential differentiators involving incident reconstruction, unusual activity detection and recovery guidance.
Create a user interview questionnaire and beta validation plan.
Study Apple filesystem monitoring documentation.
Investigate FSEvents behavior and limitations.
Investigate App Sandbox, TCC permissions and security-scoped bookmarks.
Compare sandboxed and non-sandboxed distribution approaches.
Prefer the least-privileged viable design.
Investigate file identity, APFS behavior, atomic writes, hard links and symbolic links.
Investigate the limitations of identifying which process changed a file.
Investigate feasible Trash, backup and optional versioning integration.
Investigate external volumes and cloud-only files.
Identify features requiring special Apple entitlements.
Create a minimal command-line proof of concept that observes changes inside a dedicated disposable test folder.
Test file creation, modification, renaming, movement, deletion and burst activity.
Record which operations are detected accurately, which require inference and which cannot be determined reliably.
Deliverables:
docs/RESEARCH.md
docs/COMPETITOR_ANALYSIS.md
docs/TECHNICAL_FEASIBILITY.md
docs/PRODUCT_REQUIREMENTS.md
docs/USER_VALIDATION_PLAN.md
Working monitoring proof of concept
Initial architecture decision records
Acceptance criteria:
Monitoring proof of concept runs on the local Mac.
No personal folders are monitored automatically.
Limitations are documented.
Unverified market assumptions are explicitly identified.
MVP scope is defined.
Initial technical risks are understood.
Do not fabricate user interviews or claim that market demand has been validated without actual user feedback.
PHASE 1 — Project foundation
Objective:
Create a clean, buildable native macOS application.
Tasks:
Inspect installed Xcode and Swift versions.
Initialize the Xcode project.
Establish application lifecycle and dependency composition.
Create domain models and module boundaries.
Establish Swift Concurrency conventions.
Configure app-specific logging.
Implement basic configuration and error handling.
Set up the Git repository and ignore rules.
Configure unit and integration testing targets.
Add a minimal SwiftUI window.
Add a basic menu bar item.
Establish the documentation structure.
Create a dedicated test workspace.
Implement mock services for UI development and tests.
Establish build and test scripts.
Acceptance criteria:
Application builds and launches.
Basic menu bar item appears.
Automated tests execute successfully.
Build instructions are reproducible.
No unnecessary permissions are requested.
Architecture and project state are documented.
PHASE 2 — File monitoring engine
Objective:
Observe real filesystem changes efficiently and reliably.
Tasks:
Implement an FSEvents-based monitoring service capable of observing explicitly selected folders.
Support:
File creation.
Modification.
Removal.
Rename.
Movement within observable scopes.
Directory creation and removal.
Metadata changes where relevant.
Implement a baseline snapshot of each monitored folder.
Record metadata including:
Path.
Name.
Item type.
Size.
Available filesystem identity.
Volume identity where necessary.
Relevant modification timestamps.
Observation timestamp.
Raw event flags and event identifiers.
Implement:
Asynchronous event ingestion.
Batched event processing.
Event normalization.
Duplicate-event handling.
Snapshot reconciliation.
Rename and move inference.
Confidence levels for inferred operations.
Persisted event checkpoints.
Rescanning after dropped events.
Monitoring-gap detection.
Graceful handling of inaccessible folders.
Monitoring pause and resume.
Safe stream shutdown.
Exclusion rules.
Use per-volume or per-stream checkpoint semantics correctly. Do not assume all event identifiers are globally interchangeable.
Handle race conditions during initial scanning and monitor startup.
Do not follow symbolic links outside monitored folders automatically.
Do not treat a removed path as proof that the underlying file was permanently deleted.
Acceptance criteria:
Changes inside the test workspace are observed and normalized.
The application distinguishes observed and inferred events.
Burst activity does not crash the application.
Dropped events trigger reconciliation and visible uncertainty where appropriate.
No writes occur inside monitored folders.
Monitoring can be paused and resumed.
Tests use disposable fixtures only.
PHASE 3 — Persistent database and file history
Objective:
Create a durable, searchable history that survives application restarts.
Use SQLite with a reviewed Swift database library.
Design tables covering:
monitored_folders
file_records
file_events
monitoring_checkpoints
monitoring_gaps
incidents
recovery_records
developer_sessions
settings
Each file event should include appropriate fields such as:
Internal event ID.
File record reference.
Monitored folder reference.
Event type.
Previous path when known.
Current path when known.
Observation timestamp.
Source event identifier.
Raw flags.
Correlation confidence.
Optional metadata.
Session association.
Use nullable fields when information is genuinely unavailable.
Do not invent a responsible application or precise operation timestamp.
Implement:
Database migrations.
Transactional writes.
Efficient batch inserts.
Indexed path and timestamp queries.
Search by current or previous filename.
Paginated history.
Configurable history retention.
Database storage limits.
Crash recovery.
Database integrity checks.
Database maintenance.
Tests for migrations and persistence.
Store the database inside an application-controlled directory and exclude it from monitoring.
Acceptance criteria:
History survives application restarts.
Old filenames remain searchable.
Queries remain responsive with large synthetic datasets.
Database errors are handled without silently losing information.
Schema migrations preserve existing data.
Users can clear stored history through an explicit action.
PHASE 4 — Native user interface
Objective:
Build a polished, responsive and accessible macOS experience.
Implement the following screens:
Onboarding.
Dashboard.
File activity.
File search.
File history details.
Monitored folders.
Incidents.
Recovery.
Developer sessions.
Settings.
Dashboard:
Monitoring status.
Number of tracked files.
Recent file changes.
Active incidents.
Activity chart.
Monitored folders.
Quick actions.
Monitoring gaps or permission issues.
Activity screen:
Searchable and paginated event list.
Event type filters.
Folder filters.
Date range filters.
File path information.
Confidence indicators.
Open in Finder where available.
File details:
Current filename.
Current or last-known location.
Previous filenames.
Observed change timeline.
Recoverability information.
Monitoring confidence.
Menu bar:
Current monitoring status.
Recent activity count.
New incident indication.
Find a file shortcut.
Open dashboard.
Pause monitoring.
Settings.
Quit.
Design requirements:
Native macOS appearance.
Light and dark mode.
SF Symbols.
Native typography.
Keyboard navigation.
VoiceOver accessibility.
Responsive window resizing.
Thoughtful loading and empty states.
Clear permission-denied states.
Minimal visual clutter.
Use real application data when available.
Mocks and demonstration data must be visibly marked and must never appear as genuine system activity.
Acceptance criteria:
All implemented screens work with real data.
No unnecessary blocking work occurs on the main thread.
Interface remains responsive during event bursts.
Monitoring can be controlled through the interface.
Empty states explain what the user should do next.
PHASE 5 — File investigation engine
Objective:
Help users understand what happened to missing, renamed or moved files.
Features:
Search by current filename.
Search by historical filename.
Search by known path.
Search by time range.
Search by extension.
Display chronological file history.
Reconstruct likely rename and movement sequences.
Show current or last-known file location.
Detect when a file leaves the monitored scope.
Detect monitoring gaps.
Display evidence and uncertainty.
Example:
A file called Assignment.pdf is created on Desktop, renamed to DBMS_Assignment.pdf and moved into Documents/College.
Searching for the original filename should show the inferred history and current location if sufficient evidence exists.
Use filesystem identities and snapshot reconciliation rather than relying only on matching filenames.
Handle ambiguous cases such as:
Two files with identical names.
Copies of the same document.
Atomic-save operations.
Moves across volumes.
Reused filesystem identifiers.
Hard links.
Directory renames.
Do not assume two files are identical simply because their names match.
Acceptance criteria:
Controlled rename and movement scenarios can be reconstructed.
Ambiguous cases are marked as uncertain.
Current location is verified before opening Finder.
Missing files are not falsely described as permanently deleted.
Investigation results cite their underlying event evidence.
PHASE 6 — Smart protection and anomaly detection
Objective:
Detect unusually large or potentially harmful filesystem changes.
Start with explainable, rule-based detection rather than machine learning.
Implement configurable rules for:
Bulk file removals.
Large numbers of file modifications.
Mass renaming.
Unexpected changes inside important folders.
Unusual activity compared with recent baseline behavior.
Loss of monitoring access.
Unexpected folder disappearance.
Implement:
Sliding-window event aggregation.
Configurable thresholds.
Folder-level statistics.
Event grouping.
Incident severity levels.
Notification cooldowns.
Duplicate-alert suppression.
User-defined exclusions.
Incident dismissal.
Incident review.
Safe recommended actions.
For example:
If 50 files disappear from a monitored folder within 30 seconds, create an incident containing the affected paths and available evidence.
These thresholds are starting configurations, not universal definitions of suspicious activity.
Do not label ordinary file activity as malware without supporting evidence.
Do not automatically terminate processes, block applications or modify user files.
Acceptance criteria:
Synthetic bulk changes produce appropriate alerts.
Normal activity does not produce excessive notifications.
Related changes are grouped into understandable incidents.
Alert thresholds can be configured.
All conclusions explain the evidence behind them.
This phase represents the first usable MVP.
PHASE 7 — Safe recovery and versioning
Objective:
Help users recover files when a valid source exists.
Implement a recovery availability model that distinguishes:
Existing file at another verified location.
Potential copy in Trash.
User-selected backup copy.
Available FileGuard-managed version.
Unknown recovery availability.
No known recoverable copy.
Implement safe recovery assistance:
Open Finder at verified locations.
Guide users to Trash when direct access is unavailable.
Search accessible recovery sources.
Preview proposed restore operations.
Let users choose a restoration destination.
Detect destination conflicts.
Never overwrite existing files by default.
Verify copied files after restoration.
Record completed and failed recovery operations.
Add optional versioning only after explicit user consent.
Versioning requirements:
User-selected folders.
Configurable storage quotas.
Configurable retention.
Sensitive-file exclusions.
Optional content deduplication.
File integrity verification.
Clearly documented version coverage.
A filesystem notification received after an operation cannot guarantee that the previous file contents were captured.
Do not promise recovery of permanently deleted data without an existing copy.
Do not rely on unsupported Time Machine interfaces. Provide guided recovery where direct integration is unavailable.
Recovery operations must be explicitly approved by the user.
Acceptance criteria:
Recovery works in disposable test folders.
Existing destination files are never silently overwritten.
Permission failures are handled safely.
Recovery availability is communicated accurately.
Restored content can be verified against the recovery source.
Storage quota and retention policies work correctly.
PHASE 8 — Developer tools and cloud diagnostics
Objective:
Create specialized workflows that offer additional value beyond standard file history.
Developer session mode:
Allow the user to start and stop a monitoring session.
Assign a name to each session.
Track changes inside selected project folders.
Summarize created, modified, moved and removed files.
Support optional Git-aware status comparison.
Identify changes to untracked files where observable.
Produce exportable session reports.
Show activity timelines.
Example:
A developer starts a session before using Claude Code or Codex.
At the end, FileGuard summarizes the files changed during that session.
Do not attribute changes directly to an AI coding agent unless verified process-level evidence is available.
Cloud diagnostics:
Distinguish local files from cloud placeholders where supported.
Detect selected folders becoming unavailable.
Record observable cloud-related metadata changes.
Identify possible differences between local removal and deletion when evidence exists.
Avoid downloading cloud-only files merely to inspect or hash them.
Explain unsupported or uncertain cloud-provider states.
Advanced feasibility research:
Evaluate Apple's Endpoint Security framework for process attribution.
Document special entitlement and distribution requirements.
Keep the core application functional without this entitlement.
Never bypass macOS security controls.
Natural-language search may be explored later using local processing. AI-generated conclusions must remain grounded in actual recorded evidence.
Acceptance criteria:
Developer session reports reflect actual observed changes.
Git integration never changes repositories automatically.
Cloud diagnostics distinguish confirmed facts from guesses.
Unsupported features remain disabled or clearly marked.
PHASE 9 — Security, reliability and performance
Objective:
Prepare FileGuard for real-world usage.
Privacy and security:
Monitor only explicitly authorized folders.
Request the minimum necessary permissions.
Never upload filenames, paths or contents without explicit consent.
Avoid logging private file paths unnecessarily.
Provide configurable exclusions.
Provide history deletion controls.
Provide clear monitoring status.
Handle permission revocation.
Avoid unsafe symbolic-link traversal.
Protect recovery operations from path traversal and destination races.
Review third-party dependencies and licenses.
Create a threat model.
Implement appropriate database and filesystem access restrictions.
Performance:
Use event-driven monitoring rather than constant full-disk polling.
Batch database transactions.
Use bounded queues and backpressure.
Avoid unnecessary file-content hashing.
Avoid unnecessary cloud downloads.
Optimize search and indexes.
Bound memory and storage consumption.
Avoid excessive main-thread work.
Benchmark using realistic workloads.
Initial performance targets on MacBook Air M3:
Less than 1% average CPU usage during a defined idle benchmark.
Less than 100 MB memory during ordinary monitoring where achievable.
No uncontrolled growth in database size.
Responsive UI during ordinary and burst workloads.
Sub-second common search queries against 100,000 synthetic events.
Treat these as targets to measure, not guaranteed results.
Record benchmark methodology, dataset sizes, hardware and actual measurements.
Reliability testing:
Application restart.
Unexpected termination.
Sleep and wake.
Permission revocation.
Folder removal.
Disk-full conditions.
External drive disconnection.
Large file trees.
Database migration.
Monitoring interruption.
Simultaneous operations.
File identity ambiguity.
Implement optional launch at login using supported macOS APIs, with explicit user control.
Acceptance criteria:
No unresolved critical data-safety bugs.
Performance benchmarks are documented.
Known limitations are clearly documented.
Security tests pass.
Monitoring failures are visible to users.
No hidden background service or unnecessary privileged component exists.
PHASE 10 — Beta testing and public release
Objective:
Release a professional macOS product.
Tasks:
Recruit a small group of Mac users for beta testing.
Prepare manual testing instructions.
Collect usability feedback.
Prioritize and resolve confirmed bugs.
Create an application icon.
Improve onboarding.
Prepare screenshots and demonstration materials.
Create a professional README.
Document installation instructions.
Choose an appropriate open-source license with my approval.
Create a security vulnerability reporting policy.
Establish a changelog and release versioning.
Configure reproducible release builds.
Investigate code signing and notarization.
Prepare a ZIP or DMG distribution.
Configure CI for supported build and test environments.
Create a public GitHub release after approval.
Prepare accurate resume project descriptions.
Do not claim signing, notarization, App Store approval or public release unless these operations have actually succeeded.
Do not publish source code, release artifacts or user data without explicit authorization.
Acceptance criteria:
Installation instructions work.
Core workflows pass acceptance testing.
Release artifacts are verified.
Beta feedback and limitations are documented.
No known critical security or data-loss issues remain.
README accurately reflects implemented features.
10. Mandatory testing strategy
Use isolated temporary directories and synthetic files for automated testing.
Never test destructive behavior against my Desktop, Documents, Downloads, actual repositories or personal data.
Create test cases for:
Create.
Modify.
Rename.
Move.
Copy.
Delete.
Atomic replacement.
Duplicate filenames.
Unicode filenames.
Nested folders.
Symbolic links.
Hard links.
Rapid repeated changes.
Large batches.
Interrupted monitoring.
Application restart.
Permission denial.
Database migration.
Failed recovery.
Destination conflicts.
Separate deterministic unit tests from asynchronous filesystem integration tests.
Use bounded timeouts and reliable synchronization for asynchronous tests.
Do not hide failing tests, weaken assertions merely to obtain passing results or claim that unexecuted tests passed.
11. Development workflow
Follow this process for every phase:
Read AGENTS.md, PROJECT_STATE.md and relevant documentation.
Inspect the existing implementation.
Define the phase scope and acceptance criteria.
Identify assumptions and technical risks.
Create a task breakdown.
Implement tasks in small, reviewable increments.
Write appropriate tests.
Build the project.
Execute relevant tests.
Review security and correctness.
Fix identified problems.
Update documentation and PROJECT_STATE.md.
Present a phase completion report.
Wait for my explicit approval before proceeding to the next phase.
Do not rewrite working components unnecessarily.
Use separate Git branches or worktrees for isolated parallel tasks where useful.
If subagents are available, delegate independent research, testing or code review. Do not allow multiple agents to modify the same files simultaneously without coordination.
Do not perform unnecessary parallelization.
Never:
Disable SIP or Gatekeeper.
Bypass macOS privacy controls.
Run sudo without explicit approval.
Delete or modify personal files.
Install background services without approval.
Request broad permissions without justification.
Commit secrets.
Upload private project data.
Push to a remote repository without approval.
Reset or overwrite unrelated changes.
Ask for approval for consequential, irreversible or scope-changing actions.
For ordinary reversible implementation decisions, choose a reasonable approach and document it.
12. Phase completion report format
At the end of each phase, report:
Phase name and status.
Features implemented.
Files created or modified.
Architecture decisions.
Build results.
Tests executed and results.
Actual performance measurements when applicable.
Known limitations.
Unresolved issues.
Security considerations.
Manual testing instructions.
Learning summary explaining the main technologies used.
Proposed next phase.
Only mark a phase complete when its acceptance criteria are satisfied. Otherwise, mark it as partially complete or blocked and explain why.
13. Immediate instructions
For the current session, execute Phase 0 only.
Begin by inspecting the existing project directory and development environment without accessing unrelated personal data.
Create the project documentation, research the relevant technical constraints, define the architecture and build a small disposable filesystem monitoring proof of concept.
Prioritize verifying the feasibility of reliable event monitoring and rename/move reconstruction.
Do not build the complete application yet.
Do not implement Phase 1 or later phases until Phase 0 has been reviewed and explicitly approved.
At the end of Phase 0, provide the completion report and explain exactly how I can test the proof of concept on my Mac.
