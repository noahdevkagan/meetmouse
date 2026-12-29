#!/bin/bash
# Session-lifecycle gate: compiles the app's REAL LiveSessionViewModel
# (stubs only for audio hardware / Yams-dependent leaves — see stubs.swift)
# and proves the transcript pane's data survives Stop. Regression test for
# the 2026-07-20 "hit Stop, transcript vanished" bug.
set -euo pipefail
cd "$(dirname "$0")/../.."

SRC=MeetingCoach/MeetingCoach
OUT=tests/session/.build
mkdir -p "$OUT"
swiftc -O -o "$OUT/sessioncheck" \
  tests/session/team-deletion.swift \
  "$SRC/Models/TeamSpace.swift" \
  "$SRC/Models/WebSharing.swift" \
  "$SRC/Views/TeamViews.swift" \
  "$SRC/Views/Dorado.swift" \
  tests/session/main.swift \
  tests/session/visual-speakers.swift \
  tests/session/stubs.swift \
  "$SRC/ViewModels/LiveSessionViewModel.swift" \
  "$SRC/Engine/SignalEngine.swift" \
  "$SRC/Engine/TranscriptAnalysis.swift" \
  "$SRC/Engine/TranscriptCleanup.swift" \
  "$SRC/Engine/TuningTypes.swift" \
  "$SRC/Engine/AdaptiveThresholds.swift" \
  "$SRC/Engine/NudgeBackoff.swift" \
  "$SRC/Engine/SemanticCoach.swift" \
  "$SRC/Engine/SpeakerNameInference.swift" \
  "$SRC/Engine/VisualSpeakerCapture.swift" \
  "$SRC/Engine/MeetingWindowHeuristics.swift" \
  "$SRC/Engine/VisualSpeakerEvidence.swift" \
  "$SRC/Engine/FinalSpeakerPass.swift" \
  "$SRC/Engine/NotesBackfill.swift" \
  "$SRC/Engine/OllamaClient.swift" \
  "$SRC/Engine/AIProvider.swift" \
  "$SRC/Engine/AIClient.swift" \
  "$SRC/Engine/ClaudeAccount.swift" \
  "$SRC/Engine/TalkStats.swift" \
  "$SRC/Engine/Mclog.swift" \
  "$SRC/Engine/UIPerf.swift" \
  "$SRC/Engine/MicSilenceMonitor.swift" \
  "$SRC/Engine/ShortEchoGate.swift" \
  "$SRC/Engine/DiarizerIntake.swift" \
  "$SRC/Engine/EchoFilter.swift" \
  "$SRC/Engine/TranscriptReconciler.swift" \
  "$SRC/Engine/OutputRoute.swift" \
  "$SRC/Engine/DemoScript.swift" \
  "$SRC/Engine/PromptBuilder.swift" \
  "$SRC/Engine/MeetingAsk.swift" \
  "$SRC/Engine/DeterministicReview.swift" \
  "$SRC/Engine/TranscriptParser.swift" \
  "$SRC/Engine/PendingProfileSaves.swift" \
  "$SRC/Engine/VoiceProfileStore.swift" \
  "$SRC/Engine/VoiceClipSelection.swift" \
  "$SRC/Models/ParticipantStore.swift" \
  "$SRC/Models/Utterance.swift" \
  "$SRC/Models/Nudge.swift" \
  "$SRC/Models/MeetingReview.swift" \
  "$SRC/Models/MeetingLanguage.swift" \
  "$SRC/Models/TranscriptLanguageDetector.swift" \
  "$SRC/Engine/PlatformSupport.swift" \
  "$SRC/Models/PreCallContext.swift" \
  "$SRC/Models/TrainingExample.swift" \
  "$SRC/Models/FocusGoals.swift" \
  "$SRC/Models/AppSupport.swift" \
  "$SRC/Models/UsageGate.swift" \
  "$SRC/Models/ReferralLink.swift" \
  "$SRC/Models/TranscriptSearch.swift" \
  "$SRC/Models/SessionCheckpoint.swift" \
  "$SRC/Models/TranscriptStore.swift" \
  "$SRC/Models/MeetingNotesFile.swift" \
  "$SRC"/Engine/Signals/*.swift
"$OUT/sessioncheck"
