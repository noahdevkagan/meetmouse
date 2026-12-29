# Product principles

Draft written Dec 29, 2026 from what the owner has said and from AGENTS.md and decisions.md. He edits this file. When a request conflicts with a line here, say so before building. This repo is public: keep this file free of customer details and private numbers.

## What MeetMouse is

A local-first Mac app that listens to a live meeting and coaches you in real time. Audio and transcription never leave the device. It must fully work with WiFi off. (AGENTS.md)

## Rules for what gets built

1. Simplify before adding. No random features. Hidden or unused paths get deleted, not kept. (Owner, Oct 2026; decisions.md 2026-08-05)
2. Score a request as weight x users / effort. Build it only at about 4 or higher. Weigh higher anything that makes the app more viral, more popular or more different from the alternatives. (Owner, Oct 2026)
3. Zero config. The transcript is useful with no setup; few nudges by default; settings sit behind Advanced. (decisions.md 2026-07-20)
4. Local-first is not negotiable: no telemetry, and only an explicit opt-in sends text to an outside AI provider. (AGENTS.md)
5. Speaker names and other guesses are never applied by themselves. The person confirms. (decisions.md 2026-07-28)
6. Meeting reviews read like a chief of staff's notes, not a recap. (decisions.md 2026-08-05)
7. One card style. No one-off UI. (AGENTS.md)

## How feedback is handled

User emails are batched and reviewed once a week as critical bugs and improvements, each with a score from rule 2. Nothing is built as it arrives. (Owner, Oct 2026)

## How a change is checked

Run the `verify` skill (`.claude/skills/verify/SKILL.md`) and the push gate (`./scripts/push-gate.sh`). The ship scorecard says whether transcription accuracy and nudge quality moved.

## Open questions for the owner

1. Which single number says MeetMouse is working: weekly active meetings, downloads, or reviews read?
2. What counts as "more viral" here: shared notes, referral codes, or something else?
