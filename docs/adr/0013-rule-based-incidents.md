# ADR-0013: Explainable, rule-based incident detection with grouping and alert limits

- Status: Accepted (Phase 6)
- Date: 2026-12-06

## Context
Users want to know when "something big" happens to their files (many removals, mass edits, a folder vanishing) without being flooded with alerts for ordinary work, and without FileGuard pretending to know causes it cannot see (FSEvents has no process attribution).

## Decision
1. **Rules over stored events, no machine learning.** `IncidentDetector` is a deterministic value type driven by event observation times.

   | Rule | Default | Counts |
   |---|---|---|
   | Bulk removal | 50 files / 30 s | `removed` |
   | Bulk modification | 200 / 60 s | `modified`, `replaced` |
   | Mass rename | 50 / 60 s | `renamed`, `moved` |
   | Important location | 1 / 5 min | removals, renames, moves, changes inside user-marked paths |
   | Unusual activity | ≥10× the folder's 7-day average for a 10-min window **and** ≥300 events | needs ≥24 h of history |
   | Access lost / folder disappeared | — | from `folderUnavailable` monitoring gaps |

   Creations are never an alert on their own, so imports and builds don't trigger anything. Demo events are ignored.
2. **Thresholds count distinct files in a sliding window.** Every number is user-configurable (Settings › Alerts) and stored in the database.
3. **Grouping:** when a threshold is crossed, an incident opens with everything in the window. Matching changes within 2 minutes of the last evidence extend the *same* incident. A quiet period closes it, and reviewing or dismissing it also closes it.
4. **Severity:** medium at the threshold and high at 5× the threshold. Important locations are high for removals and medium otherwise. Access loss is high. Unusual activity is low, or medium at 3× the minimum.
5. **Evidence:** every evidence event is linked (`incident_events`). The explanation gives the counts, the time span, how files left (moved out vs unlinked vs unknown), the threshold, and benign causes. The words "malware", "ransomware", "virus" and "attack" are never used (a test checks this).
6. **Alerts (`NotificationPolicy`):**
   - one alert when an incident opens, and at most one more if it escalates
   - a 10-minute cooldown per folder and rule (duplicate suppression)
   - a cap of 6 alerts per hour overall
   - no alerts for demo incidents or for user changes
   - permission is requested only when the first alert is due, or from Settings
7. **The user decides:** Reviewed (with a note), Dismiss (with a note, optionally "don't alert about changes inside <common location>", which adds a *detection-only* exclusion; monitoring continues), and Reopen. FileGuard never deletes, moves, blocks or stops anything.
8. **Schema v2** replaces the never-written v1 `incidents` placeholder and adds `incident_events`. Clear History and retention include incidents (open incidents are never removed by retention).

## Consequences
- Same input, same incidents: workloads are replayable in tests (normal sessions stay silent; the spec example opens exactly one incident).
- Thresholds are starting points. Beta feedback should tune the defaults (see docs/BETA_TESTING.md).
- With no process attribution, incidents describe *what* happened, never *who* did it.
