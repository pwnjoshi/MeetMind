import Foundation

/// A cleaned, evidence-preserving representation used by the app's minutes,
/// task review, export and Vidur surfaces.
public struct ReducedMeetingAnalysis: Sendable {
    public let executiveSummary: String
    public let discussion: [SupportedPoint]
    public let decisions: [SupportedPoint]
    /// Undecided, hypothetical or still-open matters. Never mixed into decisions.
    public let openIssues: [SupportedPoint]
    public let tasks: [SuggestedTask]
    public let checkpoint: MeetingAnalysisCheckpoint
    /// Topics the meeting covered, in order of appearance, derived from agenda statements,
    /// topic shifts and open issues. Short Title-case phrases for an editable agenda.
    public let agendaTopics: [String]
    /// Document-grade minutes: topics with outcomes, formal resolutions, contextual actions,
    /// formal open issues, suggested attendees and an English executive summary.
    public let minutes: MinutesContent
}

/// Converts independent chunk outputs into one coherent meeting record. It does
/// not invent facts: every retained or supplemented item carries an exact quote
/// from a transcript turn and remains subject to user review.
public enum MeetingAnalysisReducer {
    /// - Parameters:
    ///   - participants: Named attendees. Only these names (or a name written in the
    ///     sentence itself) can become a task owner.
    ///   - speakerNames: Maps a transcript speaker label to the attendee the user named,
    ///     so first-person commitments ("I will ...") can receive an owner.
    public static func reduce(_ checkpoint: MeetingAnalysisCheckpoint, participants: [String] = [],
                              speakerNames: [String: String] = [:], meetingDate: Date? = nil,
                              timeZone: TimeZone = TimeZone.current) -> ReducedMeetingAnalysis {
        let verifiedTurns = checkpoint.excludingUnresolvedCaptions(from: checkpoint.turns)
        // A vocative ("Pawan, ...") names the next voice; a self-introduction names the current one.
        let speakerNames = SpeakerNameInference.infer(turns: verifiedTurns, participants: participants,
                                                      speakerNames: speakerNames)
        let context = ExtractionContext(participants: participants, speakerNames: speakerNames)
        // Every check reads the spoken words. Where a Hindi turn has a checked English translation, the model's
        // English discussion and decisions may also be matched against that translation (`glossed`); task checks
        // never are, so translation cannot change which tasks are found.
        let grounding = Grounding(turns: verifiedTurns, translations: checkpoint.translations)
        let hindi = HindiMeetingExtractor.analyze(verifiedTurns, context: context)
        let verifiedAnalysis = checkpoint.analysis.map { $0.sanitized(against: verifiedTurns) }
        let generatedDiscussion = verifiedAnalysis.flatMap(\.discussion)
        let generatedDecisions = verifiedAnalysis.flatMap(\.decisions)
        let generatedOpenIssues = verifiedAnalysis.flatMap(\.openIssues)
        let generatedTasks = verifiedAnalysis.flatMap(\.tasks)

        // A decision needs evidence of an actual resolution. Prefer the
        // transcript extractor's wording when it found the same decision.
        var openCandidates = generatedOpenIssues.compactMap(cleanedPoint).filter {
            hasRelevantEvidence($0, grounding, glossed: true) && isUndecidedPoint($0, grounding)
        }
        let deterministicDecisions = explicitDecisions(in: verifiedTurns, hindi: hindi) + hindiDecisionPoints(hindi)
        let decisionSources = deterministicDecisions.flatMap(\.evidence)
        // Deterministic requests and commitments found in the transcript itself.
        let floorTasks = ActionExtractor.tasks(in: verifiedTurns, context: context, hindi: hindi)
        let requestSentences = Set(floorTasks.compactMap { $0.evidence.first }.map { normalize($0.quote) })
        var decisionCandidates: [SupportedPoint] = []
        for point in generatedDecisions.compactMap(cleanedPoint) {
            if isUndecidedPoint(point, grounding) || isRequestOnly(point, grounding, requestSentences) {
                continue
            } else if !point.evidence.contains(where: { citation in
                          decisionSources.contains { source in
                              source.turnID == citation.turnID &&
                                  !sentenceKeys([source], grounding).isDisjoint(with: sentenceKeys([citation], grounding))
                          }
                      }),
                      (focus(for: point.text, evidence: point.evidence, grounding, glossed: true).sentences
                        + grounding.glossSentences(for: point.evidence)).contains(where: DecisionExtractor.isDecision),
                      hasRelevantEvidence(point, grounding, glossed: true) {
                decisionCandidates.append(englishPoint(point))
            }
        }
        var discussionCandidates: [SupportedPoint] = []
        for point in generatedDiscussion.compactMap(cleanedPoint) {
            guard hasRelevantEvidence(point, grounding, glossed: true) else { continue }
            let cited = focus(for: point.text, evidence: point.evidence, grounding, glossed: true).sentences
            let gloss = grounding.glossSentences(for: point.evidence)
            if DecisionExtractor.isDecision(point.text), !(cited + gloss).contains(where: DecisionExtractor.isDecision) { continue }
            let clauses = point.text.components(separatedBy: " and ")
            let sourceWords = Set(cited.flatMap { stems($0).union(stems(HindiText.englishPhrase($0))) })
                .union(gloss.flatMap { stems($0) })
            guard clauses.allSatisfy({ !stems($0).isDisjoint(with: sourceWords) }) else { continue }
            if isUndecidedPoint(point, grounding) { openCandidates.append(point) } else { discussionCandidates.append(point) }
        }
        // An explicit "not decided" or "pending" wins over a model claim that the same matter was settled.
        let deterministicOpen = unresolvedOutcomes(in: verifiedTurns, hindi: hindi) + hindiOpenPoints(hindi)
        let openPool = openCandidates + deterministicOpen
        let openSubjects = openSubjectSets(openPool)
        decisionCandidates = decisionCandidates.filter { !claimsOpenMatterSettled($0, openSubjects, requireClaim: false) }
        discussionCandidates = discussionCandidates.filter { !claimsOpenMatterSettled($0, openSubjects, requireClaim: true) }

        var decisions = deduplicatePoints(decisionCandidates)
        // In a Devanagari transcript the model's decision and the grammar's decision about the same subject are
        // one decision, written with the grammar's wording.
        decisions = hindi.hasDevanagari
            ? mergeBySubject(model: decisions, deterministic: deterministicDecisions)
            : mergePoints(decisions, with: deterministicDecisions)
        decisions.removeAll { isContentlessDecision($0.text) }
        var seenDecisionQuotes = Set<String>()
        decisions = decisions.filter { point in
            let quotes = Set(point.evidence.map { $0.turnID + "|" + normalize($0.quote) })
            guard !quotes.isSubset(of: seenDecisionQuotes) else { return false }
            seenDecisionQuotes.formUnion(quotes)
            return true
        }

        decisions = removeRescindedDecisions(decisions, turns: verifiedTurns)
        var openIssues = deduplicateOpenIssues(openPool, grounding)
        decisions.removeAll { decision in
            openIssues.contains { nearDuplicate(decision.text, $0.text) || sharesFocus(decision, $0, grounding) }
        }

        var discussion = deduplicatePoints(discussionCandidates)
        discussion.removeAll { item in
            decisions.contains { nearDuplicate(item.text, $0.text) }
                || openIssues.contains { nearDuplicate(item.text, $0.text) || sharesFocus(item, $0, grounding) }
        }
        discussion = Array(discussion.prefix(16))
        decisions = Array(decisions.prefix(12))
        openIssues = Array(openIssues.prefix(12))

        var turnOrder: [String: Int] = [:]
        for (index, turn) in verifiedTurns.enumerated() where turnOrder[turn.id] == nil { turnOrder[turn.id] = index }
        // A sentence that settles or defers a matter is a decision or an open issue, never also a task.
        let settledSentences: Set<String> = hindi.hasDevanagari
            ? sentenceKeys(decisions.flatMap { $0.evidence } + openIssues.flatMap { $0.evidence }, grounding)
            : []
        let openMatters = openSubjectSets(openIssues)
        var modelTasks: [SuggestedTask] = []
        // With the two task steps available, their findings replace the per-chunk model tasks.
        for generated in checkpoint.taskFindings == nil ? generatedTasks : [] {
            guard let cleaned = cleanedTask(generated) else { continue }
            let focused = focus(for: cleaned.title, evidence: cleaned.evidence, grounding)
            let citedIDs = Set(cleaned.evidence.map(\.turnID))
            let sourceKeys = Set(focused.sentences.map(normalize))
            let extracted = floorTasks.filter { task in
                let shared = task.evidence.filter { citedIDs.contains($0.turnID) }
                return !sourceKeys.isDisjoint(with: sentenceKeys(shared, grounding))
            }
            let citedWords = Set(focused.sentences.flatMap { stems(HindiText.englishPhrase($0)) })
            let actionObjects = Set(verbAndObject(cleaned.title).object.map(stem))
            // The transcript extractor supplies assignments when it identifies the
            // actual assignee, including reviewed speakers and accepted requests.
            let deadline = TaskGrounding.verifiedDeadline(cleaned.deadlineText, in: focused.sentences)
            let candidate = SuggestedTask(title: cleaned.title, category: cleaned.category, owner: nil,
                                         deadlineText: deadline, priority: cleaned.priority, evidence: cleaned.evidence)
            guard focused.matched, !actionObjects.isDisjoint(with: citedWords),
                  TaskGrounding.claimDetailsMatch(cleaned.title, cited: focused.sentences),
                  !extracted.contains(where: { sameTask(candidate, $0, order: turnOrder) }),
                  !extracted.isEmpty || hasExplicitRequest(focused.sentences) || hasHindiRequestOrPromise(focused.sentences)
            else { continue }
            guard isGroundedCommitment(candidate, grounding) else { continue }
            guard !ActionExtractor.isRefusedRequest(evidence: candidate.evidence, in: verifiedTurns) else { continue }
            guard !overlapsSettled(candidate, settledSentences, grounding) else { continue }
            guard !isNonActionTask(candidate, grounding, openMatters) else { continue }
            modelTasks.append(englishTask(candidate))
        }
        var tasks: [SuggestedTask]
        if let findings = checkpoint.taskFindings {
            let owners = TaskFindingPlanner.candidateNames(turns: verifiedTurns, participants: participants,
                                                           speakerNames: speakerNames)
            let found = tasksFromFindings(findings, turns: verifiedTurns, floor: floorTasks, owners: owners,
                                          speakerNames: speakerNames)
            // A rule task on a sentence the model steps already handled is the same task; the checked finding wins.
            let handled = sentenceKeys(found.flatMap { $0.evidence.prefix(1) }, grounding)
            let remaining = floorTasks.filter { sentenceKeys(Array($0.evidence.prefix(1)), grounding).isDisjoint(with: handled) }
            tasks = mergeTasks(deduplicateTasks(found, order: turnOrder), with: remaining, order: turnOrder)
            tasks = tasks.map { task in
                SuggestedTask(title: tidyTaskTitle(task.title), category: task.category, owner: task.owner,
                              deadlineText: task.deadlineText, priority: task.priority, evidence: task.evidence)
            }
        } else {
            tasks = deduplicateTasks(modelTasks, order: turnOrder)
            tasks = mergeTasks(tasks, with: floorTasks, order: turnOrder)
        }
        tasks = supersedeReassignedTasks(tasks, order: turnOrder)
        tasks = Array(applyLaterTaskUpdates(reconcileExplicitTransfers(tasks, order: turnOrder),
                                      turns: verifiedTurns, order: turnOrder).prefix(24))
        if checkpoint.taskFindings != nil {
            // A request the model steps turned into a task ("if you can find a lighter model ...") is not also an
            // open question.
            let taskSentences = sentenceKeys(tasks.flatMap { $0.evidence.prefix(1) }, grounding)
            openIssues.removeAll { issue in
                let keys = sentenceKeys(issue.evidence, grounding)
                return !keys.isEmpty && keys.isSubset(of: taskSentences)
            }
        }

        let ranked = (checkpoint.rankedOverviewFacts ?? []).filter { fact in
            discussion.contains { candidate in
                candidate.text == fact.text && candidate.evidence.elementsEqual(fact.evidence) { $0.turnID == $1.turnID && $0.quote == $1.quote }
            }
        }
        // The overview pass may return a copy edit of each fact it picked. A line replaces its fact only when it
        // keeps the fact's words in order and passes the overview sentence rules; the evidence stays the fact's.
        var overviewFacts = ranked
        if let lines = checkpoint.draftedOverviewLines, let picked = checkpoint.rankedOverviewFacts,
           lines.count == picked.count {
            let overviewNames = MinutesBuilder.overviewNames(turns: verifiedTurns, participants: participants,
                                                             speakerNames: speakerNames, tasks: tasks)
            for (fact, line) in zip(picked, lines) {
                guard let index = overviewFacts.firstIndex(where: { $0.text == fact.text }),
                      let checked = verifiedOverviewContext(line, source: overviewFacts[index],
                                                            turns: verifiedTurns, names: overviewNames) else { continue }
                overviewFacts[index] = checked
            }
        }
        let overviewDiscussion = overviewFacts.isEmpty ? discussion : overviewFacts
        var executiveSummary = composeExecutiveSummary(discussion: overviewDiscussion, decisions: decisions)
        var minutes = MinutesBuilder.build(MinutesBuilder.Input(
            turns: verifiedTurns, hindi: hindi, decisions: decisions, discussion: discussion, rankedDiscussion: overviewFacts,
            openIssues: openIssues, tasks: tasks,
            participants: participants, speakerNames: speakerNames, meetingDate: meetingDate, timeZone: timeZone))
        if !minutes.executiveSummary.isEmpty { executiveSummary = minutes.executiveSummary }
        // Captions that were never resolved were not sent for translation, so they are not counted as failures.
        minutes.languageNote = TranscriptTranslation.languageNote(turns: verifiedTurns,
                                                                  translations: checkpoint.translations)
        // The deterministic path is primary whenever it found structure, for any script. Model discussion
        // that copies the transcript, or is not English, never reaches Discussion or the summary.
        if hindi.isActive {
            let composed = composeMinutes(hindi, minutes: minutes)
            if HindiText.looksHindi(executiveSummary) {
                executiveSummary = hindiFallbackSummary
            }
            var merged = composed
            for point in discussion where !isTranscriptCopy(point, turns: verifiedTurns) {
                if !merged.contains(where: { nearDuplicate($0.text, point.text) }) { merged.append(point) }
            }
            discussion = Array(merged.prefix(16))
        }
        // The stored checkpoint carries the document-grade wording: contextual action titles, formal
        // resolutions and formal open issues, each with its original evidence.
        var storedTasks: [SuggestedTask] = []
        for (index, task) in tasks.enumerated() {
            guard index < minutes.actions.count else { storedTasks.append(task); continue }
            let action = minutes.actions[index]
            storedTasks.append(SuggestedTask(title: action.title, category: task.category, owner: action.owner ?? task.owner,
                                             deadlineText: action.deadlineText ?? task.deadlineText, priority: task.priority,
                                             evidence: task.evidence))
        }
        var storedDecisions: [SupportedPoint] = []
        for (index, point) in decisions.enumerated() {
            let formal = index < minutes.resolutions.count ? minutes.resolutions[index].text : point.text
            storedDecisions.append(SupportedPoint(text: formal, evidence: point.evidence))
        }
        var storedOpen: [SupportedPoint] = []
        for (index, point) in openIssues.enumerated() {
            let formal = index < minutes.openIssues.count ? minutes.openIssues[index].text : point.text
            storedOpen.append(SupportedPoint(text: formal, evidence: point.evidence))
        }
        let stored = LocalAnalysisResult(discussion: discussion, decisions: storedDecisions, tasks: storedTasks,
                                         openIssues: storedOpen)
        var normalized = checkpoint
        normalized.analysis = [stored]
        normalized.analyzedChunks = 1
        normalized.chunkTurnIDs = [checkpoint.turns.map(\.id)]
        normalized.minutes = minutes
        return ReducedMeetingAnalysis(executiveSummary: executiveSummary, discussion: discussion,
                                      decisions: decisions, openIssues: openIssues, tasks: tasks,
                                      checkpoint: normalized, agendaTopics: hindi.agendaTopics, minutes: minutes)
    }

    private static let hindiFallbackSummary =
        "This meeting was held in Hindi. Review the decisions, tasks and open issues below, or open the transcript, for details."

    /// Discussion points composed from the deterministic findings. Devanagari and romanized Hindi use the
    /// outcome-oriented composer; other meetings use the rephrased topic bullets.
    private static func composeMinutes(_ hindi: HindiAnalysis, minutes: MinutesContent) -> [SupportedPoint] {
        if !hindi.decisions.isEmpty || !hindi.openIssues.isEmpty || !hindi.opinions.isEmpty {
            return MinutesComposer.discussion(hindi)
        }
        var points: [SupportedPoint] = []
        for topic in minutes.topics where !topic.evidence.isEmpty {
            let text = topic.title + ": " + topic.discussion.joined(separator: " ")
            points.append(SupportedPoint(text: text, evidence: topic.evidence))
        }
        return points
    }

    /// A model point that is not English or that nearly repeats a transcript sentence adds nothing to minutes.
    private static func isTranscriptCopy(_ point: SupportedPoint, turns: [AnalysisTurn]) -> Bool {
        isTranscriptCopy(text: point.text, turns: turns)
    }

    /// True when the text is not English or when at least 70% of its meaningful words sit in one transcript sentence.
    static func isTranscriptCopy(text: String, turns: [AnalysisTurn]) -> Bool {
        if HindiText.looksHindi(text) { return true }
        let tokens = meaningfulTokens(text)
        guard !tokens.isEmpty else { return false }
        for turn in turns {
            for sentence in sentences(in: turn.text) {
                let other = meaningfulTokens(sentence)
                if other.isEmpty { continue }
                let overlap = Double(tokens.intersection(other).count) / Double(tokens.count)
                if overlap >= 0.7 { return true }
            }
        }
        return false
    }

    private static let decisionFillerWords: Set<String> = ["final", "decided", "agreed", "finalized", "finalised", "approved", "settled", "done",
        "confirmed", "okay", "ok", "yes", "fine", "good", "hai", "hain", "ho", "gaya", "hua", "tay",
        "yahi", "yehi", "ye", "yeh", "yah"]

    /// "That is final." says a decision was settled but not which one.
    private static func isContentlessDecision(_ text: String) -> Bool {
        let tokens = meaningfulTokens(text)
        return tokens.isEmpty || tokens.isSubset(of: decisionFillerWords)
    }

    private static func hindiDecisionPoints(_ hindi: HindiAnalysis) -> [SupportedPoint] {
        hindi.decisions.map { SupportedPoint(text: polished($0.text), evidence: uniqueEvidence($0.evidence)) }
    }

    private static func hindiOpenPoints(_ hindi: HindiAnalysis) -> [SupportedPoint] {
        hindi.openIssues.map { SupportedPoint(text: polished($0.text), evidence: uniqueEvidence($0.evidence)) }
    }

    private static func cleanedPoint(_ point: SupportedPoint) -> SupportedPoint? {
        let text = polished(point.text)
        guard isSubstantive(text), !point.evidence.isEmpty else { return nil }
        return SupportedPoint(text: text, evidence: uniqueEvidence(point.evidence))
    }

    /// A diarization label ("S1", "Speaker 2", "SPEAKER_00") is not a person.
    /// Map it to the attendee the user linked it to, otherwise leave the owner empty.
    static func isSpeakerLabel(_ value: String, knownLabels: Set<String>) -> Bool {
        let normalized = normalize(value)
        if knownLabels.contains(normalized) { return true }
        let compact = normalized.replacingOccurrences(of: " ", with: "")
        return compact.range(of: #"^(s|speaker|spk|speaker_)?\d+$"#, options: .regularExpression) != nil
            || compact.range(of: #"^speaker_?\d+$"#, options: .regularExpression) != nil
            || compact.range(of: #"^s\d+$"#, options: .regularExpression) != nil
    }

    private static func cleanedTask(_ task: SuggestedTask) -> SuggestedTask? {
        let title = polishedTask(task.title)
        guard isSubstantive(title), !task.evidence.isEmpty else { return nil }
        return SuggestedTask(title: title, category: task.category, owner: cleanedOptional(task.owner),
                             deadlineText: cleanedOptional(plausibleDeadline(task.deadlineText)), priority: task.priority,
                             evidence: uniqueEvidence(task.evidence))
    }

    /// A small model sometimes copies Devanagari words into an English title. Loanwords are restored to
    /// English and any other word is spelled in Latin letters.
    private static func englishTask(_ task: SuggestedTask) -> SuggestedTask {
        guard HindiText.containsDevanagari(task.title) else { return task }
        return SuggestedTask(title: polishedTask(HindiText.englishPhrase(task.title)), category: task.category,
                             owner: task.owner, deadlineText: task.deadlineText, priority: task.priority,
                             evidence: task.evidence)
    }

    private static func englishPoint(_ point: SupportedPoint) -> SupportedPoint {
        guard HindiText.containsDevanagari(point.text) else { return point }
        return SupportedPoint(text: HindiText.englishPhrase(point.text), evidence: point.evidence)
    }

    /// A deadline is a time expression. Words a model copied from an undecided or negated sentence
    /// ("abhi tay nahi hua") are not one and are dropped.
    static func plausibleDeadline(_ value: String?) -> String? {
        guard let value = value else { return nil }
        let keys = HindiText.tokenize(value).map { $0.key }
        guard !keys.isEmpty else { return nil }
        let timeWords: Set<String> = [
            "kal", "parso", "aaj", "tak", "hafte", "mahine", "subah", "shaam", "raat", "tomorrow", "today", "tonight",
            "eod", "eow", "cob", "noon", "week", "month", "day", "days", "hour", "hours", "minutes", "morning",
            "evening", "afternoon", "weekend", "next", "end", "by", "before", "within", "after", "this"
        ]
        let statementWords: Set<String> = [
            "nahi", "nahin", "hua", "hui", "hai", "hain", "tha", "gaya", "tay", "decide", "decided", "pending", "not",
            "yet", "hoga", "karna"
        ]
        let hasTime = value.rangeOfCharacter(from: .decimalDigits) != nil
            || keys.contains { timeWords.contains($0) || HindiText.weekdays.contains($0) || HindiText.months.contains($0) }
        if hasTime { return value }
        return keys.contains { statementWords.contains($0) } ? nil : value
    }

    private static func sentenceKeys(_ evidence: [SourceEvidence], _ grounding: Grounding) -> Set<String> {
        var keys = Set<String>()
        for item in evidence {
            for sentence in grounding.sentences(for: [item]) { keys.insert(item.turnID + "\u{0}" + normalize(sentence)) }
        }
        return keys
    }

    private static func overlapsSettled(_ task: SuggestedTask, _ settled: Set<String>, _ grounding: Grounding) -> Bool {
        guard !settled.isEmpty else { return false }
        return !sentenceKeys(task.evidence, grounding).isDisjoint(with: settled)
    }

    private static func composeExecutiveSummary(discussion: [SupportedPoint], decisions: [SupportedPoint]) -> String {
        let discussion = discussion.filter { isSummaryContext($0.text) }
        var sentences: [String] = []
        if let first = discussion.first { sentences.append(first.text) }
        if decisions.isEmpty {
            sentences.append(contentsOf: discussion.dropFirst().prefix(2).map(\.text))
        } else {
            sentences.append(contentsOf: decisions.prefix(2).map(\.text))
        }
        return sentences.isEmpty ? "No substantive meeting outcomes were identified." : sentences.joined(separator: " ")
    }

    private static let contextFillers: Set<String> = ["basically", "actually", "um", "uh"]

    /// Checks the overview model's copy edit of one fact. It is kept only when it is short, English, states no
    /// detail the fact does not, and keeps every word of the fact in the same order (dropping "basically",
    /// "actually", "um" and "uh" is allowed), so names, numbers, negations and qualifiers survive. With `turns`
    /// and `names` it must also pass the shared overview sentence rules. The fact's evidence is kept.
    static func verifiedOverviewContext(_ draft: String, source: SupportedPoint, turns: [AnalysisTurn]? = nil,
                                        names: MinutesBuilder.OverviewNames? = nil) -> SupportedPoint? {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 280, !text.contains("\n"), !HindiText.looksHindi(text),
              !source.evidence.isEmpty, isSummaryContext(text),
              TaskGrounding.claimDetailsMatch(text, cited: [source.text]) else { return nil }
        if let turns = turns, let names = names,
           !MinutesBuilder.isUsableOverviewSentence(text, turns: turns, names: names) { return nil }
        func words(_ value: String) -> [String] {
            clauseKey(value).split(separator: " ").map(String.init).filter { !contextFillers.contains($0) }
        }
        guard words(text) == words(source.text) else { return nil }
        return SupportedPoint(text: text, evidence: source.evidence)
    }

    private static let summaryAcknowledgements: Set<String> = ["yes", "yes i have been", "okay", "sure", "oh yeah"]

    static func isSummaryContext(_ text: String) -> Bool {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, !cleaned.hasSuffix("?"), !cleaned.hasSuffix("..."),
              !cleaned.hasSuffix("\u{2026}") else { return false }
        let key = clauseKey(cleaned)
        let opening = [
            " okay so ", " can i get a quick ", " let's get started ", " let's call it a day ",
            " so given this ", " given this we understand "
        ]
        // An instruction belongs in the action list once its evidence is checked, not in the overview.
        let directive = #"(?i)^(?:(?:and|also|then|please)\s+)+(?:look|check|review|send|work|allocate)\b"#
        guard MinutesRegex.firstMatch(directive, in: cleaned) == nil else { return false }
        // A clipped turn that opens with filler and an isolated activity or a vague reference has no clear subject.
        let fragment = #"(?i)^(?:(?:basically|just)\s+[a-z]+ing\b|(?:so\s+)?(?:that|it)(?:['\x{2019}]ll|\s+will)\b)"#
        guard MinutesRegex.firstMatch(fragment, in: cleaned) == nil else { return false }
        return !opening.contains { key.hasPrefix($0) } && !summaryAcknowledgements.contains(normalize(cleaned))
    }

    private static func deduplicatePoints(_ values: [SupportedPoint]) -> [SupportedPoint] {
        var result: [SupportedPoint] = []
        for value in values {
            if let index = result.firstIndex(where: { nearDuplicate($0.text, value.text) }) {
                let preferred = value.text.count > result[index].text.count ? value.text : result[index].text
                result[index] = SupportedPoint(text: preferred,
                    evidence: uniqueEvidence(result[index].evidence + value.evidence))
            } else {
                result.append(value)
            }
        }
        return result
    }

    private static func mergePoints(_ lhs: [SupportedPoint], with rhs: [SupportedPoint]) -> [SupportedPoint] {
        deduplicatePoints(lhs + rhs)
    }

    private static func deduplicateTasks(_ values: [SuggestedTask], modelCount: Int = Int.max,
                                         order: [String: Int] = [:]) -> [SuggestedTask] {
        var result: [SuggestedTask] = []
        var overridden = Set<Int>()
        for (offset, task) in values.enumerated() {
            if let index = result.firstIndex(where: { sameTask($0, task, order: order) }) {
                let current = result[index]
                // Keep the version that carries more actionable detail (owner,
                // deadline); fill any remaining gaps from the other.
                let preferNew = completeness(task) > completeness(current)
                let primary = preferNew ? task : current
                let secondary = preferNew ? current : task
                let equal = completeness(task) == completeness(current)
                var title = equal && secondary.title.count > primary.title.count ? secondary.title : primary.title
                let other = title == primary.title ? secondary.title : primary.title
                // An English title beats one that still holds Devanagari, and the deterministic title beats
                // the model's when both describe the same Hindi sentence.
                if HindiText.containsDevanagari(title), !HindiText.containsDevanagari(other) { title = other }
                var deadline = primary.deadlineText ?? secondary.deadlineText
                if offset >= modelCount, index < modelCount, !overridden.contains(index), isHindiGrounded(task) {
                    title = task.title
                    overridden.insert(index)
                    // The deterministic deadline keeps the spoken form ("फ्राइडे तक") that the minutes translate.
                    if let spoken = task.deadlineText, let model = deadline, deadlineKey(spoken) == deadlineKey(model) {
                        deadline = spoken
                    }
                }
                result[index] = SuggestedTask(
                    title: title,
                    category: primary.category == "Other" ? secondary.category : primary.category,
                    owner: primary.owner ?? secondary.owner,
                    deadlineText: deadline,
                    priority: primary.priority ?? secondary.priority,
                    evidence: uniqueEvidence(primary.evidence + secondary.evidence)
                )
            } else {
                result.append(task)
            }
        }
        return result
    }

    /// Resolve an explicit later handoff when exactly one earlier action has
    /// the same verb and deliverable. Keep both quotes for review.
    private static func reconcileExplicitTransfers(
        _ tasks: [SuggestedTask], order: [String: Int]
    ) -> [SuggestedTask] {
        func position(_ task: SuggestedTask) -> Int {
            task.evidence.compactMap { order[$0.turnID] }.min() ?? Int.max
        }
        let chronological = tasks.enumerated().sorted { lhs, rhs in
            let left = position(lhs.element), right = position(rhs.element)
            return left == right ? lhs.offset < rhs.offset : left < right
        }
        var result: [SuggestedTask] = []
        for (_, task) in chronological {
            let explicitTransfer = task.evidence.contains { clauseKey($0.quote).hasSuffix(" instead ") }
            guard explicitTransfer, let owner = task.owner else {
                result.append(task)
                continue
            }
            let title = task.title.replacingOccurrences(of: #"(?i)[,\s]+instead[.!?]*$"#, with: "", options: .regularExpression)
            let deliverable = verbAndObject(title)
            let related = result.indices.filter { index in
                let earlier = result[index]
                guard let previousOwner = earlier.owner, normalize(previousOwner) != normalize(owner),
                      position(earlier) < position(task) else { return false }
                let previous = verbAndObject(earlier.title)
                return !deliverable.verb.isEmpty && !deliverable.object.isEmpty
                    && previous.verb == deliverable.verb && previous.object == deliverable.object
            }
            guard related.count == 1, let index = related.first else {
                result.append(task)
                continue
            }
            result[index] = SuggestedTask(title: title, category: task.category, owner: owner,
                deadlineText: task.deadlineText, priority: task.priority,
                evidence: uniqueEvidence(task.evidence + result[index].evidence))
        }
        return result
    }

    private static let completionVerbs = ["sent": "send", "shared": "share", "submitted": "submit",
        "delivered": "deliver", "published": "publish", "booked": "book"]

    /// Apply updates to an unambiguous named deliverable after its latest assignment.
    private static func applyLaterTaskUpdates(
        _ tasks: [SuggestedTask], turns: [AnalysisTurn], order: [String: Int]
    ) -> [SuggestedTask] {
        var updated = tasks
        var closed = Set<Int>()
        let deadlineChange = #"(?i)^(.+?) (?:is now due|has been moved to|is due instead on) (.+)$"#
        for (turn, pieces) in zip(turns, ActionExtractor.sentencePieces(turns)) {
            guard let position = order[turn.id] else { continue }
            for sentence in pieces {
                let text = ActionExtractor.core(sentence)
                let changedSubject = MinutesRegex.firstMatch(deadlineChange, in: text, group: 1)
                let deadline = MinutesRegex.firstMatch(deadlineChange, in: text, group: 2).flatMap {
                    MinutesRegex.firstMatch(DueDateResolver.datePhrasePattern, in: $0) == $0 ? $0 : nil
                }
                let closingSubject = MinutesRegex.firstMatch(
                    #"(?i)^(.+?) (?:has been|was|is) (?:already )?(?:cancelled|canceled|completed|sent|shared|submitted|delivered|published|booked)$"#,
                    in: text, group: 1)
                guard let subject = deadline == nil ? closingSubject : changedSubject else { continue }
                let words = normalize(subject).split(separator: " ").map(String.init)
                let object = Set(words.filter { !objectFiller.contains($0) }.map(stem))
                guard !object.isEmpty else { continue }
                let verb = normalize(text).split(separator: " ").last.flatMap { completionVerbs[String($0)] }
                let requiredClass = verb.map { verbClasses[$0] ?? $0 }
                let candidates = updated.indices.filter { index in
                    guard !closed.contains(index),
                          let latest = updated[index].evidence.compactMap({ order[$0.turnID] }).max(),
                          latest < position else { return false }
                    let task = verbAndObject(updated[index].title)
                    return task.object == object && (requiredClass == nil || requiredClass == task.verb)
                }
                guard candidates.count == 1, let index = candidates.first else { continue }
                if let deadline {
                    let task = updated[index]
                    updated[index] = SuggestedTask(title: task.title, category: task.category, owner: task.owner,
                        deadlineText: deadline, priority: task.priority,
                        evidence: task.evidence + [SourceEvidence(turnID: turn.id, quote: sentence)])
                } else {
                    closed.insert(index)
                }
            }
        }
        return updated.enumerated().compactMap { closed.contains($0.offset) ? nil : $0.element }
    }

    // MARK: - Tasks from the two model steps

    /// Tasks from the model's task steps, after code checks: the sentence must be in the transcript, the request must
    /// not have been refused or cancelled, the title's object words must come from the sentence, and the owner must
    /// be one of the meeting's names. A rule owner is used when the model chose nobody, or when the rule's name is
    /// spoken in the sentence itself ("Neha, you continue ...").
    private static func tasksFromFindings(_ findings: [TaskFinding], turns: [AnalysisTurn], floor: [SuggestedTask],
                                          owners: [String], speakerNames: [String: String] = [:]) -> [SuggestedTask] {
        let texts = Dictionary(turns.map { ($0.id, $0.text) }, uniquingKeysWith: { first, _ in first })
        let speakers = Dictionary(turns.map { ($0.id, $0.speaker) }, uniquingKeysWith: { first, _ in first })
        var result: [SuggestedTask] = []
        for finding in findings {
            let sentence = finding.sentence
            guard !sentence.isEmpty, let text = texts[finding.turnID], text.contains(sentence) else { continue }
            let evidence = [SourceEvidence(turnID: finding.turnID, quote: sentence)]
            guard !ActionExtractor.isRefusedRequest(evidence: evidence, in: turns) else { continue }
            // "Yes, I'll take it" accepts the request before it, which is already the task.
            guard !isShortAcknowledgement(sentence) else { continue }
            // "Did everyone see the email?" asks for information; only "can you ...?" style questions request work.
            guard !isNonRequestQuestion(sentence) else { continue }
            let rule = floor.first { task in
                guard let first = task.evidence.first, first.turnID == finding.turnID else { return false }
                return first.quote.contains(sentence) || sentence.contains(first.quote)
            }
            guard let title = groundedTitle(finding.title, sentence: sentence, names: owners) ?? rule?.title,
                  isSubstantive(title) else { continue }
            var owner = TaskFindingPlanner.verifiedOwner(finding.owner, names: owners)
            if let ruleOwner = rule?.owner, owner == nil || namedIn(sentence, ruleOwner) { owner = ruleOwner }
            // A person named at the start of the line is the one being told ("Yusuf, can you ...", "Ben will ...").
            if let addressed = openingName(sentence, names: owners) ?? soleNamedPerson(sentence, names: owners) {
                owner = addressed
            }
            // "I should take the UI part" belongs to whoever said it. With no name in the line, a different person
            // chosen by the model is a guess, so the owner is the speaker's name when known and otherwise left empty.
            if isFirstPersonLine(sentence), !owners.contains(where: { namedIn(sentence, $0) }) {
                let label = speakers[finding.turnID] ?? nil
                owner = label.flatMap { speakerNames[$0] }
            }
            let deadline = rule?.deadlineText ?? ActionExtractor.splitDeadline(ActionExtractor.core(sentence)).deadline
            let support = rule.map { Array($0.evidence.dropFirst()) } ?? []
            result.append(SuggestedTask(title: title, category: category(for: title), owner: owner,
                                        deadlineText: deadline, priority: nil, evidence: uniqueEvidence(evidence + support)))
        }
        return result
    }

    /// The model's title when its object words come from the sentence (one may be missing in a long title); nil when
    /// the model invented it ("Find the best model" from "out of which X was the best").
    private static func groundedTitle(_ raw: String, sentence: String, names: [String] = []) -> String? {
        let english = HindiText.containsDevanagari(raw) ? HindiText.englishPhrase(raw) : raw
        let title = tidyTaskTitle(cleanFindingTitle(polishedTask(english), names: names))
        guard isSubstantive(title), TaskGrounding.claimDetailsMatch(title, cited: [sentence]) else { return nil }
        // Compare meaningful words only: small words such as "at" or "in" are not counted on either side.
        let meaningful = stems(title)
        let object = verbAndObject(title).object.filter { meaningful.contains($0) }
        guard !object.isEmpty else { return nil }
        let source = stems(sentence).union(stems(HindiText.englishPhrase(sentence)))
            .union(stems(HindiRomanizer.romanize(sentence)))
        let supported = object.filter { source.contains($0) }.count
        let allowedMissing = object.count >= 4 ? 1 : 0
        return supported >= object.count - allowedMissing ? title : nil
    }

    /// Turns a model title that narrates the assignment into the instruction itself: drops people's names and a
    /// leading "recommend that", "assign", "will be", and puts the first verb in its base form.
    /// "Recommend that Maya goes further on the checkout flow" -> "Go further on the checkout flow".
    static func cleanFindingTitle(_ title: String, names: [String]) -> String {
        var text = title
        for name in names where !name.isEmpty {
            let escaped = NSRegularExpression.escapedPattern(for: name)
            text = text.replacingOccurrences(of: #"(?i)\b"# + escaped + #"\b(?:'s)?"#, with: "", options: .regularExpression)
        }
        let leads = [
            #"(?i)^\s*(?:recommend|suggest|ask|tell|assign|request)(?:s|ed)?\s+(?:that\s+)?(?:to\s+)?"#,
            #"(?i)^\s*(?:will\s+be|will|should\s+be|should|is\s+going\s+to|are\s+going\s+to|to)\s+"#
        ]
        for pattern in leads {
            text = text.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        var words = text.split(separator: " ").map(String.init)
        if let first = words.first {
            words[0] = baseVerb(first)
        }
        let cleaned = polishedTask(words.joined(separator: " "))
        return isSubstantive(cleaned) ? cleaned : title
    }

    private static let irregularVerbs = ["goes": "go", "does": "do", "has": "have", "doing": "do", "going": "go", "having": "have"]

    /// "goes" -> "go", "looks" -> "look", "doing" -> "do", "handling" -> "handle". Unknown words stay as they are.
    private static func baseVerb(_ word: String) -> String {
        let lower = word.lowercased()
        if let base = irregularVerbs[lower] { return base }
        if lower.hasSuffix("ing"), lower.count > 5 {
            let stem = String(lower.dropLast(3))
            if ActionExtractor.isVerbWord(stem) { return stem }
            if ActionExtractor.isVerbWord(stem + "e") { return stem + "e" }
            if let last = stem.last, stem.count >= 3, stem.dropLast().last == last,
               ActionExtractor.isVerbWord(String(stem.dropLast())) { return String(stem.dropLast()) }
        }
        if lower.hasSuffix("es"), ActionExtractor.isVerbWord(String(lower.dropLast(2))) { return String(lower.dropLast(2)) }
        if lower.hasSuffix("s"), !lower.hasSuffix("ss"), ActionExtractor.isVerbWord(String(lower.dropLast())) {
            return String(lower.dropLast())
        }
        return word
    }

    private static let acknowledgementOpeners: Set<String> = [
        "yes", "yeah", "yep", "sure", "okay", "ok", "haan", "han", "haanji", "theek", "thik", "ji", "done", "fine",
        "alright", "will", "absolutely", "definitely"
    ]

    /// A reply of up to six words that opens with "yes", "sure", "haan" and does not itself ask anyone for anything.
    static func isShortAcknowledgement(_ sentence: String) -> Bool {
        let words = normalize(sentence).split(separator: " ").map(String.init)
        guard let first = words.first, words.count <= 6, acknowledgementOpeners.contains(first) else { return false }
        return !words.contains("please") && !words.contains("you")
    }

    /// A question that asks for information. Tag endings ("..., right?", "na?") make an instruction, not a question,
    /// and "can / could / will / would you ...?" or "please" questions do request work.
    static func isNonRequestQuestion(_ sentence: String) -> Bool {
        let trimmed = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        let untagged = trimmed.replacingOccurrences(
            of: #"(?i)[,\s]+(?:right|okay|ok|na|no|theek hai|thik hai|yeah)\s*\?\s*$"#, with: ".", options: .regularExpression)
        guard untagged.hasSuffix("?") else { return false }
        return untagged.range(of: #"(?i)\b(?:can|could|will|would)\s+you\b|\bplease\b"#, options: .regularExpression) == nil
    }

    /// The candidate named at the very start of the line, as an address ("Ben, ...") or as the subject of an
    /// assignment ("Ben will ...", "Ben should ...", "Ben to ...").
    static func openingName(_ sentence: String, names: [String]) -> String? {
        let text = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        for name in names where !name.isEmpty {
            let escaped = NSRegularExpression.escapedPattern(for: name)
            let lead = #"(?i)^(?:(?:and|so|okay|ok|now|then|also)[,\s]+)?"# + escaped
            if text.range(of: lead + #"\s*,"#, options: .regularExpression) != nil
                || text.range(of: lead + #"\s+(?:will|should|is\s+going\s+to|to)\b"#, options: .regularExpression) != nil {
                return name
            }
        }
        return nil
    }

    /// The one candidate the line itself names ("I would recommend that Maya looks at ..."), unless the name is only
    /// the receiver ("share them with Maya", "send it to Maya"). Two or more names leave the model's choice alone.
    static func soleNamedPerson(_ sentence: String, names: [String]) -> String? {
        var found: [String] = []
        for name in names where !name.isEmpty {
            let escaped = NSRegularExpression.escapedPattern(for: name)
            let pattern = #"(?i)(?<!\bwith )(?<!\bto )(?<!\bfrom )(?<!\babout )(?<!\bby )\b"# + escaped + #"\b"#
            if sentence.range(of: pattern, options: .regularExpression) != nil { found.append(name) }
        }
        return found.count == 1 ? found[0] : nil
    }

    /// True when the speaker is the one who will do the work: "I'll send it", "Actually, I want that I should take
    /// the UI". "I want you to ..." asks someone else, so it is not one.
    static func isFirstPersonLine(_ sentence: String) -> Bool {
        let text = ActionExtractor.core(sentence).lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        let lead = #"^(?:(?:actually|honestly|basically|personally)[,]?\s+)?"#
        let selfForms = #"(?:i'll|i\s+will|i'm\s+going\s+to|i\s+am\s+going\s+to|let\s+me|i\s+(?:should|can|could|shall|must)|i\s+(?:want|need|would\s+like)\s+to|i'd\s+like\s+to|i\s+(?:want|think|feel|wish)\s+(?:that\s+)?i)\b"#
        return text.range(of: lead + selfForms, options: .regularExpression) != nil
    }

    private static func namedIn(_ sentence: String, _ name: String) -> Bool {
        guard let first = normalize(name).split(separator: " ").first else { return false }
        return normalize(sentence).split(separator: " ").contains(first)
    }

    /// Spoken filler left in a task title: repeated words, ", right,", a trailing "which ..." aside, "your",
    /// and closers such as "as you said".
    static func tidyTaskTitle(_ title: String) -> String {
        var text = title
        let steps: [(String, String)] = [
            (#"(?i)\b([\p{L}']+)(?:\s+\1\b)+"#, "$1"),
            (#"(?i),\s*(?:right|okay|ok|you know|i mean)\s*(?=,|$)"#, ""),
            (#"(?i),\s*(?:which|because|since)\b.*$"#, ""),
            (#"(?i)\byour(?:self)?\b\s*"#, ""),
            (#"(?i)\s+(?:as\s+you\s+said|as\s+we\s+discussed|whatever\s+we\s+discussed.*|from\s+now\s+on)$"#, "")
        ]
        for (pattern, template) in steps {
            text = text.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        let tidy = polishedTask(text)
        return isSubstantive(tidy) ? tidy : title
    }

    /// A later swap ("you take the checkout screens, and Neha will do the vendor review") replaces the earlier owner of the
    /// same work. It applies only when the earlier owner is given other work at that point, so two people asked to
    /// do similar things both keep their tasks.
    private static func supersedeReassignedTasks(_ tasks: [SuggestedTask], order: [String: Int]) -> [SuggestedTask] {
        func position(_ task: SuggestedTask) -> Int { task.evidence.compactMap { order[$0.turnID] }.min() ?? Int.max }
        func overlaps(_ lhs: Set<String>, _ rhs: Set<String>) -> Bool {
            let shared = lhs.intersection(rhs).count
            return shared > 0 && Double(shared) / Double(max(1, min(lhs.count, rhs.count))) >= 0.5
        }
        var dropped = Set<Int>()
        var reassignments = Set<Int>()
        for (index, earlier) in tasks.enumerated() {
            guard let earlierOwner = earlier.owner, position(earlier) != Int.max else { continue }
            let work = workTopic(earlier.title)
            guard !work.isEmpty else { continue }
            let replacing = tasks.indices.filter { other in
                let later = tasks[other]
                guard other != index, let laterOwner = later.owner, normalize(laterOwner) != normalize(earlierOwner),
                      position(later) != Int.max, position(later) > position(earlier),
                      overlaps(work, workTopic(later.title)) else { return false }
                return tasks.indices.contains { next in
                    next != index && tasks[next].owner.map(normalize) == normalize(earlierOwner)
                        && position(tasks[next]) > position(earlier) && abs(position(tasks[next]) - position(later)) <= 2
                }
            }
            if !replacing.isEmpty {
                dropped.insert(index)
                reassignments.formUnion(replacing)
            }
        }
        // The swap is the final word on that work: an earlier task on the same work that already names the new
        // owner (the model can attach a pre-swap line to either person) is a restatement of the swapped task.
        for (index, earlier) in tasks.enumerated() where !dropped.contains(index) && !reassignments.contains(index) {
            guard let owner = earlier.owner, position(earlier) != Int.max else { continue }
            let work = workTopic(earlier.title)
            guard !work.isEmpty else { continue }
            let restated = reassignments.contains { later in
                tasks[later].owner.map(normalize) == normalize(owner) && position(tasks[later]) > position(earlier)
                    && overlaps(work, workTopic(tasks[later].title))
            }
            if restated { dropped.insert(index) }
        }
        return tasks.enumerated().compactMap { dropped.contains($0.offset) ? nil : $0.element }
    }

    /// Words that name what a task is about. A swap is usually spoken loosely, so the leading verb (known or
    /// not) and words that only describe the amount or kind of work are left out: "Polish the checkout page
    /// fully" and "Do the checkout page bit" are both about the checkout page.
    static func workTopic(_ title: String) -> Set<String> {
        var words: [String] = []
        for piece in HindiText.englishPhrase(title).split(whereSeparator: { $0.isWhitespace }) {
            let word = String(piece).lowercased().trimmingCharacters(in: CharacterSet.punctuationCharacters)
            if !word.isEmpty { words.append(word) }
        }
        if words.count > 1 { words.removeFirst() }
        return Set(words.filter { !objectFiller.contains($0) && !genericWork.contains($0) }.map(stem))
            .subtracting(genericWork.map(stem))
    }

    private static let genericWork: Set<String> = [
        "do", "doing", "done", "part", "parts", "side", "work", "thing", "things", "stuff", "bit", "piece",
        "complete", "completely", "whole", "entire", "full", "fully", "next", "best", "better", "good", "new",
        "more", "further", "again", "continue", "finding", "find", "redesign", "design", "make", "sure", "all",
        "everything", "something", "it", "them", "as", "you", "said", "discussed", "whatever", "we", "about"
    ]

    private static func isHindiGrounded(_ task: SuggestedTask) -> Bool {
        task.evidence.contains { HindiText.containsDevanagari($0.quote) }
    }

    private static func mergeTasks(_ lhs: [SuggestedTask], with rhs: [SuggestedTask],
                                   order: [String: Int] = [:]) -> [SuggestedTask] {
        deduplicateTasks(lhs + rhs, modelCount: lhs.count, order: order)
    }

    /// A rescission invalidates the previous outcome without implying a replacement.
    private static func removeRescindedDecisions(_ decisions: [SupportedPoint], turns: [AnalysisTurn]) -> [SupportedPoint] {
        var latestRescission: [String: Int] = [:]
        var turnIndex: [String: Int] = [:]
        for (index, turn) in turns.enumerated() {
            turnIndex[turn.id] = index
            for sentence in sentences(in: turn.text) {
                let text = ActionExtractor.core(sentence)
                guard let subject = MinutesRegex.firstMatch(
                    #"(?i)^we (?:rescinded|reversed|withdrew) (?:our|the) decision to (.+)$"#,
                    in: text, group: 1) else { continue }
                latestRescission[normalize(subject)] = index
            }
        }
        return decisions.filter { decision in
            let short = MinutesBuilder.splitReason(MinutesBuilder.shortPhrase(decision.text)).head
            guard let rescinded = latestRescission[normalize(short)],
                  let confirmed = decision.evidence.compactMap({ turnIndex[$0.turnID] }).max() else { return true }
            return confirmed >= rescinded
        }
    }

    /// Settled outcomes only: see `DecisionExtractor` for the accepted markers and the
    /// question, conditional, negation and undecided exclusions.
    private static func explicitDecisions(in turns: [AnalysisTurn], hindi: HindiAnalysis) -> [SupportedPoint] {
        turns.flatMap { turn in
            sentences(in: turn.text).flatMap { sentence in
                sentence.components(separatedBy: "\u{0964}").compactMap { piece -> SupportedPoint? in
                    let quote = piece.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !quote.isEmpty, !hindi.isClaimed(quote), DecisionExtractor.isDecision(quote) else { return nil }
                    let text = polished(DecisionExtractor.minuteText(quote))
                    guard isSubstantive(text) else { return nil }
                    return SupportedPoint(text: text, evidence: [SourceEvidence(turnID: turn.id, quote: quote)])
                }
            }
        }
    }

    private static let unresolvedMarkers = ["not decided", "no decision", "remains open", "still open", "pending approval",
        "not yet agreed", "deferred until", "needs further discussion"]

    private static func unresolvedOutcomes(in turns: [AnalysisTurn], hindi: HindiAnalysis) -> [SupportedPoint] {
        return groundedSentences(in: turns) { sentence in
            if hindi.isClaimed(sentence) { return false }
            let lower = sentence.lowercased()
            return unresolvedMarkers.contains(where: lower.contains) || isUndecidedSentence(sentence)
        }
    }

    private static func groundedSentences(in turns: [AnalysisTurn], matching predicate: (String) -> Bool) -> [SupportedPoint] {
        turns.flatMap { turn in
            sentences(in: turn.text).compactMap { sentence in
                guard predicate(sentence), isSubstantive(sentence) else { return nil }
                return SupportedPoint(text: polished(sentence),
                                      evidence: [SourceEvidence(turnID: turn.id, quote: sentence)])
            }
        }
    }

    static func sentences(in text: String) -> [String] {
        var values: [String] = []
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: [.bySentences, .substringNotRequired]) {
            _, range, _, _ in
            let value = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { values.append(value) }
        }
        if values.isEmpty {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { values = [value] }
        }
        return values
    }

    private static func polished(_ value: String) -> String {
        var text = value.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        text = text.replacingOccurrences(of: #"^(?:[-•*]|\d+[.)])\s*"#, with: "", options: .regularExpression)
        guard let last = text.last else { return text }
        if !".!?".contains(last) { text.append(".") }
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    static func polishedTask(_ value: String) -> String {
        var text = value.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        text = text.replacingOccurrences(of: #"^(?:to|please)\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
        guard !text.isEmpty else { return text }
        text = text.prefix(1).uppercased() + text.dropFirst()
        return text
    }

    private static func cleanedOptional(_ value: String?) -> String? {
        guard let value else { return nil }
        let cleaned = value.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func uniqueEvidence(_ values: [SourceEvidence]) -> [SourceEvidence] {
        var seen = Set<String>()
        return values.filter { seen.insert("\($0.turnID)\u{0}\($0.quote)").inserted }
    }

    private static func nearDuplicate(_ lhs: String, _ rhs: String) -> Bool {
        let left = meaningfulTokens(lhs), right = meaningfulTokens(rhs)
        guard !left.isEmpty, !right.isEmpty else { return normalize(lhs) == normalize(rhs) }
        let intersection = left.intersection(right).count
        let union = left.union(right).count
        return Double(intersection) / Double(max(1, union)) >= 0.68
            || (min(left.count, right.count) >= 4 && (left.isSubset(of: right) || right.isSubset(of: left)))
    }

    private static func sameTask(_ lhs: SuggestedTask, _ rhs: SuggestedTask, order: [String: Int] = [:]) -> Bool {
        let ownersMatch = normalize(lhs.owner ?? "") == normalize(rhs.owner ?? "")
            || lhs.owner == nil || rhs.owner == nil
        guard ownersMatch else { return false }
        if nearDuplicate(lhs.title, rhs.title) { return true }
        if sameObjectNearby(lhs, rhs, order: order) { return true }
        // Tasks that cite the same transcript turn and share their action words
        // are one commitment phrased twice, even when the titles differ.
        let shared = sharedEvidence(lhs.evidence, rhs.evidence)
        guard shared.sameTurn else { return false }
        let left = actionTokens(lhs), right = actionTokens(rhs)
        let common = left.intersection(right).count
        guard common >= 1 else { return false }
        if shared.sameQuote { return true }
        let smaller = min(left.count, right.count)
        return common >= 2 || Double(common) / Double(max(1, smaller)) >= 0.67
    }

    private static let verbClasses: [String: String] = [
        "prepare": "make", "create": "make", "make": "make", "draft": "make", "write": "make", "build": "make",
        "compile": "make", "send": "send", "share": "send", "forward": "send", "email": "send", "mail": "send",
        "submit": "send", "deliver": "send", "circulate": "send", "provide": "send", "give": "send",
        "review": "review", "check": "review", "verify": "review", "look": "review"
    ]
    private static let objectFiller: Set<String> = [
        "the", "a", "an", "to", "for", "of", "on", "by", "with", "and", "our", "this", "that", "your", "my", "their"
    ]

    /// Verb class and object words of a task title: "Send the presentation to the client" is
    /// ("send", {presentation, client}).
    private static func verbAndObject(_ title: String) -> (verb: String, object: Set<String>) {
        var words: [String] = []
        for piece in HindiText.englishPhrase(title).split(whereSeparator: { $0.isWhitespace }) {
            let word = String(piece).lowercased().trimmingCharacters(in: CharacterSet.punctuationCharacters)
            if !word.isEmpty { words.append(word) }
        }
        guard let first = words.first else { return ("", []) }
        var verb = ""
        if let known = verbClasses[first] {
            verb = known
        } else if ActionExtractor.isVerbWord(first) {
            verb = first
        }
        let rest = verb.isEmpty ? words : Array(words.dropFirst())
        let object = Set(rest.filter { !objectFiller.contains($0) }.map(stem))
        return (verb, object)
    }

    private static func deadlineKey(_ value: String) -> String {
        MinutesComposer.englishDeadline(value).lowercased().replacingOccurrences(of: "by ", with: "")
            .trimmingCharacters(in: .whitespaces)
    }

    private static func turnsNearby(_ lhs: [SourceEvidence], _ rhs: [SourceEvidence], _ order: [String: Int]) -> Bool {
        for left in lhs {
            for right in rhs {
                if left.turnID == right.turnID { return true }
                if let a = order[left.turnID], let b = order[right.turnID], abs(a - b) <= 1 { return true }
            }
        }
        return false
    }

    /// One commitment phrased twice: the same kind of verb, one object contained in the other, compatible
    /// deadlines, and evidence in the same or adjacent turns (a request in one turn, the promise in the next).
    private static func sameObjectNearby(_ lhs: SuggestedTask, _ rhs: SuggestedTask, order: [String: Int]) -> Bool {
        let left = verbAndObject(lhs.title)
        let right = verbAndObject(rhs.title)
        guard !left.object.isEmpty, !right.object.isEmpty else { return false }
        guard left.verb.isEmpty || right.verb.isEmpty || left.verb == right.verb else { return false }
        guard left.object.isSubset(of: right.object) || right.object.isSubset(of: left.object) else { return false }
        if let a = lhs.deadlineText, let b = rhs.deadlineText, deadlineKey(a) != deadlineKey(b) { return false }
        return turnsNearby(lhs.evidence, rhs.evidence, order)
    }

    private static let decisionFiller: Set<String> = [
        "the", "a", "an", "that", "this", "be", "is", "are", "was", "were", "it", "we", "will", "to", "of", "for", "on",
        "at", "in", "by", "with", "and", "as", "held", "set", "fixed", "finalize", "finalized", "finalise", "finalised",
        "go", "going", "adopted", "engaged", "selected", "chosen", "decided", "agreed", "resolved", "approved",
        "confirmed", "date", "proceed", "use", "team", "meeting"
    ]

    private static func decisionTokens(_ text: String) -> Set<String> {
        var tokens = Set<String>()
        for piece in normalize(text).split(separator: " ") {
            var word = String(piece)
            for suffix in ["st", "nd", "rd", "th"] where word.count > 2 && word.hasSuffix(suffix) {
                let digits = String(word.dropLast(2))
                if digits.allSatisfy({ $0.isNumber }) { word = digits }
            }
            if word.count > 1, !decisionFiller.contains(word) { tokens.insert(word) }
        }
        return tokens
    }

    /// Two decision texts about the same subject: they share at least two words, one of them more than a date,
    /// and the shared words cover most of the shorter text ("Launch on 20 November" and
    /// "That the launch be held on November 20th").
    private static func sameDecisionSubject(_ lhs: String, _ rhs: String) -> Bool {
        let left = decisionTokens(lhs)
        let right = decisionTokens(rhs)
        guard !left.isEmpty, !right.isEmpty else { return false }
        let shared = left.intersection(right)
        let content = shared.filter { token in
            !HindiText.months.contains(token) && !token.allSatisfy { $0.isNumber }
        }
        guard shared.count >= 2, !content.isEmpty else { return false }
        return Double(shared.count) / Double(min(left.count, right.count)) >= 0.6
    }

    /// Merges the model's decisions into the deterministic ones. A model decision about the same subject only
    /// contributes its evidence; the deterministic wording is kept.
    private static func mergeBySubject(model: [SupportedPoint], deterministic: [SupportedPoint]) -> [SupportedPoint] {
        func same(_ lhs: SupportedPoint, _ rhs: SupportedPoint) -> Bool {
            nearDuplicate(lhs.text, rhs.text) || sameDecisionSubject(lhs.text, rhs.text)
        }
        var result: [SupportedPoint] = []
        for point in deterministic {
            if let index = result.firstIndex(where: { same($0, point) }) {
                let preferred = point.text.count > result[index].text.count ? point.text : result[index].text
                result[index] = SupportedPoint(text: preferred, evidence: uniqueEvidence(result[index].evidence + point.evidence))
            } else {
                result.append(point)
            }
        }
        for point in model {
            if let index = result.firstIndex(where: { same($0, point) }) {
                result[index] = SupportedPoint(text: result[index].text,
                                               evidence: uniqueEvidence(result[index].evidence + point.evidence))
            } else {
                result.append(point)
            }
        }
        return result
    }

    private static func completeness(_ task: SuggestedTask) -> Int {
        (task.owner == nil ? 0 : 1) + (task.deadlineText == nil ? 0 : 1)
    }

    private static func actionTokens(_ task: SuggestedTask) -> Set<String> {
        let ownerTokens = stems(task.owner ?? "")
        return stems(task.title).subtracting(ownerTokens)
    }

    private static func sharedEvidence(_ lhs: [SourceEvidence], _ rhs: [SourceEvidence]) -> (sameTurn: Bool, sameQuote: Bool) {
        var sameTurn = false, sameQuote = false
        for left in lhs {
            for right in rhs where left.turnID == right.turnID {
                sameTurn = true
                let a = normalize(left.quote), b = normalize(right.quote)
                if !a.isEmpty, !b.isEmpty, a == b || a.contains(b) || b.contains(a) { sameQuote = true }
            }
        }
        return (sameTurn, sameQuote)
    }

    private static let tokenStopwords = Set(["the", "a", "an", "and", "or", "to", "of", "for", "in", "on", "at", "is", "was",
        "were", "be", "been", "that", "this", "it", "with", "as", "by", "will", "would",
        "meeting", "team", "discussed", "discussion"])

    private static func meaningfulTokens(_ text: String) -> Set<String> {
        return Set(normalize(text).split(separator: " ").map(String.init).filter { $0.count > 1 && !tokenStopwords.contains($0) })
    }

    private static func normalize(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .lowercased().unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character(String($0)) : " " }
            .reduce(into: "") { $0.append($1) }
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static let emptyPhrases = ["", "okay", "ok", "yes", "no", "thanks", "thank you", "hello", "hi", "good morning"]

    static func isSubstantive(_ text: String) -> Bool {
        let normalized = normalize(text)
        return text.count >= 8 && !emptyPhrases.contains(normalized)
    }

    // MARK: - Certainty of a sentence

    /// Lowercased, punctuation-free form padded with single spaces so a marker
    /// can be matched as whole words. Apostrophes are kept ("haven't").
    static func clauseKey(_ text: String) -> String {
        let lowered = text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        var result = " "
        var previousWasSpace = true
        for scalar in lowered.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) || scalar == "'" {
                result.unicodeScalars.append(scalar)
                previousWasSpace = false
            } else if !previousWasSpace {
                result.append(" ")
                previousWasSpace = true
            }
        }
        if !result.hasSuffix(" ") { result.append(" ") }
        return result
    }

    private static let undecidedMarkers: [String] = [
        "not decided", "not yet decided", "haven't decided", "have not decided", "havent decided",
        "hasn't decided", "has not decided", "hasn't been decided", "has not been decided",
        "not been decided", "didn't decide", "did not decide", "yet to decide", "yet to be decided",
        "to be decided", "still deciding", "undecided", "no decision", "tbd", "not finalized",
        "not finalised", "not agreed", "not yet agreed", "haven't agreed", "have not agreed",
        "not sure whether", "not sure if", "unsure", "open question", "remains open", "still open",
        "needs further discussion", "should we", "shall we", "could we", "would we", "what if", "if we",
        "whether", "maybe", "perhaps", "might",
        "decide nahi", "decide nahin", "tay nahi", "tay nahin", "fix nahi", "final nahi", "pata nahi",
        "shayad", "kya hum", "kya humein",
        "defer", "deferred", "deferring", "put off the decision", "decision is deferred", "decision deferred",
        "taken up at the next meeting", "taken up in the next meeting",
        "baad mein decide karenge", "agli meeting mein decide karenge",
        "\u{0924}\u{092F} \u{0928}\u{0939}\u{0940}\u{0902}", "\u{0924}\u{092F} \u{0928}\u{0939}\u{0940}",
        "\u{0936}\u{093E}\u{092F}\u{0926}"
    ]

    private static let commitmentBlockers: [String] = [
        "won't", "wont", "will not", "not going to", "don't", "do not", "doesn't", "does not", "didn't",
        "cannot", "can't", "never", "no need", "not needed", "not required", "cancelled", "canceled",
        "cancel ho", "cancel kar", "cancel hua", "postponed", "put on hold", "on hold", "dropped",
        "not this week", "not today", "not tomorrow", "not now", "already completed", "already done",
        "already sent", "nahi", "nahin", "mat", "if", "unless", "agar",
        "\u{0928}\u{0939}\u{0940}\u{0902}", "\u{0928}\u{0939}\u{0940}", "\u{0930}\u{0926}\u{094D}\u{0926}"
    ]

    /// Undecided, hypothetical or explicitly open ("not decided", "should we").
    static func isUndecidedSentence(_ sentence: String) -> Bool {
        let key = clauseKey(sentence)
        let markers = undecidedMarkers.filter { key.contains(" " + $0 + " ") }
        guard !markers.isEmpty else { return false }
        // "I want you to find a lighter model, if we have one" asks someone to do work. A hedge inside a request
        // ("if we", "maybe") doesn't leave a matter open; only an explicit phrase ("not decided") does.
        if isWorkRequest(sentence) { return markers.contains { !hedgeMarkers.contains($0) } }
        return true
    }

    /// Hedges that make a statement tentative without saying a decision is outstanding.
    private static let hedgeMarkers: Set<String> = [
        "should we", "shall we", "could we", "would we", "what if", "if we", "whether", "maybe", "perhaps", "might",
        "shayad", "kya hum", "kya humein", "\u{0936}\u{093E}\u{092F}\u{0926}"
    ]

    /// True when the sentence asks a listener to do something ("I want you to …", "if you can …", "… would be
    /// appreciated").
    static func isWorkRequest(_ sentence: String) -> Bool {
        MinutesRegex.firstMatch(
            #"(?i)\b(?:i\s+(?:want|need|would\s+like|'d\s+like)\s+you\s+to|(?:can|could|would|will)\s+you|if\s+you\s+(?:can|could)|please|would\s+be\s+(?:really\s+|much\s+)?appreciated|i\s+would\s+love\s+(?:it\s+)?if\s+you)\b"#,
            in: sentence.replacingOccurrences(of: "\u{2019}", with: "'")) != nil
    }

    /// True when a sentence cannot support a definite future commitment.
    static func isNonCommittalSentence(_ sentence: String) -> Bool {
        if isUndecidedSentence(sentence) { return true }
        let key = clauseKey(sentence)
        return commitmentBlockers.contains { key.contains(" " + $0 + " ") }
    }

    // MARK: - Grounding

    /// Resolves a model quote (often only a fragment such as "change the design")
    /// to the whole transcript sentence that contains it, because the negation
    /// that governs a fragment lives in the surrounding sentence.
    private struct Grounding {
        let turns: [String: AnalysisTurn]
        /// Checked English text of translated turns, by turn ID. Only used where a check asks for it.
        let english: [String: String]

        init(turns: [AnalysisTurn], translations: [TurnTranslation]? = nil) {
            self.turns = Dictionary(turns.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var english: [String: String] = [:]
            for item in translations ?? [] where english[item.turnID] == nil {
                guard let turn = self.turns[item.turnID], turn.text == item.source, !item.english.isEmpty else { continue }
                english[item.turnID] = item.english
            }
            self.english = english
        }

        /// Sentences of the English translation of every cited turn that has one.
        func glossSentences(for evidence: [SourceEvidence]) -> [String] {
            guard !english.isEmpty else { return [] }
            var seen = Set<String>()
            return evidence.compactMap { item in seen.insert(item.turnID).inserted ? english[item.turnID] : nil }
                .flatMap { MeetingAnalysisReducer.sentences(in: $0) }
        }

        /// The English translation of the turn that holds `sentence`, among the cited turns.
        func gloss(of sentence: String, in evidence: [SourceEvidence]) -> String? {
            guard !english.isEmpty else { return nil }
            return evidence.lazy.compactMap { item -> String? in
                guard let text = english[item.turnID], self.turns[item.turnID]?.text.contains(sentence) == true else { return nil }
                return text
            }.first
        }

        func sentences(for evidence: [SourceEvidence]) -> [String] {
            var result: [String] = []
            for item in evidence {
                var expanded: [String] = []
                if let text = turns[item.turnID]?.text, let quoteRange = text.range(of: item.quote) {
                    text.enumerateSubstrings(in: text.startIndex..<text.endIndex,
                                             options: [.bySentences, .substringNotRequired]) { _, range, _, _ in
                        if range.overlaps(quoteRange) {
                            let value = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
                            if !value.isEmpty { expanded.append(value) }
                        }
                    }
                }
                if expanded.isEmpty { expanded = MeetingAnalysisReducer.sentences(in: item.quote) }
                result.append(contentsOf: expanded)
            }
            return result
        }
    }

    private struct Focus {
        /// Sentences that best support the claim.
        let sentences: [String]
        /// False when no sentence shares a word with the claim.
        let matched: Bool
        /// Every sentence cited by the claim.
        let all: [String]
    }

    /// - Parameter glossed: also score each cited sentence by the English translation of its turn, for model
    ///   points written from the English processing transcript. Off for tasks.
    private static func focus(for text: String, evidence: [SourceEvidence], _ grounding: Grounding,
                              glossed: Bool = false) -> Focus {
        let target = stems(text)
        let all = grounding.sentences(for: evidence)
        let scores = all.map { sentence -> Int in
            var words = stems(sentence).union(stems(HindiText.englishPhrase(sentence)))
            if glossed, let gloss = grounding.gloss(of: sentence, in: evidence) { words.formUnion(stems(gloss)) }
            return target.intersection(words).count
        }
        let best = scores.max() ?? 0
        guard best > 0 else { return Focus(sentences: all, matched: false, all: all) }
        var supporting: [String] = []
        for (index, sentence) in all.enumerated() where scores[index] == best { supporting.append(sentence) }
        return Focus(sentences: supporting, matched: true, all: all)
    }

    private static func hasRelevantEvidence(_ point: SupportedPoint, _ grounding: Grounding,
                                            glossed: Bool = false) -> Bool {
        let found = focus(for: point.text, evidence: point.evidence, grounding, glossed: glossed)
        // A checked translation keeps every number of its source, so its digits may support the claim's.
        let gloss = glossed ? grounding.glossSentences(for: point.evidence) : []
        return found.matched && TaskGrounding.claimDetailsMatch(point.text, cited: found.sentences + gloss)
    }

    private static func isUndecidedPoint(_ point: SupportedPoint, _ grounding: Grounding) -> Bool {
        let found = focus(for: point.text, evidence: point.evidence, grounding)
        guard !found.sentences.isEmpty else { return false }
        return found.sentences.allSatisfy(isUndecidedSentence)
    }

    private static func isRequestOnly(_ point: SupportedPoint, _ grounding: Grounding,
                                      _ requestSentences: Set<String>) -> Bool {
        let found = focus(for: point.text, evidence: point.evidence, grounding)
        guard !found.all.isEmpty else { return false }
        return found.all.allSatisfy { requestSentences.contains(normalize($0)) && !DecisionExtractor.isDecision($0) }
    }

    private static func focusKeys(_ point: SupportedPoint, _ grounding: Grounding) -> Set<String> {
        let found = focus(for: point.text, evidence: point.evidence, grounding)
        // A claim that cites exactly one sentence is about that sentence, even
        // when the model paraphrased it with different words.
        guard found.matched || found.all.count == 1 else { return [] }
        return Set(found.sentences.map(normalize))
    }

    private static func sharesFocus(_ lhs: SupportedPoint, _ rhs: SupportedPoint, _ grounding: Grounding) -> Bool {
        !focusKeys(lhs, grounding).isDisjoint(with: focusKeys(rhs, grounding))
    }

    private static func deduplicateOpenIssues(_ values: [SupportedPoint], _ grounding: Grounding) -> [SupportedPoint] {
        var result: [SupportedPoint] = []
        for value in values {
            if let index = result.firstIndex(where: { nearDuplicate($0.text, value.text) || sharesFocus($0, value, grounding) }) {
                let preferred = value.text.count > result[index].text.count ? value.text : result[index].text
                result[index] = SupportedPoint(text: preferred,
                    evidence: uniqueEvidence(result[index].evidence + value.evidence))
            } else {
                result.append(value)
            }
        }
        return result
    }

    private static let decideVerbs = Set(["decide", "determine", "choose", "settle", "resolve", "tay"])

    /// A task needs a definite commitment behind it. It is rejected when the
    /// sentence that best supports it is negated, undecided, hypothetical or
    /// cancelled, and a "decide ..." task is never created from an undecided point.
    private static func isGroundedCommitment(_ task: SuggestedTask, _ grounding: Grounding) -> Bool {
        let found = focus(for: task.title, evidence: task.evidence, grounding)
        guard !found.all.isEmpty else { return false }
        if found.matched {
            if found.sentences.allSatisfy(isNonCommittalSentence) { return false }
        } else if found.all.count > 1, found.all.contains(where: isNonCommittalSentence) {
            // The title matches none of several cited sentences, one of which is
            // non-committal: it is more likely invented from that sentence.
            return false
        }
        let first = normalize(task.title).split(separator: " ").first.map(String.init) ?? ""
        if decideVerbs.contains(first) {
            if !found.matched || found.all.contains(where: isUndecidedSentence) { return false }
        }
        return true
    }

    // MARK: - Open matters

    /// Words that describe the state of a matter ("not yet decided", "pending"), not the matter itself.
    private static let matterStatusWords: Set<String> = [
        "not", "yet", "pending", "still", "open", "undecided", "decision", "decide", "deciding", "discussed",
        "discussion", "reached", "taken", "up", "next", "remain", "remains", "has", "have", "been", "hasn",
        "haven", "tbd", "deferred", "defer", "later", "also", "too", "no", "was", "were", "raised"
    ]

    /// Stemmed content words of a decision, an open issue or a claim, without dates and status words.
    private static func subjectStems(_ text: String) -> Set<String> {
        var result = Set<String>()
        for word in decisionTokens(text) where !matterStatusWords.contains(word) {
            if HindiText.months.contains(word) { continue }
            if word.allSatisfy({ $0.isNumber }) { continue }
            result.insert(stem(word))
        }
        return result
    }

    private static func openSubjectSets(_ points: [SupportedPoint]) -> [Set<String>] {
        var result: [Set<String>] = []
        for point in points {
            let subject = subjectStems(point.text)
            if !subject.isEmpty { result.append(subject) }
        }
        return result
    }

    /// The same matter: identical subjects, or one subject of two or more words inside the other.
    private static func sameMatter(_ lhs: Set<String>, _ rhs: Set<String>) -> Bool {
        guard !lhs.isEmpty, !rhs.isEmpty else { return false }
        if lhs == rhs { return true }
        guard min(lhs.count, rhs.count) >= 2 else { return false }
        return lhs.isSubset(of: rhs) || rhs.isSubset(of: lhs)
    }

    private static let outcomeClaims = ["agreed", "decided", "resolved", "approved", "adopted", "finaliz", "go with", "going with",
        "selected", "chosen", "settled", "confirmed", "will be"]

    private static let outcomeNegations = ["not ", "no decision", "n't", "undecided", "pending", "yet to", "unresolved", "open"]

    /// A positive statement that something was agreed, decided or adopted.
    private static func assertsOutcome(_ text: String) -> Bool {
        let lower = text.lowercased()
        for marker in outcomeNegations where lower.contains(marker) { return false }
        for marker in outcomeClaims where lower.contains(marker) { return true }
        return false
    }

    /// True when a model decision (or an "agreed" discussion point) is about a matter the meeting left open.
    private static func claimsOpenMatterSettled(_ point: SupportedPoint, _ matters: [Set<String>],
                                                requireClaim: Bool) -> Bool {
        if requireClaim, !assertsOutcome(point.text) { return false }
        let claim = subjectStems(point.text)
        for matter in matters where sameMatter(claim, matter) { return true }
        // A model decision only needs to touch the open matter ("the current design be adopted" while the
        // design change is pending). The wording differs from the open issue, so subset matching misses it.
        if !requireClaim {
            for matter in matters where !claim.intersection(matter).subtracting(genericMatterStems).isEmpty { return true }
        }
        return false
    }

    /// Stems too common to tie a decision to one open matter.
    private static let genericMatterStems: Set<String> = [
        "meeting", "next", "today", "tomorrow", "week", "plan", "team", "work", "item", "point", "issue", "time"
    ]

    private static let discussionVerbs: Set<String> = [
        "discuss", "decide", "determine", "deliberate", "debate", "brainstorm", "consider", "settle"
    ]
    private static let outcomeVerbs: Set<String> = ["handle", "finalize", "finalise", "settle", "resolve", "decide", "set", "fix"]

    private static let titleLeadWords: Set<String> = ["to", "please", "also", "then"]

    private static func titleWords(_ title: String) -> [String] {
        var words: [String] = []
        for piece in title.split(whereSeparator: { $0.isWhitespace }) {
            let word = String(piece).lowercased().trimmingCharacters(in: CharacterSet.punctuationCharacters)
            if !word.isEmpty { words.append(word) }
        }
        while words.count > 1, let first = words.first, titleLeadWords.contains(first) { words.removeFirst() }
        return words
    }

    private static func isDiscussionTitle(_ title: String) -> Bool {
        let words = titleWords(title)
        guard let first = words.first else { return false }
        if discussionVerbs.contains(first) { return true }
        return first == "talk" && words.count > 1 && words[1] == "about"
    }

    /// Someone is asked or promises to do it ("can you", "please", "I'll", "needs to").
    private static func hasExplicitRequest(_ sentences: [String]) -> Bool {
        let pattern = #"(?i)\b(?:(?:can|could|would|will)\s+you|please|i'll|i\s+will|you'll|you\s+will|(?:needs?|has|have)\s+to|must|action\s+item)\b"#
        guard let regex = RegexCache.regex(pattern) else { return false }
        for raw in sentences {
            let sentence = raw.replacingOccurrences(of: "\u{2019}", with: "'")
            let range = NSRange(sentence.startIndex..<sentence.endIndex, in: sentence)
            if regex.firstMatch(in: sentence, options: [], range: range) != nil { return true }
        }
        return false
    }

    /// "Discuss X", "talk about X" and "decide X" describe the conversation, not an action, unless someone is
    /// explicitly asked to do it. A task that only restates a matter the meeting left open is not an action either.
    private static func isNonActionTask(_ task: SuggestedTask, _ grounding: Grounding, _ matters: [Set<String>]) -> Bool {
        let parts = verbAndObject(task.title)
        if isDiscussionTitle(task.title) {
            if !hasExplicitRequest(grounding.sentences(for: task.evidence)) { return true }
            for matter in matters where !matter.isDisjoint(with: parts.object) { return true }
            return false
        }
        guard !parts.object.isEmpty else { return false }
        if parts.verb.isEmpty || outcomeVerbs.contains(parts.verb) {
            for matter in matters where parts.object.isSubset(of: matter) { return true }
            return false
        }
        // A concrete task about a matter the meeting left open ("send the design change proposal" when the
        // design change is undecided) needs someone to be asked or to promise it in the cited sentences.
        let touchesOpenMatter = matters.contains { !$0.isDisjoint(with: parts.object) }
        guard touchesOpenMatter else { return false }
        let cited = grounding.sentences(for: task.evidence)
        return !hasExplicitRequest(cited) && !hasHindiRequestOrPromise(cited)
    }

    private static let hindiRequestCues = ["\u{0938}\u{0915}\u{0924}\u{0947} \u{0939}\u{094B}", "\u{0938}\u{0915}\u{0924}\u{0940} \u{0939}\u{094B}",
        "\u{0926}\u{094B}\u{0917}\u{0947}", "\u{0926}\u{094B}\u{0917}\u{0940}",
        "\u{0926}\u{0942}\u{0902}\u{0917}\u{093E}", "\u{0926}\u{0942}\u{0902}\u{0917}\u{0940}",
        "\u{0926}\u{0942}\u{0901}\u{0917}\u{093E}", "\u{0926}\u{0942}\u{0901}\u{0917}\u{0940}",
        "\u{0915}\u{0930}\u{094B}\u{0917}\u{0947}", "\u{0915}\u{0930}\u{094B}\u{0917}\u{0940}",
        "\u{092D}\u{0947}\u{091C} \u{0926}\u{094B}",
        "sakte ho", "sakti ho", "doge", "dogi", "dunga", "dungi", "karoge", "karogi", "bhej do", "kar do"]

    /// Hindi and Hinglish requests and promises ("kya tum ... kar sakte ho", "main bhej dunga", "bhej do").
    private static func hasHindiRequestOrPromise(_ sentences: [String]) -> Bool {
        for sentence in sentences {
            let lower = sentence.lowercased()
            if hindiRequestCues.contains(where: { lower.contains($0) }) { return true }
        }
        return false
    }

    private static func stems(_ text: String) -> Set<String> {
        Set(meaningfulTokens(text).map(stem))
    }

    private static func stem(_ word: String) -> String {
        for suffix in ["ing", "ed", "es", "s", "e"] where word.count - suffix.count >= 3 && word.hasSuffix(suffix) {
            return String(word.dropLast(suffix.count))
        }
        return word
    }

    static func category(for title: String) -> String {
        let lower = title.lowercased()
        if ["research", "investigate", "check"].contains(where: lower.contains) { return "Research" }
        if ["review", "approve"].contains(where: lower.contains) { return "Review/Approve" }
        if ["create", "update", "prepare", "draft"].contains(where: lower.contains) { return "Create/Update" }
        if ["schedule", "contact", "call", "email", "organize", "arrange"].contains(where: lower.contains) { return "Coordination" }
        return "Follow-up"
    }
}
