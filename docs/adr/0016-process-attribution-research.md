# ADR-0016: Process attribution — researched, not implemented

- Status: Accepted (Phase 8 research; no code)
- Date: 2026-12-06

## Question
Can FileGuard truthfully say *which process* (for example an editor, a build tool or an AI coding agent) changed a file, without bypassing macOS security?

## Findings

| Mechanism | Process info? | Requirements | Usable by FileGuard? |
|---|---|---|---|
| **FSEvents** (used now) | No. Paths, flags and file IDs only. | None beyond folder access | Already used; cannot attribute |
| **Endpoint Security (ES)** | Yes: `ES_EVENT_TYPE_NOTIFY_WRITE/CREATE/RENAME/UNLINK…` carry the acting process (audit token, signing ID, team ID, executable path) | `com.apple.developer.endpoint-security.client`, a restricted entitlement Apple must approve on request; runs as a System Extension (or root daemon); needs Full Disk Access granted by the user in System Settings; root privileges | Not now (see Decision) |
| **`fs_usage` / DTrace / `ktrace`** | Yes | Root; DTrace on system processes needs SIP changes | No: violates the "no sudo, never disable SIP" rules |
| **`proc_pidinfo` / `lsof`-style polling** of open files | Partial, and only at the moment of polling (misses short writes) | Inspecting other processes is restricted in the App Sandbox | No: unreliable and incompatible with the sandbox |
| **kqueue `EVFILT_VNODE`** | No | Per-file descriptors | No attribution |
| **Unified log** | Occasionally, app-specific | Reading other processes' logs needs privileges | Not reliable evidence |

Endpoint Security details (Apple's entitlement documentation and Developer Forums):
- **Entitlement:** must be requested from Apple through the System Extension and DriverKit request flow. Approval is not guaranteed, and forum reports describe waits of months.
- **Distribution:** ES system extensions are not accepted on the Mac App Store. They are distributed outside it with Developer ID signing and notarization.
- **Permissions:**
  - The user must approve the system extension.
  - The extension needs Full Disk Access. Recent macOS releases have changed how that grant applies to the extension process versus its host app, which is an operational risk.
- **Sandbox:** an ES client runs outside the App Sandbox model FileGuard uses (ADR-0003), with root-level visibility into every process on the Mac. That is a large expansion of trust for a privacy-first tool.
- **Load:** ES `NOTIFY_WRITE`-style events are high-volume. Clients must keep up, or the kernel drops events and can terminate slow clients.

## Decision
1. **FileGuard does not attribute changes to processes.**
   - Session reports, investigations and incidents keep the fixed wording: *"FileGuard records what changed, not who changed it."*
   - No heuristic guess (for example "an agent was running, so it did this") is shown as attribution.
2. **The core app stays fully functional without any restricted entitlement.**
   - All Phase 0–8 features work in the sandboxed app with the current entitlements: app sandbox, user-selected read-write, app-scope bookmarks.
3. **A possible future ES helper** would be an optional, separately installed component. It would require all of the following:
   - its own ADR and threat model;
   - Apple's approval of the entitlement;
   - Developer ID distribution with notarization;
   - explicit user consent: system extension approval and Full Disk Access;
   - a narrow event subscription (file events in monitored folders only, muted elsewhere);
   - no file contents;
   - attribution shown only as observed evidence: signing ID, team ID and executable path as reported by ES, never "the agent did it" without that evidence;
   - FileGuard keeps working unchanged when the helper is absent or denied.

   This is not scheduled. It is listed as a candidate for after the public release (Phase 10).
4. **Never:**
   - disable SIP;
   - use `sudo`;
   - load kernel extensions;
   - use private APIs;
   - read other processes' memory or logs, or poll other processes from the sandbox.

## Sources
- Apple Developer Documentation: `com.apple.developer.endpoint-security.client` entitlement (must be requested from Apple).
- Apple Developer Forums: Endpoint Security threads on App Store distribution (not accepted; Developer ID), Full Disk Access for ES extensions, entitlement request delays.
