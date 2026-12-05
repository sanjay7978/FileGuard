# User validation plan

> No interviews have been conducted. This is a plan. Results must be recorded here only once they actually happen.

## Goals
1. Confirm (or reject) that people lose track of files often enough to want a tool.
2. Find which persona feels the pain most (students / developers / creators / professionals).
3. Learn whether "honest uncertainty" builds trust or confuses people.
4. Check willingness to install a background menu-bar app and grant folder access.

## Recruitment
- 8–12 people in total: 4 students, 3–4 developers who use AI coding tools, 2–3 creators or professionals.
- Channels: classmates, college coding clubs, developer Discord/Reddit communities (with community permission).
- Consent: verbal or written consent to take notes. No recordings without explicit permission. No personal files are inspected.

## Interview questionnaire (20–30 min, semi-structured)
**Background**
1. What do you mainly use your Mac for? Where do you keep important files?
2. Do you use iCloud Drive, Google Drive, Dropbox, OneDrive or external drives?
3. Do you use Time Machine or another backup? When did you last check it works?

**Past incidents** (ask for a specific recent story)
4. Tell me about the last time you couldn't find a file you knew you had. What happened? How did you look for it?
5. How long did it take, and did you find it? What would have helped?
6. Have you ever had many files change or disappear at once (sync, script, app, AI tool)? How did you notice?
7. Have you ever been unsure whether a file was deleted or moved?

**Developers**
8. When you use AI coding agents, how do you check what they changed? Is `git status` enough? What about untracked or ignored files?

**Attitudes**
9. How would you feel about an app that records file names and paths (not contents) for folders you choose?
10. What would make you trust or distrust its conclusions?
11. Would you rather have a definite answer that is sometimes wrong, or a cautious answer with a confidence level?
12. Would notifications about bulk changes be useful or annoying? What threshold makes sense?
13. Would you pay for this? Would you use it if it were free and open source?

**Wrap-up**
14. What did I not ask that I should have?

Avoid leading questions (for example, do not ask "Wouldn't it be great if…").

## Analysis
- Tag each story: problem type, frequency, severity, current workaround, persona.
- Count how many participants describe a concrete incident in the last 3 months (signal threshold: at least 50 %).
- Pull quotes into themes. Keep disconfirming evidence.

## Beta validation (Phase 10)
- 5–10 testers with a test build, using scripted tasks plus a week of real use on folders they choose.
- Tasks: find a renamed file, interpret a "removed" event, review an incident, pause monitoring.
- Measures: task success and time, comprehension of the confidence labels, false alarms per week, CPU and memory sample, crash reports (opt-in, local export only).
- Exit criteria: no critical data-safety bug, and at least 80 % task success on the core journeys.

## Results
_None yet._
