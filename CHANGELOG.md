# Changelog

High-level, user-facing notes per release. **These bullets appear inside the
app's update dialog** (and on the GitHub Release). Before tagging `vX.Y.Z`, add
a `## X.Y.Z` section here; if a version has no section, release notes fall back
to commit subjects since the previous tag.

Keep bullets short and user-facing — what changed for *them*, not how.

## Unreleased

- The last thing said before you click Stop, or quit, is now kept in full. Before, the final second or two could be missing from the transcript and notes.
- If transcribing a stretch of speech fails, MeetMouse tries again and otherwise keeps the text it was already showing, instead of dropping it.
- The meetings list no longer reads every full transcript to show its titles, so the window stays responsive with a large library.
- If MeetMouse ever freezes, it saves a small technical report on your Mac (no transcript text, never sent). Send Feedback shows you the file so you can attach it.

## 0.41.0 — 2026-12-15

- If MeetMouse quits unexpectedly or your Mac shuts down mid-call, the transcript is backed up every 30 seconds and shows up in Meetings as "Recovered" the next time you open the app. Recovered meetings stay private unless you share them.
- Quitting during a call now asks first: keep listening, or stop, save and quit.
- Fewer wrong question nudges: "…, right?" and "you know?" no longer count as questions, a reply that answers directly or stays on topic isn't flagged as unanswered, and nudges wait until the other side has finished talking.
- Deleting a meeting removes its copy from your team page, from the meeting page or the post-call screen, and MeetMouse keeps retrying if you're offline.
- Meeting notes start while speakers are still being checked after the call, so a draft appears sooner; the final notes use the checked speaker names.

## 0.40.0 — 2026-12-03

- Calls on your Mac's speakers: MeetMouse now keeps the other side's voice out of your microphone before it transcribes, instead of trying to spot the copied words afterwards. Fewer of their sentences show up under "You", and your own words are no longer transcribed out of two voices at once. If both of you talk at the same moment with the speakers turned up, some of your words in that moment can be missed. Headphones are unaffected.
- When a meeting ends, the transcript is checked once more for lines under "You" that repeat what the other side was saying at that moment, and those are removed before it is saved and before the notes are written.
- Transcript lines stay in time order, a line is no longer handed to the next speaker halfway through a sentence, and a sentence that a short "yeah" had split in two reads as one line again.
- Long stretches of speech are transcribed in pieces that end at a pause, which should mean fewer scrambled words in long answers.
- Teams fix: the boxes for the team name and the invite link were invisible until you typed in them, so Create team and Join looked switched off. Teams now has its own tab in Settings, every box shows where to type, and Create team tells you what is missing. After a team code is accepted, MeetMouse tells you where to create the team and Settings opens on the Team tab.
- The team page explains what to do when "Open in MeetMouse" does nothing (MeetMouse missing or out of date).

## 0.39.0 — 2026-11-29

- Who said what, checked again after the call: when a meeting ends, MeetMouse goes over the whole recording once more to tell the voices apart, then fixes the saved transcript and writes the notes from that. On our test meetings with four people, lines given to the wrong person dropped from about 4 in 10 to about 1 in 10. Names you gave during the call are kept, the audio is deleted as soon as the check is done, and notes can take a little longer to appear. Turn it off in Settings → General → Speaker names.
- Speakers are also told apart better during the call.
- "Automatically take speaker-name screenshots" now names people by itself: when a name is seen twice on the highlighted speaker while that voice is talking, it is applied without asking (a one-on-one guess from the participant list is still only suggested). Snapshots continue every 30 seconds while someone is still unnamed, instead of stopping after the first minute and a half. Click a name in the transcript to change it.
- AI notes no longer go missing: starting your next meeting while the previous one's notes are still being written keeps them, and if the AI fails once (busy, usage limit, no connection) MeetMouse retries on its own instead of leaving the basic recap.
- Teams: keep a meeting private. A Private switch on a meeting in progress keeps its notes off the team page, and finished notes now wait 10 minutes before they are shared, with "Keep private" and "Share now" on the meeting. A private meeting can still be shared later.

## 0.38.0 — 2026-11-26

- Teams: one private page for your team's meeting notes. One person buys a team license ($40 once, unlimited seats, at meetmouse.com/team), creates the team in Settings → Team, and clicks "Invite people…". Joining unlocks MeetMouse on each teammate's Mac.
- On a team, the notes for your new meetings (summary, topics, next steps) go to the team page on their own. Turn that off in Settings → Team, take any meeting off the page from its "Shared with team" menu, or add an older one with "Share with team". Transcripts and coaching stay on your Mac, and notes are encrypted before they leave it.
- Import from Fireflies: paste your Fireflies API key in Settings and MeetMouse brings your Fireflies meetings (notes and transcripts) over as regular meetings. The key is used once and not saved.

## 0.37.0 — 2026-11-24

- Naming a second person on a call no longer renames the first person's lines. A line still labeled "Them" (the newest line, or a short reply) is now named on its own: click it, type who said it, and only that line changes; the name then follows that person's voice once MeetMouse has told it apart.
- MeetMouse no longer suggests a name for plain "Them" lines once the people on the call have been told apart.
- Fix speaker names after the call: on a saved meeting's Transcript tab, click a speaker's name to rename them on every line or on that line only.
- When the speech model download keeps losing its connection, MeetMouse now resumes it a few more times instead of failing. If it still can't get through, it explains why and gives you a Terminal command to download the model yourself.

## 0.36.1 — 2026-11-18

- The unlock code box now says "Have an unlock code?" and takes AppSumo and $20-purchase codes alike; the menu bar and sidebar item is now "Enter Unlock Code…".

## 0.36.0 — 2026-11-17

- Bought MeetMouse on AppSumo? MeetMouse now asks for your code once when you open it, and "Enter AppSumo Code…" in the menu bar and sidebar takes you straight to the code box. The code box now sits at the top of Get MeetMouse Unlimited, and the sidebar shows "Unlimited ✓" once you're unlocked.

## 0.35.0 — 2026-11-12

- AI notes setup is now a main first-run step with two clear choices: use your own Claude account (MeetMouse can install Claude Code for you, only after you click, then you sign in) or download a local model (size shown, private, works offline). The first-run checklist is now three short rows (Microphone, Call audio, AI notes); the speech model downloads on its own and only shows a slim status line. After the first meeting, until AI notes work, home shows a one-line "AI notes" card with the same two buttons, and "Set up AI notes" buttons appear next to the basic-recap message and AI errors. After setup from a meeting's page, MeetMouse offers to write that meeting's notes.
- On built-in Mac speakers, a one- or two-word line from the other person (like "Okay.") no longer also shows up as something you said. Your own short replies stay, even the same word said a few seconds later; one said while the other person is talking can appear up to a second later.
- Speaker-name snapshots now keep looking for your call window if it opens after the meeting starts, instead of giving up after one check. Microsoft Teams call windows (app and browser) are recognized, though Teams names still need a click on the speaker label, and a Zoom or Meet window that opens later is still picked up. Choosing a window yourself always wins over the automatic pick.
- Settings → AI is simpler: connect your Claude account or use the free local model, with API keys tucked under "Use an API key instead".
- Claude Desktop can now use your meeting transcripts: Settings → General → Connect to Claude → "Add to Claude Desktop", then reopen Claude (its "Add custom connector" only takes web URLs). Claude Code and other apps: the "Other apps" menu.
- AI notes for long meetings now include what was decided in the middle of the call. With Claude or OpenAI the whole meeting is used; on Macs with 32 GB of memory or more, local AI reads meetings up to about 90 minutes in full (was about 40).
- Regenerating a meeting's notes now uses the goal and participants you saved for that meeting, so owners and names come out right.
- Prepare a call before it starts, if you want to: right-click Start meeting and choose "Prepare next call" to set a goal, who's on the call and questions to cover, then Save for later or start right away. Saved prep shows as a small "Next call" card; nothing appears if you never use it. Start meeting is still one click, and your questions tick off live as you ask them. Questions to Ask moved here from Advanced.
- A meeting's goal now applies only to that meeting instead of carrying over to the next one.
- The home screen now shows what needs your attention: open follow-ups from your meeting notes from the last two weeks (tick one off right there), meetings whose notes you haven't looked at, and recent meetings with no AI notes yet. The meeting list stays in the sidebar.
- Edit a meeting's notes yourself: click Edit notes on the Notes tab, fix or add anything, and save. If you later click Regenerate with AI, MeetMouse asks before replacing your edits.
- Redo one section of your notes with AI (the summary, a topic, or the next steps): regenerate it, make it shorter, add anything missing, or give your own instruction. The rest of your notes stay as they are.
- Recording is lighter on your Mac. The floating bubble now has a solid background instead of see-through blur and its level bars hold still, which cuts most of the screen-drawing work during a call; long transcripts also use less memory. The bubble's "speaking" colour can take up to a second to clear.
- Transcription uses less processor time with microphones that run at 44.1 kHz (many Bluetooth and USB mics).
- In a one-on-one, the notes written right after the call now use the other person's name for owners and who said what, the same as when you regenerate them. They used to see "Them".
- Speaker names stay on the right lines after call audio or the microphone drops and reconnects mid-meeting. Before, names after the reconnect could land on the wrong lines for the rest of the call.
- The live meeting screen uses less of your Mac during long calls: it no longer redraws every coaching card once a second, and questions you planned to ask are checked against new speech only.

## 0.34.0 — 2026-11-04

- Speaker name suggestions now appear right beside the talk bubble with Yes and No buttons, so you can confirm a name during the call without opening MeetMouse.
- Speaker snapshots no longer misread a capital I as a lowercase L in names (for example, "lvan" instead of "Ivan").
- Speaker snapshots recognize the standalone Google Meet app. The window chooser shows detected calls first, with an option to select the call you switch to.
- Speaker snapshots can read Google Meet’s blue speaker outlines as well as Zoom’s green/yellow outlines. Participant names must be visible; matches still need your confirmation.
- Speaker-name settings now explain Zoom’s name-visibility option. When all snapshots miss the names, MeetMouse explains how to name a speaker manually.
- Calls now run lighter by default. New installs start with advanced live coaching off, so no large AI model downloads or runs during calls, and built-in nudges still work. A setup checklist on the home screen offers your Claude account or a local model for AI notes after each call. Want AI nudges during calls? Turn on advanced live coaching in Settings → AI, which now shows what it costs in memory on your Mac. Existing installs keep their current setting.

## 0.33.1 — 2026-10-27

- When a call plays through your Mac's built-in speakers, MeetMouse now shows a one-line tip to use headphones. Without them your mic also hears the other side, so their words can show up as yours or both sides can blend into one block. Dismiss it with the x for that meeting.

## 0.33.0 — 2026-10-21

- Press Control–Command–M from any app to open MeetMouse while it’s running in the menu bar. Disable the shortcut in Settings → General.
- Right after a meeting's notes are ready, MeetMouse offers once to copy a private link to send them to the people in the meeting. Dismiss it and it won't ask for that meeting; dismiss it three meetings in a row and it stops asking.
- Shared notes pages now credit MeetMouse with a small link to the site.
- Invite links now send friends straight to the free download.

## 0.32.1 — 2026-10-19

- When your free week of unlimited meetings ends, MeetMouse tells you once (3 free meetings a week from here, notes never locked) instead of waiting until a meeting won't start.

## 0.32.0 — 2026-10-18

- MeetMouse is now free. New installs get unlimited meetings for the first week, then 3 meetings a week (resets Monday). Your notes, transcripts and search are never locked. For unlimited meetings, invite 2 friends with your link (Get MeetMouse Unlimited, in the menu bar or sidebar), pay $20 once, or enter an AppSumo code. Everyone who installed MeetMouse before this version keeps unlimited automatically.
- Fixed meetings not stopping automatically after a Zoom call. Zoom 7 (Zoom Workplace) renamed its windows' owner, so MeetMouse never saw the meeting window and could not tell the call had ended; the meeting window is now recognized by the app's identity instead of its display name. Automatic speaker snapshots find the Zoom 7 window again for the same reason.
- Shared meeting notes now live at meetmouse.com links. Links created earlier on rhinovoice.app keep working.
- If the other side of a call goes silent because macOS stopped delivering system audio — a headset connecting mid-call, a display sleeping, or a locked screen — MeetMouse now rebuilds the capture automatically and keeps trying until it returns. Before, the rest of the call could be missing the other person with "Listening (you + them)" still showing.
- Speaker snapshots can now name the other person on one-on-one Zoom calls with no speaker highlight, such as while they share their screen. Add your name under Settings → General → Speaker names so MeetMouse can tell your tile from theirs. The name still needs your confirmation.

## 0.31.0 — 2026-10-08

- Optional automatic speaker snapshots: enable once to detect your meeting window and suggest speaker names each meeting. Images stay on-device and are discarded; names still need confirmation.

- Speaker snapshots now explain when no visible names were read and that suggestions require a reliable voice match, instead of implying that suggestions are ready.

- MeetMouse now warns you when it can't hear your microphone — for example when microphone access is off or your Mac's selected mic is silent (a MacBook's built-in mic is off with the lid closed). Before, your side of the meeting could go missing from the transcript with no sign anything was wrong.

## 0.30.0 — 2026-10-06

- Optional speaker snapshots: automatically detect your meeting window to help match visible speaker names to voices. Up to six snapshots are read on-device and discarded; suggested names need your confirmation.

## 0.29.0 — 2026-10-05

- Fixed an echo-filter issue that could remove your replies when they reused words from the other speaker’s question, including French coaching conversations.
- Multi-language meetings: choose "Auto-detect" to transcribe any of the 25 supported languages, even several in one call. Change the language in one click under Start meeting, from the Meeting Detected pill, or mid-meeting from the meeting header; your recent languages stay at the top. AI notes can follow the meeting's language or always be written in English.

## 0.28.0 — 2026-10-01

- The talk bubble now defaults to a slim, rounded vertical shape on the right edge of your screen. Choose Floating or Right edge and Horizontal or Vertical in General settings; your saved choices are preserved.
- AI notes now generate automatically after meetings even when live AI coaching is off or could not load. If AI is unavailable, a basic recap remains available.

## 0.27.1 — 2026-09-28

- Ending a meeting now always opens its notes. Previously only the first meeting after launching the app did; later ones went back to the home screen.
- Double-click the meeting bubble to open MeetMouse.
- Removed the extra stop button from the top of the live meeting view. End a meeting from the Stop button in the sidebar or the menu bar.

## 0.27.0 — 2026-09-25

- Delete saved meetings from their detail view, with confirmation and cleanup of the local transcript, notes, and chat.
- Meeting titles now describe the purpose, confirmed participants, and company context instead of guessing names from repeated words. Regenerating notes upgrades old keyword titles while preserving manual renames.
- The meeting bubble's activity bars move faster and more smoothly.

## 0.26.0 — 2026-09-25

- Local AI coaching no longer reserves transcription memory twice at meeting startup, allowing smaller models to run with less available memory. Model selection labels now distinguish installed models from running AI.
- The floating meeting overlay is now a compact bubble with a timer, speaker-colored activity bars, and vertical talk-share edges. Coaching nudges and warnings still expand when needed.
- Connect your Claude subscription in Settings → AI to power coaching, meeting reviews and chat through Claude Code, with no API key required. Text sharing remains opt-in; audio stays on your Mac.
- Finished meetings open directly to Notes, including when you reopen the window after a call.

## 0.25.2 — 2026-09-22

- Share notes now generates missing AI notes automatically, then creates and copies the private link with visible progress and retryable errors, without an extra confirmation.

## 0.25.1 — 2026-09-21

- Share notes is one click now: it creates and copies the private link right away and opens the ready-to-send screen, with no preview confirmation in between
- The AI provider control in the bottom-left of the sidebar is now a compact gear icon; hover it for the label

## 0.25.0 — 2026-09-21

- Meetings are now the home screen. A cleaner meetings list replaces the coaching dashboard as the starting view; coaching progress stays one click away in the sidebar
- Open a saved meeting and it lands in a dedicated AI chat: suggested questions, follow-ups, copyable answers, and a stop button. Chats save locally and restore when you return, and clicking an answer's timestamp jumps to that spot in the transcript. Notes, transcript, and coaching stay one click away
- Share meeting notes with an encrypted, expiring web link: click Share notes on any saved meeting. Only your curated notes and next steps go out — never the transcript, coaching, or chats — encrypted on your Mac before upload, and links expire after 30 days. Preview first, then copy or send; stop sharing anytime from the meeting or from Meetings → Shared links
- Recipients open shared notes without an account, can forward the link or copy the next steps, and see a small MeetMouse mention after the content
- Optional cloud AI: add a Claude or OpenAI API key in Settings → AI to run coaching, reviews, and Ask AI on a cloud model. Local stays the default. Meeting text is shared only after you opt in, audio is never uploaded, and keys live in the macOS Keychain on this device only
- Live view: larger transcript text with clearer speaker headings, a coaching pane that opens by default and can be hidden, and a slimmer sidebar you can hide to focus on the conversation. Scrolling back pauses auto-scroll; Back to live resumes it
- Meeting questions keep the topic of recent follow-ups, pull in more surrounding transcript context, and cite timestamps from the local model
- Post-meeting notes now refresh as soon as AI generation finishes, and watching the demo no longer blocks the Meetings and Coaching buttons

## 0.24.0 — 2026-09-17

- Speaker names now come only from the people you confirm in this call's setup. MeetMouse no longer reaches back to whoever you met with last time — that guest's name can't appear on live text, ASR hints, coaching prompts, saved titles, filenames, or transcript metadata for a call they weren't part of
- Naming one person no longer names everyone. Previously a single named voice was taken as proof of a one-on-one, so unassigned speech inherited that name; now a second detected voice suspends the guess and each speaker keeps their own label
- Saved voice profiles are cleaner: a speaker's voice clip now excludes other people's overlapping speech, so a crosstalk moment can't be learned as someone's voice. If less than three seconds of solo speech is available, no profile is saved rather than a bad one

## 0.23.1 — 2026-09-17

- MeetMouse now actually shows up as "MeetMouse" in Finder, the Dock, and Spotlight. If you updated from Meeting Coach, the app on disk kept its old `MeetingCoach.app` filename — it renames itself once on the next launch and reopens straight away. Settings, models, transcripts, permissions, and updates all carry over untouched

## 0.23.0 — 2026-09-16

- The app has a new name and face: MeetMouse, with a phone-listening gray mouse on NoahKagan green throughout the app and the same recognizable animal in the menu bar. Your settings, models, transcripts, and updates continue exactly where they left off
- If you had connected an AI agent, re-add it: the built-in MCP server moved with the rename. Open Advanced → Agent access and copy the new `claude mcp add` command — an older `meetingcoach` entry points at a path that no longer exists

## 0.22.0 — 2026-09-04

- Meeting reviews are now organized by topic: a NOTES section with a heading per subject discussed and dense factual bullets under each, plus NEXT STEPS with an owner on every item — instead of one flat list of takeaways. Long meetings fit whole: a 43-minute call is reviewed untrimmed
- Reviews stick closer to what was actually said: someone who was mentioned is no longer written up as if they spoke, and no deadlines are invented that nobody committed to. Reviews saved by earlier versions still open as before
- Search matches every word you type, in any order, and highlights each match — "pricing anna" finds the meeting where Anna raised pricing, however the words fell
- New "Ask AI" card in search results: ask a question across your saved meetings ("what did we decide about the launch date?") and get an answer that cites which meeting each point came from. Runs on your local model; if none is installed, or no meeting matches, it says so
- Open any saved meeting and ask it questions in the new ask bar at the bottom — answers come from that meeting's transcript and review only
- The AI model picker now shows each model's download size next to its name

## 0.21.0 — 2026-09-02

- New "AI coaching" toggle in Settings → Model: turn it off and MeetingCoach runs transcript-first — live transcript, speaker names, and built-in nudges keep working, but no AI model is loaded. Flip it off mid-call and the memory (~7 GB for the default model) comes back right away, not next session. "Generate AI review" on saved sessions still works on demand
- If the AI model is slowing your Mac, a 🐢 tip now appears in the main window and floating overlay with a one-click way to turn AI coaching off; the low-memory banner offers the same. Decline it three times and it stays quiet
- Transcripts now live in `~/Documents/MeetingCoach/transcripts/`, named by date and title (e.g. `2026-08-31T14-30_partner-sync_chad-anna.md`) so a file listing reads as a timeline, with a small `.json` file beside each one and a running `index.jsonl` — point Claude, ChatGPT, or any AI tool at that one folder and it gets transcripts and nothing else. Your existing sessions are copied in (never moved or renamed) the first time you launch
- Fixed one person showing up as two speakers in a one-on-one when you had saved them under two names (like "anna" and "Anna Jones"): their turns no longer flip between names, and short replies stay attributed. If two labels still look like the same person, a one-tap "sound like the same person" card merges them — transcript, timeline, and saved voice profile included
- Voice recognition now only looks for the people who are actually on the call (the guests you listed in pre-call setup, or your 4 most recent contacts) instead of everyone you've ever named
- The Coach suggestions card now says what clicking does — "Space it out" shows the real wait it proposes ("about 90s between repeats instead of 60s"), "Turn it off" / "Keep it" replace the vague Apply/Dismiss — and it no longer proposes spacing out a nudge that is already at its limit
- Fixed a fresh install occasionally running without AI coaching: if the first transcription-model download failed and you clicked Retry, the AI model download that was supposed to follow never started until the next launch

## 0.20.1 — 2026-08-18

- Picking a different AI model during a live session now says what actually happens: the session keeps the model it started with, and your new pick takes over from your next session — before, the change looked ignored
- The low-memory banner now tells you when a small model is installed and ready for your next session, instead of going quiet right after its download finishes

## 0.20.0 — 2026-08-14

- When the full AI coach cannot load because your Mac is busy or low on memory, the main window and floating overlay now say “Basic mode” instead of leaving you wondering why no AI nudges appear; built-in coaching keeps working
- MeetingCoach now tries smaller AI models you already downloaded before falling back to basic mode
- If you do not have a lightweight fallback yet, the low-memory banner offers a one-click ~2.1 GB download for future meetings without changing your preferred model
- Fixed named speakers occasionally losing their name on short replies in a one-on-one call when speaker detection briefly imagined an extra voice that never said anything

## 0.19.1 — 2026-08-13

- Fixed a crash that could quit MeetingCoach as a meeting started, when a headset or other microphone was still connecting. The app now gives the mic a moment to settle, and if it never becomes usable it says so instead of quitting

## 0.19.0 — 2026-08-13

- MeetingCoach now speaks your language: meetings can be transcribed in 25 languages — English plus 24 European languages, from Spanish and French to Ukrainian and Greek. Pick yours in Settings → General; by default it follows your Mac's language
- Non-English meetings use a new high-accuracy on-device engine (Apple Silicon, one ~600 MB download the first time). Your audio still never leaves your Mac
- Post-meeting notes and reviews are written in the meeting's language, and saved sessions remember their language — regenerating an old review keeps it
- In non-English meetings, live coaching sticks to what works in any language: talk time, voice share, and running over time. English meetings keep the full set
- The language you pick is locked in when a meeting starts, so changing it mid-call never scrambles a running transcript. Intel Macs stay English-only (explained right in Settings)
## 0.18.1 — 2026-08-11

- MeetMouse now checks how much memory is actually free once a call is underway — not just how much your Mac has — and picks a lighter model when your machine is busy. A 32 GB Mac with a lot already open no longer slows to a crawl mid-meeting
- If nothing can run safely, coaching continues without the AI parts instead of freezing your call, and it stays that way for the whole meeting rather than loading a model at the end
- A meeting now uses exactly one model from start to finish, and always releases it when the call is over — including when you stop before saying anything
- Models are no longer loaded speculatively when a meeting is detected: your Mac only holds one while a call is actually running

## 0.18.0 — 2026-08-11

- Naming speakers is now dependable: rename someone once and they stay named — including the words they said before the transcript learned to tell voices apart, and anything they say next. On a two-person call, naming the other person (or listing them in pre-call setup) labels the whole far side with their name; if a third voice joins, the transcript honestly goes back to numbered speakers
- Naming someone in the first moments of a call now still saves their voice — the app waits for enough speech and saves automatically, then keeps the fullest sample at the end of the call so future meetings recognize them
- Renaming a speaker after a session ends now updates the saved transcript too, so the name is still there when you reopen it
- The rename popover suggests people you've already named or met with — start typing and pick, or click a suggestion straight away
- Speaker names now show a pencil icon on hover and a one-time hint on your first real meeting, so it's obvious they're editable

- Updates now install themselves: they download quietly in the background and apply the next time the app isn't running — never during a meeting. No more missing a fix because an update popup got dismissed
- If an update has been waiting a few days (this app rarely quits, so it rarely gets the chance to install), the app offers it right after a call ends — at most once a day, and never while you're in one. The menu bar shows how long it's been waiting
- Prefer to review each update yourself? Settings → General → "Install updates automatically" turns the automatic behavior off; the menu bar dot still tells you when one is ready
- The app now records its version when it starts, so support questions get answered from your first log line instead of guesswork

## 0.17.1 — 2026-08-10

- A red dot on the menu bar icon shows when an update is waiting, with "Update available…" pinned to the top of the dropdown — so a dismissed update popup doesn't mean a missed update
- Fixed a crash on Intel Macs: the high-accuracy transcription model only runs on Apple Silicon, and starting a session on an Intel Mac could quit the app mid-meeting. Intel Macs now automatically use Apple's built-in transcription instead, and the app says clearly (during setup and in each session) that Intel isn't fully supported — reduced accuracy, no speaker identification. Intel Macs also no longer download the unusable 600 MB model
- The truth about FaceTime and phone calls on your Mac: macOS blocks every app from hearing them — including the microphone itself, which goes silent for other apps the moment a call connects. Previously the app pretended to listen anyway and blamed you for 100% of the talking; now it detects the call and tells you straight, with what actually works: answer on your iPhone on speakerphone near your Mac, or use Zoom/Meet for coached calls
- The microphone also now notices when it's receiving dead silence (a call grabbed it mid-session, a device glitch) and reconnects automatically instead of listening to nothing forever

## 0.17.0 — 2026-08-06

- FaceTime and iPhone calls taken on your Mac are now real meetings: they trigger the "Meeting detected" prompt just like Zoom, and call sessions are titled with the caller's name
- When a call's audio never reaches your Mac (you answered on the iPhone, or it's playing in a headset), the app now says "Can't hear this meeting" with how to fix it — instead of showing "Listening" over an empty transcript and then blaming a quiet room
- Sessions get real names: the AI review that reads your whole meeting now titles it — "Dana · pricing & renewal" instead of a word collage. Your own renames always win
- The AI model frees its memory (several GB) whenever you're not in a meeting — it loads the moment a meeting is detected and unloads after your recap is ready
- Lower processor use during calls: coaching skips AI passes when the conversation hasn't moved, and transcription stops re-reading long monologues every second
- Fixed: quiet speech close to the mic could be silently discarded as speaker echo

## 0.16.0 — 2026-08-06

- Phone calls on your Mac no longer silence coaching: handing a call to the Mac makes the iPhone's microphone the system input, which delivers nothing to other apps — the app kept saying "Listening" over an empty transcript. It now detects that and listens through the Mac's own microphone instead, whether the call started before or during your session
- Granola re-import now repairs meetings that came in empty: if an earlier import left a meeting without its transcript (a bug fixed in 0.12.0), importing the same export again fills the transcript in instead of saying "already imported" — your renames and notes stay untouched
- The Questions to Ask, Coaching Notes, and Model rows in Advanced now open with a click anywhere on the row, not just the tiny chevron

## 0.15.0 — 2026-08-05

- Fixed: switching audio devices mid-meeting (taking a phone call on your Mac, connecting AirPods, plugging in a headset) silently killed the microphone — the app kept saying "Listening" but stopped transcribing. It now detects the change and reconnects to your mic automatically

## 0.14.0 — 2026-08-05

- No more picking an AI model that's too big for your Mac: the app now knows how much memory you have — the model list only shows ones that will run well, the recommended download matches your machine, and the biggest models stay reserved for Macs that can handle them
- If a too-big model does end up selected (say, from before this update), you get a clear orange note in Settings and the app quietly uses your best-fitting installed model instead — no more whole-Mac freeze mid-meeting
- The AI model now loads when the app starts, not in the first minute of your call — meetings begin with coaching ready instead of your Mac straining right when the call gets going
- Under the hood: removed a chunk of leftover code from retired features, so the app is a little leaner

## 0.13.0 — 2026-08-05

- A fresh coat of paint everywhere: new AppSumo-yellow Go live button, cleaner type, and a simpler title bar — same layout and flow you already know
- Follows your Mac's appearance: light, dark, or auto — the new design now has a proper dark side
- Meeting reviews became real meeting notes: a headline-first summary, takeaways with the actual numbers and names, and next steps as "who — what — by when". Old sessions can be rewritten too — open one and hit "Regenerate with AI" in the Summary tab
- Fixed: if the AI model you'd selected was never finished downloading, every AI feature (reviews, name suggestions, smart nudges) silently did nothing — the app now uses whichever model is actually installed
- Sessions open in tabs — Transcript, Summary, Coaching — with Copy and Export (Markdown, plain text, or just the summary)
- The sessions list shows friendly dates instead of filenames, and "See all" reveals your full history
- Your Progress is the home screen again, redesigned to match

## 0.12.0 — 2026-08-04

- Granola import actually works now — validated against a real export: your meetings come in with their true titles, notes, and full searchable transcripts (the first version choked on the file format and imported empty shells)
- Naming a speaker sticks: tagging someone while they're still labeled "Them" saved nothing before (you had to wait for "Them 1") — now every tag saves their voice locally so future meetings can label them automatically
- Much lower CPU during meetings: a bug ran two transcription engines at once every session (Apple's engine on the other side's audio even when the fast Parakeet model was loaded), and transcription re-processed audio far more often than needed — both fixed, along with meeting detection scanning your windows every 2 seconds mid-meeting
- Sessions are now named after the real meeting when possible — the Meet tab or Zoom topic ("Weekly Sync") instead of a guessed "person · topic" — and search finds chats by name, not just by what was said
- The floating overlay behaves: it stays where you drag it (forever), closing it keeps it closed for the rest of the meeting, and Settings → General has a switch to turn it off entirely — nudges still show in the main window
- The meeting-detected pill stopped repeating itself ("& open MeetMouse" line removed), and a start that fails no longer silences the pill for the rest of that meeting
- Renaming a chat back to its date now sticks instead of a topic name reappearing

## 0.11.1 — 2026-08-04

- Fixed a crash when editing lists with a row deleted mid-edit — typing in a vocabulary term, pre-call participant, or custom coaching signal and removing a row could quit the app and lose what you typed
- Vocabulary edits now confirm themselves: a green "Saved" appears when a term is stored, and a hint tells you when a row still needs its "Corrected to…" filled in to save

## 0.11.0 — 2026-08-03

- New first-run checklist: the main pane walks you to your first coached meeting — two permissions with Grant buttons, both models downloading with real progress bars (they start on their own, no clicks), then "join a meeting"
- Coming from Granola? Export your meetings as a CSV in Granola, pick the file in Settings → General, and your notes become searchable MeetMouse sessions — on your Mac, like everything else
- The give-MeetMouse-to-a-friend prompt now waits for your second coached meeting instead of interrupting the glow of the first
- Fixed: at narrow widths the coach panel could clip its cards on both edges, cutting text mid-word — the panel now refuses to shrink past readable
- The sidebar's Advanced section starts open so Questions to Ask and Coaching Notes are visible, and the whole header row is clickable

## 0.10.1 — 2026-08-03

- MeetMouse now starts automatically when you log in (so it's ready after a restart) — turn it off any time in Settings → General → Startup

## 0.10.0 — 2026-07-31

- Coaching now stops when your meeting ends, even with a TV or podcast playing nearby — background audio no longer keeps the session (and the transcript) running past the call
- The other side's words now read as full sentences: transcripts save whole thoughts with one timestamp each, instead of shredded 1-3 word lines
- Stray "Siri" / "Hey Siri" pickups from a phone or HomePod in the room no longer land in your transcript
- Product names come out right: known garbles fix themselves ("app sumo" → AppSumo, "tidy cow" → TidyCal), and a rare bug that rendered English phrases in Vietnamese characters is repaired automatically
- Click a misheard word in the transcript to fix it — the word comes pre-filled, you type what it should be, and the fix applies on the spot, to the rest of the call, and to every future meeting (right-click a line for multi-word phrases); your term list lives in Settings → General → Vocabulary

## 0.9.2 — 2026-07-29

- First sessions now say when transcript accuracy is reduced: a banner during the call (and a note on the review) explains the high-accuracy engine is still downloading and will be ready next session — no more "why did it only catch random words?"

## 0.9.1 — 2026-07-29

- Give MeetMouse to a friend for FREE: grab an invite from the menu bar (you have 3) — one click copies a ready-to-send message with a code your friend redeems free on AppSumo
- After your first coached meeting, MeetMouse asks if you know someone who'd want it too

## 0.9.0 — 2026-07-28

- The transcript now tells remote speakers apart: on a group call, "Them" splits into "Them 1", "Them 2", … as each person talks
- Click any speaker's label to name them — the whole transcript relabels, and their voice is remembered on your Mac so future meetings greet them by name from the first sentence
- The coach spots names on its own ("Them 1 sounds like Sarah") and offers a one-click confirm — it never applies a name without you
- People you list in the call's goal form are recognized first
- Voice matching runs entirely on-device, like everything else — no audio or voice data ever leaves your Mac
- Tuned to stay light on long calls: less memory for audio, less work per second

## 0.8.3 — 2026-07-28

- Your Progress now counts real weeks: "this week" starts Monday, compared against all of last week — no more rolling 7-day windows that read like wrong numbers
- Coach suggestion cards now say exactly what Apply will do ("waits 50% longer between nudges", "starts watching for this next call") instead of leaving you guessing

## 0.8.2 — 2026-07-28

- Coaching Notes now actually learn from anything you paste: feedback from Claude or any AI tool gets read by your local model — known signals tune up, and brand-new patterns ("you keep selling after they've said yes") become proposed signals you approve on the Progress dashboard before the coach starts watching for them
- Installed models are recognized the moment the app opens — no more "Download Model" showing over a model you already downloaded
- Time-based nudges ("1min left", time check, overrun) now only run when you give the call a length — set it in the goal form, or pick a default for every call in Settings → General
- Questions to Ask clears itself when the call ends, ready for the next meeting's list — and still ticks off automatically as you ask them, with a tap to override either way
- "What was said" appears only on nudges that have an actual moment to quote
- The coach panel can be dragged much wider, and Progress tiles now say what they measure: your last 7 days vs the prior 7

## 0.8.1 — 2026-07-28

- Your post-meeting review is now about the conversation itself — the summary, key takeaways, and next steps come from what was actually said, decided, and promised on the call; coaching feedback lives only in "Next meeting focus"
- The Questions to Ask checklist is clickable during the call — tick a question off yourself, or untick one it marked by mistake (it stays unticked)
- "Great question" nudges now quote the question you asked and how they opened up — not a random slice from the middle of their answer

## 0.8.0 — 2026-07-24

- Your post-meeting review is now a proper card — summary, key takeaways, and next steps you can check off (they stay checked). Both the instant review and the AI review use it, and old saved reviews render in the same clean layout
- Sessions name themselves: "Lindsay · radar & group" instead of a date, worked out from who you talked to and what about, with the date shown alongside. Right-click to rename
- Click a session to read it right in the app — color-coded transcript, its review up top, and one click copies the whole meeting for Slack, email, or an AI tool
- New under Advanced: Questions to Ask — paste the questions you always want covered and they show as a live checklist that ticks off as you ask them (per-meeting questions live in the goal form)
- Nudge cards can show the exact words behind a nudge ("What was said"), say what window they're judging ("last 5 min"), and take thumbs up/down feedback
- The floating overlay returns if you closed it mid-meeting and moves to the screen your call is on; praise stays up a little longer
- Joining a Google Meet in the browser now prompts in about 10 seconds (was 40) and the prompt names the platform — Meet, Hangouts, or Zoom-in-browser
- Coaching Notes now save on their own — tell the coach "watch my talk time" without pairing a transcript
- Agent access (MCP) setup moved to Settings → General

## 0.7.0 — 2026-07-21

- A calmer, simpler MeetMouse: the live transcript is now the main event, with your talk-time split and elapsed time shown as quiet ambient info — not warnings
- Far fewer interruptions: only a handful of high-value nudges fire by default (talk time, one question at a time, action items, locking a real date, one genuine win). Everything else moved to Coaching Style, off by default — re-enable any signal you miss
- Zero setup to start: no goal step, no AI-nudges toggle, no focus picker. Goal setup and coaching customization live under Advanced; AI nudges and the meeting summary switch on automatically when a local model is installed
- Your recap now generates itself when you stop — summary, action items, and talk split, no button
- Search your chats: one search box over every saved conversation, grouped by meeting with the moment highlighted
- Connect Claude and other AI agents to your meetings: a built-in MCP server lets agents list, search, and read your saved transcripts — fully local, over stdio, nothing leaves your Mac. Setup: open Advanced → Agent access → copy the `claude mcp add` command (or point your agent at `MeetMouse.app/Contents/MacOS/meetmouse-mcp`)

## 0.6.3 — 2026-07-20

- Stopping a session keeps your whole transcript on screen — including the words you were still saying when you hit Stop (they now land in the saved session too)
- Nudges and Transcript panes are back to clean white; the warm tint stays in the sidebar only

## 0.6.2 — 2026-07-20

- Coaching now reliably stops when your meeting ends — saying goodbye right before hanging up no longer made it miss the ending
- No more "You're still talking" while you wait alone for others to join
- Your saved coaching notes now actually tune the coach — pasted feedback teaches the signals it names, and the save button shows what it learned
- A calmer, lighter look: warm paper background, serif titles, quieter nudge cards, and human signal names ("Stacked Qs", not "stackedQuestions")

## 0.6.1 — 2026-07-20

- New recommended AI model: Qwen 3.5 — sharper coaching judgment, faster on Apple Silicon, and a smaller download
- Model catalog refreshed: Qwen 3.5 in three sizes and IBM Granite 4 added, older models retired

## 0.6.0 — 2026-07-20

- New: auto-start coaching — turn it on and coaching begins by itself when a meeting is detected, after a 10-second cancelable countdown
- Meeting-end detection got smarter: coaching stops within seconds of leaving a Zoom, Meet, or huddle — and never cuts you off mid-sentence
- Nudges quiet down when you ignore them, in the moment and over time
- Copy the whole transcript with one click after a call
- Settings got tabs: pick where transcripts are saved, and your stats live next door
- Clearer warning when the app can only hear your mic
- Faster and lighter, especially in hour-long sessions

## 0.5.8 — 2026-07-17

- Everything now lives in one main window — no more separate windows to juggle
- Coaching stops automatically when your meeting ends

## 0.5.7 — 2026-07-17

- Slack huddles are now detected
- Dictation no longer triggers "meeting detected"
- Meetings in the browser (Meet, Zoom web) are detected more reliably
- New here? The progress pane now walks you through your first session in three steps
- Fixed a crash when notification permission was denied

## 0.5.6 — 2026-07-17

- Meetings are detected on any microphone, not just the default input
- New: launch MeetMouse at login
- Quit straight from the menu bar dropdown

## 0.5.5 — 2026-07-17

- Meeting auto-detect is now ON by default for fresh installs
- Updates arrive faster — the app checks hourly instead of daily
- The Coaching Style sheet closes itself after a successful save

## 0.5.4 — 2026-07-17

- Transcript export now uses a Zoom-style format, and speaker turns split cleanly at speaker boundaries
- The local AI engine restarts itself if it ever dies mid-session

## 0.5.3 — 2026-07-17

- The meeting-detected card gains a hover-to-reveal close button

## 0.5.2 — 2026-07-17

- A redesigned, more polished meeting-detected card
- Send feedback straight from the menu bar dropdown

## 0.5.1 — 2026-07-17

- Sessions start instantly — no more waiting on the transcription-model download; the higher-accuracy engine fetches in the background and takes over next session
- Coaching styles work without a local AI model via built-in presets
- Fixed wall-of-text transcripts when running mic-only

## 0.5.0 — 2026-07-17

- New to MeetMouse? A short demo replays a sample meeting with real nudges on first launch — no mic, no permissions, no downloads
- Live talk meter: a thin You/Them bar in the overlay and transcript shows your share of the conversation as it happens (orange past 65%)
- Reviews work without an AI model: an instant on-device review appears after every session; the AI review remains when a model is installed
- Share your recap: copy or share the post-meeting review (summary, talk ratio, commitments) straight to Slack or email
- Make the coach yours: the new Coaching Style panel turns a plain-English description ("coach me to stop rambling") into your own rubric — toggle any signal, tune how eagerly it fires, add custom signals the AI watches live
- The coach now improves itself, with your approval: it proposes rubric changes backed by your feedback ("you rated this Wrong 8 of 10 times — turn it off?"); nothing changes silently
- Your progress lives in the main window: day streaks, week-over-week nudge and talk-share trends, top patterns, and up to two focus goals that sharpen the signals you care about
- Tell it your role: coaching setup tunes the rubric to how you sell, manage, or run meetings
- Meeting auto-detect (off by default): a menu bar icon offers "Start coaching?" when a meeting app and your mic go live — recording never starts without your click

## 0.4.8 — 2026-07-16

- Export your transcript: after a session ends, a small download button appears at the top of the transcript panel — click it to save the transcript as a text file

## 0.4.6 — 2026-07-14

<!-- 0.4.5 was never tagged, so its notes ship here — updaters come from 0.4.4. -->

- The coach now praises too: green nudges reinforce your best moves the moment they happen — a great open question that gets them talking, handing someone the decision, refocusing a drifting room, locking commitments, and reflecting their point back
- Much more accurate transcripts — a new on-device engine (Parakeet) replaces Apple's speech recognizer. Still 100% on your Mac; downloads a ~600 MB model on first session (falls back to the old engine if the model can't load)
- Fixed: the other side's voice no longer bleeds into your ("You") side of the transcript when you're on speakers — measured on a real call, wrong-speaker words dropped from ~3,800 to ~500
- Their side of the transcript now comes through in full sentences instead of 2-3 word fragments, and stops dropping quiet words
- Fixed: large blank spaces between transcript lines, and lines duplicating once speakers were identified

## 0.4.4 — 2026-07-08

- Fixed: transcripts turning into garbled fragments during calls (a 0.4.3 regression)

## 0.4.3 — 2026-07-08

- Fixed: starting a session no longer reduces your call or system volume at all
- Smoother transcripts — sentences no longer get chopped into fragments during pauses
- The mic no longer switches into "call mode" when a session starts

## 0.4.2 — 2026-07-08

- Fixed: starting a session no longer makes the rest of your Mac's audio very quiet
- Transcripts now tell speakers apart — turns are labeled Speaker 1, Speaker 2, … on phone and in-person calls, processed 100% on your Mac
- Words appear in the transcript as you say them, instead of arriving in delayed chunks
- Fixed: transcription silently produced nothing on some microphone setups
- Fixed: high CPU usage when no audio was flowing
- Adding participant names in Pre-Call Setup now improves how accurately they're transcribed
- Fixed a large blank gap that could appear in the transcript pane

## 0.4.1 — 2026-07-07

- Fixed: downloading a model on first launch no longer fails with "Could not connect to the server"
- Fixed: the recommended gemma4 models can now actually be downloaded (updated built-in AI engine)
- Download problems now show a clear error message instead of silently doing nothing
- The app no longer leaves its AI engine running after you quit

## 0.4.0 — 2026-07-03

- Simpler pre-call setup: meeting type is inferred, participants suggested as chips

## 0.3.0 — 2026-07-03

- App version shown in the sidebar footer is now always accurate
- Downloads are now fully signed end-to-end
- First release with automatic updates — the app now updates itself

## 0.2.0 — 2026-07-02

- New coaching signals from real-meeting testing: parked questions, vague answers
- Turn-based signal engine with meeting types and adaptive thresholds
- Dual-pipeline speaker detection: your mic vs. their audio — no more guessing
- Benchmark harness: coaching quality is now scored against ground truth
- Simpler interface: training panel removed, trends moved to Settings (⌘,)
