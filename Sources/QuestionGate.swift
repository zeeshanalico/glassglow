// Live Assist: deciding when the other person has finished asking something.
//
// Only text and time are judged here, so it can be tested without any audio
// (tools/gatetest.swift). The rule is a pause whose length depends on what was
// said: short after something shaped like a question, longer after anything
// else, and small talk is never answered.

import Foundation

enum QuestionGate {
    enum Verdict: Equatable {
        case wait   // still talking, or not quiet for long enough yet
        case ask    // a finished question
        case keep   // a finished statement: background for the next question
        case drop   // a remark or small talk: forget it
    }

    static let questionPause: TimeInterval = 1.1
    static let statementPause: TimeInterval = 2.5
    static let remarkLife: TimeInterval = 8
    static let statementWords = 6

    /// `quiet` is how long the words have gone unchanged; `soundQuiet` how long
    /// since anything audible. Speech that is still sounding is never cut off,
    /// unless the words stopped so long ago that the sound must be something else.
    static func decide(_ text: String, quiet: TimeInterval, soundQuiet: TimeInterval = .infinity) -> Verdict {
        let count = words(text).count
        guard count > 0 else { return .wait }
        if soundQuiet < 0.5, quiet < statementPause * 2 { return .wait }
        let question = isQuestion(text)
        if question, !trailsOff(text) {
            guard quiet >= questionPause else { return .wait }
            return isSmallTalk(text) ? .drop : .ask
        }
        if question || count >= statementWords {
            guard quiet >= statementPause else { return .wait }
            if question { return isSmallTalk(text) ? .drop : .ask }
            return .keep
        }
        return quiet >= remarkLife ? .drop : .wait
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().split { !($0.isLetter || $0.isNumber || $0 == "'" || $0 == "’") }.map(String.init)
    }

    /// The sentences of `text`, each with its closing mark.
    static func sentences(_ text: String) -> [String] {
        var out: [String] = []
        var current = ""
        for character in text {
            current.append(character)
            if character == "." || character == "?" || character == "!" {
                if !words(current).isEmpty { out.append(current.trimmingCharacters(in: .whitespacesAndNewlines)) }
                current = ""
            }
        }
        if !words(current).isEmpty { out.append(current.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return out
    }

    private static let askers: Set<String> = [
        "what", "what's", "whats", "why", "how", "how's", "when", "where", "who", "who's", "which", "whose",
        "can", "could", "would", "will", "do", "does", "did", "is", "are", "was", "were", "have", "has",
        "should", "explain", "describe", "define", "compare", "design", "implement",
    ]
    private static let askPhrases = [
        "tell me", "tell us", "walk me", "walk us", "talk me through", "talk us through", "talk about",
        "give me an", "give us an", "give me a ", "give us a ", "share an", "share a ",
        "difference between", "i'd like you to", "i would like you to", "i want you to",
        "what about", "how about", "curious", "write a ", "write an ", "let's say", "suppose", "imagine",
    ]
    private static let fillers: Set<String> = ["so", "okay", "ok", "alright", "right", "now", "and", "well", "great", "cool", "um", "uh", "then", "also", "but"]

    /// True when one sentence, taken alone, asks for something.
    static func asks(_ sentence: String) -> Bool {
        var w = words(sentence)
        while let first = w.first, fillers.contains(first), w.count > 1 { w.removeFirst() }
        guard let first = w.first else { return false }
        let lower = " " + w.joined(separator: " ") + " "
        let starts = askers.contains(first)
        if sentence.hasSuffix("?") {
            // "Right?" and "You know?" are not questions to answer.
            return w.count >= 3 || starts
        }
        if starts, w.count >= 3 { return true }
        return w.count >= 3 && askPhrases.contains { lower.contains(" " + $0) || lower.contains($0) }
    }

    /// The sentence that asks, looking at the last two (a question is often
    /// followed by "Take your time.").
    static func askingSentence(_ text: String) -> String? {
        sentences(text).suffix(2).reversed().first(where: asks)
    }

    static func isQuestion(_ text: String) -> Bool { askingSentence(text) != nil }

    private static let trailing: Set<String> = [
        "about", "the", "a", "an", "and", "or", "but", "so", "to", "of", "for", "with", "in", "on", "at",
        "is", "are", "was", "that", "which", "if", "when", "like", "um", "uh", "because", "your", "you", "how", "what",
    ]

    /// Ends on a word nobody ends a sentence on: the rest is still coming.
    static func trailsOff(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasSuffix("?") || trimmed.hasSuffix(".") || trimmed.hasSuffix("!") { return false }
        guard let last = words(trimmed).last else { return false }
        return trailing.contains(last)
    }

    private static let smallTalk = [
        "how are you", "how're you", "how is it going", "how's it going", "how is your day", "how's your day",
        "how have you been", "can you hear me", "can you see me", "can you see my screen", "can you see the screen",
        "are you there", "is that okay", "is that ok", "is this okay", "is this ok", "does that make sense",
        "does that sound good", "shall we start", "shall we begin", "can we start", "ready to start", "ready to begin",
        "are you ready", "give me a second", "give me a moment", "give me a minute", "give me one second",
        "what was that", "can you repeat", "could you repeat", "say that again", "is now a good time",
        "do you need a minute", "do you need a moment", "where are you calling from", "how was your weekend",
    ]

    /// Questions that are part of talking, not something to look up an answer to.
    static func isSmallTalk(_ text: String) -> Bool {
        guard let sentence = askingSentence(text) else { return false }
        let lower = words(sentence).joined(separator: " ")
        return smallTalk.contains { lower.contains($0) }
    }

    /// True when `said` is mostly words that `theirs` already contains: the
    /// microphone picking up the speakers, not a second person talking.
    static func isEcho(_ said: String, of theirs: String) -> Bool {
        let mine = words(said)
        guard mine.count >= 3 else { return false }
        let heard = Set(words(theirs))
        guard !heard.isEmpty else { return false }
        let shared = mine.filter { heard.contains($0) }.count
        return Double(shared) / Double(mine.count) >= 0.7
    }

    /// For telling a repeat of the last question from a new one.
    static func normalised(_ text: String) -> String { words(text).joined(separator: " ") }
}
