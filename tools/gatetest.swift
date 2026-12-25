// Checks the rule that decides when Live Assist answers.
//   swiftc -o /tmp/gatetest tools/gatetest.swift Sources/QuestionGate.swift && /tmp/gatetest

import Foundation

@main
struct GateTest {
    static var failed = 0
    static var ran = 0

    static func check(_ name: String, _ got: QuestionGate.Verdict, _ want: QuestionGate.Verdict) {
        ran += 1
        if got != want { failed += 1; print("FAIL \(name): got \(got), wanted \(want)") }
    }

    static func main() {
        let ask = QuestionGate.Verdict.ask, wait = QuestionGate.Verdict.wait
        let keep = QuestionGate.Verdict.keep, drop = QuestionGate.Verdict.drop
        let d = { (text: String, quiet: TimeInterval) in QuestionGate.decide(text, quiet: quiet) }

        // Questions are answered after a short pause, and not before it.
        check("question mark", d("What is your biggest weakness?", 1.2), ask)
        check("too soon", d("What is your biggest weakness?", 0.8), wait)
        check("no mark, question word", d("how would you design a rate limiter", 1.2), ask)
        check("tell me about", d("Tell me about a time you disagreed with your manager.", 1.2), ask)
        check("walk me through", d("So walk me through your resume", 1.2), ask)
        check("explain", d("Explain the difference between a process and a thread.", 1.2), ask)
        check("difference between", d("And the difference between TCP and UDP", 1.2), ask)
        check("could you", d("Could you describe your current role", 1.2), ask)
        check("lead-in then question", d("Thanks for joining us today. Why do you want to work here?", 1.2), ask)
        check("question then take your time", d("What would you do differently? Take your time.", 1.2), ask)
        check("short follow-up", d("Why is that?", 1.2), ask)
        check("okay so question", d("Okay, so how does garbage collection work in Java?", 1.2), ask)

        // Still talking: wait for the rest.
        check("trails off", d("Can you tell me about", 1.5), wait)
        check("trails off, long pause", d("Can you tell me about", 2.6), ask)
        check("trails on and", d("We use Kubernetes and", 2.0), wait)
        check("sound still playing", QuestionGate.decide("What is your biggest weakness?", quiet: 1.2, soundQuiet: 0.1), wait)
        check("sound but words long stopped", QuestionGate.decide("What is your biggest weakness?", quiet: 5.1, soundQuiet: 0.1), ask)

        // Statements are kept as background, never answered.
        check("statement", d("We are a team of twelve engineers working on payments.", 2.6), keep)
        check("statement too soon", d("We are a team of twelve engineers working on payments.", 1.5), wait)
        check("statement, short pause is not enough", d("I have been at this company for four years now.", 1.2), wait)

        // Remarks and small talk are dropped.
        check("remark waits", d("Okay great.", 3), wait)
        check("remark dropped", d("Okay great.", 8.1), drop)
        check("right?", d("Right?", 8.1), drop)
        check("you know?", d("You know?", 8.1), drop)
        check("how are you", d("Hi, how are you?", 1.2), drop)
        check("can you hear me", d("Can you hear me okay?", 1.2), drop)
        check("see my screen", d("Can you see my screen?", 1.2), drop)
        check("give me a second", d("Give me a second to pull that up.", 1.2), drop)
        check("does that make sense", d("Does that make sense?", 1.2), drop)
        check("empty", d("  ", 10), wait)

        // A real question after small talk still counts.
        check("small talk then question", d("How are you? Tell me about yourself.", 1.2), ask)

        ran += 1
        if QuestionGate.normalised("What's your NAME?") != QuestionGate.normalised("what's your name") {
            failed += 1; print("FAIL normalised")
        }

        // The microphone hearing the speakers is not you talking.
        let theirs = "So tell me about a time you disagreed with your manager"
        for (name, said, want) in [
            ("echo of their words", "tell me about a time you disagreed with your manager", true),
            ("echo with a misheard word", "so tell me about a time you disagree with your manager", true),
            ("your own answer", "Sure, last year we argued about the release date for the billing project", false),
            ("too short to judge", "your manager", false),
        ] {
            ran += 1
            if QuestionGate.isEcho(said, of: theirs) != want { failed += 1; print("FAIL echo: \(name)") }
        }
        ran += 1
        if QuestionGate.isEcho("tell me about it", of: "") { failed += 1; print("FAIL echo: nothing heard") }

        print("\(ran - failed) of \(ran) passed")
        exit(failed == 0 ? 0 : 1)
    }
}
