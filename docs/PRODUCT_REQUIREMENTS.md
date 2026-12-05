# Product requirements

> **Status:** draft from Phase 0. Personas and problems are **hypotheses**: no users have been interviewed yet (see USER_VALIDATION_PLAN.md). Nothing here claims validated demand.

## Problem statements (hypothesized)
1. "I can't find a file I had yesterday — was it renamed, moved, or deleted?"
2. "Something (a sync tool, a script, an AI coding agent) changed or removed many files and I don't know what."
3. "I want to know whether I can get a file back, and from where, without guessing."
4. "After a coding session I want a clear list of what changed, including untracked files."

## Personas (hypothetical)
| Persona | Context | Main need |
|---|---|---|
| **Student** (Riya, BTech) | Assignments in Desktop/Documents, frequent renames, cloud sync | Find renamed/moved assignment; know whether it was deleted |
| **Developer using AI agents** | Runs Claude Code/Codex in project folders | Session summary of created/modified/removed files |
| **Creator** | Large media folders, external drives | Detect mass moves/deletes; know when a drive was unavailable |
| **Professional** | Important documents, compliance mindset | Trustworthy history with evidence; alerts on bulk changes |

## MVP boundaries (Phases 1–6)
**In MVP**
- Monitor only folders the user explicitly selects (read-only access).
- Persistent history of normalized events with confidence labels and monitoring gaps.
- Search by current or previous name, path, time and extension. File history timeline. Last-known location, verified before "Reveal in Finder".
- Rule-based incident detection (bulk removal/rename/modification, folder disappearance, lost access) with notifications, cooldowns and dismissal.
- Menu bar status, pause/resume, exclusions, clear-history.
- Fully offline. No telemetry.

**Not in MVP**
- Recovery copy and versioning (Phase 7), developer sessions and cloud diagnostics (Phase 8).
- Process attribution and Endpoint Security, ML anomaly detection, natural-language search, sync and accounts, Windows/Linux.

## Functional requirements (MVP)
| ID | Requirement | Acceptance (summary) |
|---|---|---|
| FR-1 | User adds or removes monitored folders through the system folder picker | No folder is monitored without selection; access persists across launches |
| FR-2 | Baseline scan + live FSEvents monitoring | Matches PoC scenario behaviour (S01–S28) inside the app |
| FR-3 | Normalized events with `observed` / `inferred-high` / `inferred-low` / `unknown` | Every event shows its confidence and evidence |
| FR-4 | Monitoring gaps are recorded and shown | Drop flags, downtime without history, revoked access and unmounted volumes all create a visible gap |
| FR-5 | Resume from per-volume checkpoints | Changes while the app was closed are replayed or reconciled |
| FR-6 | Search across current and historical names | Searching "Assignment.pdf" finds DBMS_Assignment.pdf with its chain |
| FR-7 | "Removed" never means "permanently deleted" | UI wording reviewed against this rule |
| FR-8 | Incidents with explained evidence | 50 removals in 30 s (default) creates one incident listing the paths |
| FR-9 | Pause/resume, exclusions, history retention and clearing | Explicit user actions only |

## Non-functional requirements
- Privacy: no network access in the MVP, and no file paths in logs by default.
- Performance targets (measured in Phase 9): <1 % idle CPU, <100 MB RSS, sub-second search over 100 k events.
- Reliability: no crash on bursts, and every data loss is visible as a gap.
- Accessibility: VoiceOver labels, keyboard navigation, light and dark mode.

## Key user journeys
1. **Onboarding:** explain what is monitored and what isn't → pick folder(s) → baseline scan with progress → dashboard.
2. **Find a missing file:** search an old name → timeline (created → renamed → moved) → "Currently at …" (verified) → Reveal in Finder. If it's gone: "Removed from monitored folder at 14:02. FileGuard can't tell whether it was moved to the Trash or deleted. Check the Trash or Time Machine."
3. **Bulk-change alert:** notification → incident view (what, when, how many, evidence) → actions (review, dismiss, open Finder). FileGuard never deletes or blocks anything.

## Success metrics (to validate in beta)
- Users can find a renamed or moved test file in under 30 s, unassisted.
- Users correctly understand that "removed" is not proof of deletion (comprehension question in a usability test).
- Fewer than 1 false-alarm notification per user per week during the beta.
- Measured idle CPU and memory meet targets.
