# Competitor analysis (Phase 0)

**Method:** web searches on 2026-12-05, using store listings, download portals and changelog aggregators. None of these products were installed or tested, so **every capability below comes from public listings and is unverified by hands-on use.** Absent features are listed as "not found in sources", not as "missing".

## Products named in the spec
| Product | Identified as | What sources say | Confidence |
|---|---|---|---|
| **FSMonitor** | Mac app by Matthias Keiser, described as a successor to the discontinued *fseventer* | Real-time view of filesystem changes (create, delete, modify, rename, attributes). Tree/list/column/text views, inspector, reveal in Finder/Terminal. v2.0 added an `fsmon` CLI. Paid (one listing says $38). The Homebrew cask is Intel-only and needs Rosetta 2. | Medium (several listings agree) |
| **Watchtower** | Menu-bar utility by Ari Feldman | Monitors chosen folders for create/modify/rename/delete/move-to-Trash/ownership changes. Rule builder with wildcards, notifications or silent logging to a log file. v1.16 added shell-script actions. v1.13 (Jan 2026) changelog says it *fixed "10–20% of events were getting dropped"*. macOS 12+. Free. | Medium |
| **Time Machine** | Apple, built into macOS | Hourly backups to an external or network disk. Local APFS snapshots are kept up to 24 h when automatic backups are on. Restore through Finder. | High (Apple docs) |
| **Chronos** | **Not identified.** Searches returned ChronoSync (Econ Technologies, backup/sync with versioned archives and APFS snapshot "freeze") | ChronoSync: scheduled sync/backup with version history. The App Store edition is sandboxed. | Low: the user should confirm which product was meant |
| **Retrace** | **Not clearly identified.** One download portal lists "Retrace" as a Mac screen recording + search app (v0.8.0). No developer site was found | Appears to be screen-history software, not file monitoring | Low: needs confirmation |

## Related tools found
| Product | Category | Relevance |
|---|---|---|
| fswatch (open source CLI) | FSEvents/kqueue watcher | Developer tool, raw events |
| File Monitor, Folder Watcher, Watch Folders, File Sentinel | App Store folder watchers / triggers | Notification or automation focus |
| Revisionist, Version Control, Versions | Expose macOS document versions | Recovery angle, per-document |
| Endpoint-Security-based EDR (enterprise) | Security monitoring | Process attribution, heavy privileges |

## Comparison matrix (as described publicly, ✓ = stated in sources, ? = not found in sources)
| Capability | FSMonitor | Watchtower | Time Machine | ChronoSync | FileGuard (planned) |
|---|---|---|---|---|---|
| Live change view | ✓ | ✓ (log) | ? | ? | ✓ |
| Persistent searchable history | ? | log file | backups, not event history | ? | ✓ (Phase 3) |
| Rename/move reconstruction across names | ? | ? | ? | ? | ✓ (Phase 5) |
| Explicit confidence / uncertainty labels | ? | ? | n/a | n/a | ✓ |
| Monitoring-gap reporting | ? | ? | n/a | n/a | ✓ |
| Bulk-change incident alerts | ? | rule alerts | ? | ? | ✓ (Phase 6) |
| Recovery of content | ? | ? | ✓ (backups) | ✓ (backups) | guidance + optional versions (Phase 7) |
| Developer session reports | ? | ? | ? | ? | ✓ (Phase 8) |
| Process attribution | ? | ? | ? | ? | ✗ (FSEvents can't; ES optional research) |
| Price | paid | free | built-in | paid | TBD |

## Possible differentiators (hypotheses, not validated)
1. **Investigation, not just a live feed:** "What happened to *this* file?" across renames and moves, using identity instead of names.
2. **Honest uncertainty:** observed vs inferred vs unknown, and visible monitoring gaps. Watchtower's own changelog shows that silent event loss is a real problem in this category.
3. **Incident grouping** for bulk changes, explained with evidence.
4. **Developer sessions:** what changed while an AI coding agent or build ran (without claiming who changed it).
5. **Recovery guidance** that points to *actual* sources (still exists elsewhere, Trash likely, Time Machine, document versions).

FileGuard is **not** claimed to be unique. Overlap with FSMonitor/Watchtower on live monitoring is significant.

## Open actions
- The user should confirm what "Chronos" and "Retrace" refer to.
- Optionally install the free Watchtower and the FSMonitor trial in Phase 10 beta research for hands-on comparison.

## Sources
- FSMonitor: [SourceForge](https://sourceforge.net/app/fsmonitor/mac/), [MacUpdate](https://fsmonitor.macupdate.com/), [Homebrew cask](https://formulae.brew.sh/cask/fsmonitor), [Softpedia changelog](https://mac.softpedia.com/progChangelog/FSMonitor-Changelog-142560.html), [ifun.de](https://www.ifun.de/macos-fsmonitor-zeigt-alle-aenderungen-im-dateisystem-104926/)
- Watchtower: [Softpedia](https://mac.softpedia.com/get/Security/Watchtower.shtml), [changelog](https://mac.softpedia.com/progChangelog/Watchtower-Changelog-143596.html), [AlternativeTo](https://alternativeto.net/software/watchtower-for-mac/about)
- Time Machine local snapshots: [Apple Support](https://support.apple.com/guide/mac-help/mh35933/mac)
- ChronoSync: [App Store](https://apps.apple.com/app/chronosync-express/id904801687), [FAQ](https://www.econtechnologies.com/chronosync-express/faq.html)
- Retrace listing: [FileHippo](https://filehippo.com/mac/download_retrace)
- Versioning tools: [Eclectic Light — macOS versioning](https://eclecticlight.co/2021/09/04/explainer-the-macos-versioning-system/), [Revisionist](https://eclecticlight.co/revisionist-deeptools/)
- FSEvents vs Endpoint Security: [Apple Developer Forums](https://developer.apple.com/forums/thread/838634)
