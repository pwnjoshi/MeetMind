# Recording and post-processing plan

Apple Speech provides the live preview. WhisperKit transcribes completed 30-second audio chunks alongside it when the phone can keep up. After Stop, Manent fills any remaining transcript gaps, compares the two transcripts, separates speakers with FluidAudio, and uses Qwen3-1.7B to check context and write the minutes.

This plan uses the existing rolling audio writer and WhisperKit preprocessing worker. The main changes are to persist finalized Apple Speech captions, make WhisperKit chunk processing automatic when resources allow, and replace full Qwen analysis during recording with a post-Stop pass over the corrected transcript.

## While recording

1. **Record continuously and display Apple Speech captions.** Save the original audio as the source of truth. Store finalized Apple Speech phrases with start and end times on the saved audio clock, including across pauses and resumes. Mutable partial captions stay in the live view.
2. **Transcribe each completed 30-second chunk with WhisperKit.** Schedule this automatically without a separate user setting. Use one serial worker and persist completed timestamped results. If the phone is hot, in Low Power Mode, short on memory, or falling behind, defer unfinished windows to after Stop. Keep recording and Apple Speech responsive.
3. **Keep the live path lightweight.** Finalize caption text and save timestamps during capture. Defer Qwen context checks, transcript correction, speaker separation, and full meeting analysis until after Stop. If caption cleanup is useful during capture, limit it to formatting so it preserves what the recognizer heard.

## Live Hindi–English switching within a sentence

Target output for a single sentence with no deliberate pause: “कल client meeting में we need to review the budget, फिर मैं notes भेज दूँगा।” Preserve Hindi in Devanagari and English in Latin where the audio supports it. Apply this in Hindi + English mode.

1. **Align both live recognizers on the recording clock.** Keep Apple Speech's Hindi and English word timestamps. Match overlapping words or short spans, allowing one recognizer's word to align with several words from the other. The current phrase-level language choice and loanword spelling rule are the baseline.
2. **Choose short spans inside the phrase.** Keep a stable Hindi or English span until the competing recognizer has coherent evidence over several neighboring words. Allow a switch without a pause or new sentence. For isolated names and acronyms, require a close timestamp match and agreement on the spoken word before changing its script. Keep the current reading when alignment is ambiguous. Never print both readings over the same audio.
3. **Keep the live display responsive.** Only revise the current uncommitted portion while both recognizers are still updating. Commit agreed spans after a short, bounded wait and preserve the committed prefix. Save the finalized mixed-script caption on the same clock for comparison with WhisperKit after Stop.
4. **Benchmark Nemotron separately.** Compare FluidAudio's Nemotron 3.5 Streaming Multilingual model with the Apple Speech approach on the same iPhone and same audio. Test Hindi-to-English-to-Hindi switches, short English inserts, names and numbers, fast speech, and background conversation. Measure words lost at switches, duplicate words, script errors, time to stable captions, and impact on recording. Keep Apple Speech available as the fallback if Nemotron is adopted.

## Selectable Nemotron live-caption trial

- Add a **Live caption engine** selector in diagnostics with **Apple Speech** and **Nemotron 3.5 Streaming Multilingual 0.6B (Experimental)**. Start with the full-vocabulary 1120 ms Core ML variant in automatic language mode. Keep Apple Speech as the default. Confirm the pinned FluidAudio APIs and model assets on the device before making Nemotron selectable.
- Show model availability and download progress. Use verified local model files and allow Apple Speech to continue when Nemotron is unavailable. Capture the chosen engine at recording start. In benchmark mode, report the engine that actually ran and mark a fallback as a failed trial rather than attributing Apple Speech results to Nemotron.
- Add a local replay comparison that feeds the same saved audio to both streaming engines at recording speed, one engine at a time. Capture finalized text, time to stable captions, dropped and duplicated words at switches, script errors, names and numbers, peak memory, and recording responsiveness. Use a separate live capture for microphone and recording responsiveness checks.
- Use one saved real meeting on the iPhone as a recurring reference. Pick it on the phone, then pin that exact recording locally for subsequent runs. Keep the audio and transcript out of Git and CI, and preserve the saved meeting. Hand-check representative Hindi-to-English and English-to-Hindi passages against the audio so we can score both engines fairly.
- Run the exact mixed-script acceptance sentence as a controlled test alongside the reference meeting. Keep it separate from the real-meeting score so we can tell whether an engine handles both a known switch pattern and natural conversation.

## Fix Show Transcript

- Reproduce the reported issue on the iPhone. Check both **Show Transcript** during recording and the **Transcript** entry in a saved meeting to identify which path fails.
- During recording, make the control reliably reveal or hide the live captions. When revealed, show the latest text immediately, continue displaying finalized and in-progress captions as they arrive, and keep the panel accessible through pause, resume, rotation, and larger text sizes. If captions have yet to arrive or the selected recognizer is unavailable, explain that state in the panel.
- In a saved meeting, open the timestamped transcript from the meeting record. Show an explicit processing or failure state when final text is unavailable. Verify that completed text appears when processing finishes and remains accessible after reopening the meeting or relaunching the app.
- Test the live transcript control with Apple Speech and Nemotron once both engines are available. Use the reference meeting to verify opening the saved transcript and playing audio at a transcript timestamp. Use a fresh recording for toggling the live panel before speech, during speech, and after pause and resume.

## After Stop

1. **Save the recording and assemble WhisperKit's transcript.** Reuse completed chunks from the same recording and transcribe the uncovered audio, including the final partial chunk and any deferred windows. Avoid decoding a window twice if its completed result is already available. If all usable audio is already transcribed, skip a full-file decode.
2. **Compare Apple Speech with WhisperKit.** Match finalized Apple Speech phrases to WhisperKit word timestamps with an initial tolerance of ±0.75 seconds. Align words in order and ignore formatting-only differences. Prioritize missing speech and discrepancies involving names, acronyms, numbers, dates, or negation. With no usable live captions, continue with WhisperKit's saved-audio transcript.
3. **Retry disputed audio only.** Confirm an apparent gap contains speech. Add about one second of context on each side, start with an eight-second clip limit and a four-clip budget per meeting, and merge nearby disputes when they fit. Reuse the WhisperKit session. Keep both disputed spellings out of the retry prompt. Preserve the original wording on retry failure.
4. **Separate speakers with FluidAudio.** Run diarization on the full recording and align voice labels with the transcript timestamps, including recovered speech. Keep overlapping or uncertain words reviewable, and keep voice labels separate from verified names and action owners.
5. **Check the disputed wording with Qwen3-1.7B.** After releasing the audio engines, give Qwen the original WhisperKit words, the Apple Speech alternative, the audio retry, and up to two nearby lines on either side. Ask it to keep the wording, suggest a specific replacement, or mark it unclear. Apply a replacement only when the retry supports it at the same timestamp and its neighboring words align. Keep edits local to the disputed span and preserve its audio and speaker links.
6. **Generate meeting minutes.** Reuse the Qwen session for fact extraction and writing. Base the summary, agenda, discussion, decisions, and actions on the corrected speaker-labeled transcript. Cite source passages and keep disputed names, amounts, dates, decisions, and owners out of generated claims until confirmed.

## How discrepancies are corrected

- **Fix formatting directly.** Normalize spacing, casing, and punctuation where the spoken meaning stays the same.
- **Correct disputed words and missing phrases.** For each flagged span, Qwen ranks the Apple Speech, WhisperKit, and retry readings using the surrounding transcript. It can also propose a spelling from context. Manent automatically replaces, inserts, or removes words only when the audio retry supports that exact edit at the disputed timestamp. Keep the rest of the sentence and speaker attribution intact.
- **Flag unresolved discrepancies.** If the audio is inconclusive, keep the original wording and attach the alternative to the timestamp for review. Withhold disputed names, amounts, dates, and meaning-changing words from the minutes until confirmed.
- **Keep corrections reviewable.** Store the original and corrected text, timestamp, and reason for each applied edit so the user can listen back and undo it.

## Meeting-wide decisions, actions, and summary

Run these stages after transcript correction and speaker labeling. Reuse the Qwen session across the analysis stages where possible. Keep quotes and turn IDs attached from extraction through the final minutes.

1. **Extract events from each transcript chunk.** Capture what happened before settling what belongs in the minutes. For actions, capture requests, assignments, acceptances, refusals, transfers, deadline changes, cancellations, completions, and conditions. For decisions, capture proposals, approvals, rejections, deferrals, and reversals. Preserve the speaker label, timestamp, exact quote, and any explicitly stated owner or deadline.
2. **Reconcile events across the meeting.** Build a chronological timeline of related events and fetch nearby transcript turns when a reference such as “it” or “the follow-up” needs context. Apply a later update only when its evidence links it to the same task or decision. Preserve an earlier deadline only when the transfer or change leaves it in effect. Keep distinct tasks separate, preserve unresolved alternatives, and surface conflicts for review. For example, “Maya, send the partner deck by Friday” followed by “I’ll send the same deck on Monday” from verified speaker Rahul yields one active task for Rahul on Monday. Keep both citations with the change history.
3. **Write stand-alone actions and decisions.** An action title names the verb and deliverable. Add its recipient, purpose, condition, or other details when they are stated and needed to understand the work. For example, turn “Share the follow-up by Monday” into “Share the follow-up on the partner pilot with the onboarding team” only if the transcript supports the subject and recipient. Store Monday in the due-date field. If “the follow-up” has multiple possible meanings, flag the task for review with its quote. Leave unknown owners and deadlines blank. A decision states what was agreed, any stated scope or conditions, and the reason when supported. Pending proposals stay open.
4. **Write a meeting-wide summary from the reconciled facts.** Lead with the central topic and the most meaningful outcome. Include relevant rationale, blockers, next steps, and open questions when supported. Let the meeting determine the emphasis. For a decision meeting, lead with the decision. For a status meeting, lead with progress and blockers. Keep sentence-level references to the underlying facts.

### Two quality checks before saving

1. **Evidence and consistency.** Check each decision, action, and summary claim against the cited facts and their transcript turns. Verify names, deliverables, numbers, dates, conditions, and status. Check that later confirmed changes supersede earlier items, and that an action title can be understood without reading the whole transcript. Remove unsupported details or flag them for review. Keep speaker names separate from action ownership.
2. **Completeness and readability.** Compare the draft with the reconciled list to catch missed key decisions, actions, blockers, or unresolved issues. Remove repetition, make vague references specific where supported, and check that the overview explains what happened and why. If a revised sentence fails the evidence check, use the verified structured wording for that part.

## Implementation and verification

- **First**, persist finalized live captions on the saved audio clock and update the recording worker to defer Qwen meeting analysis until Stop.
- **Second**, verify chunk reuse and add timestamp comparison, bounded retries, and context checks in the saved-meeting pipeline.
- **Reference meeting.** Compare similar-sounding terms against the audio. Check that a short reply retains its speaker label and that ownership stays open if the recording is unclear.
- **Hindi.** Check whether the missing budget discussion is recovered. Confirm the amount from the recording before including it in the minutes.
- **iPhone performance.** Compare time from Stop to transcript and to minutes, peak memory, and capture responsiveness on a longer meeting. Test pause and resume alignment, Low Power Mode, skipped chunks, and recordings without usable live captions.
- **Minutes quality.** Test assignments, refusals, transfers, deadline changes, cancellations, and decision reversals across chunk boundaries. Include ambiguous follow-ups, meetings with no decisions, and summaries that omit important facts. Score missed items, unsupported claims, and incorrect owners or deadlines alongside readability.
