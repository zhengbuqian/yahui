#if os(macOS)
import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import ChatHost

/// The opened views of question, plan, skill and sub-agent calls, a call's locations and a dropped output: their rows,
/// what the ZeroKit chat draws and offers for them, what selecting them copies, and their heights.
@Suite("ZeroKit tool detail views", .serialized)
@MainActor
struct ZeroKitToolDetailViewsTests {
    typealias Row = ZeroKitChatTimeline.ToolViewRow
    typealias F = ZeroKitToolViewsTests

    static func with(_ item: (String, String), _ fields: String) -> (String, String) {
        (item.0, item.1.replacingOccurrences(of: #","display":"#, with: ",\(fields),\"display\":"))
    }

    static let question = F.tool("q1", 110, name: "AskUserQuestion", kind: "other", summary: "Which database?",
                                 display: #"{"type":"question","questions":[{"id":"a","text":"Which database should the service use?","options":[{"label":"Postgres","description":"A server, the team knows it"},{"label":"SQLite","description":"A file next to the service"}]},{"id":"b","text":"Add a cache?","options":[{"label":"Yes"},{"label":"No"}]},{"id":"c","text":"Anything else?","options":[]}],"answers":[{"question_id":"a","answers":["SQLite"]},{"question_id":"c","answers":["Keep the old config file"]}]}"#)
    static let declined = with(F.tool("q2", 120, name: "AskUserQuestion", kind: "other", summary: "Deploy now?",
                                      display: #"{"type":"question","questions":[{"text":"Deploy now?","options":[{"label":"Yes"},{"label":"Later"}]}]}"#),
                               #""error":"declined""#)

    static let planText = "# Move the cache\n\nSteps:\n\n1. Read the **current** cache code\n2. Move it behind `CacheStore`\n\nThen run the tests."
    static let plan = with(F.tool("p1", 130, name: "ExitPlanMode", kind: "plan", summary: "Plan",
                                  display: #"{"type":"plan","body":{"text":\#(F.json(planText))},"edited_by_user":true}"#),
                           #""decision":{"outcome":"denied","label":"Rejected","text":"Keep the old API"}"#)

    static let skill = F.tool("k1", 140, name: "Skill", kind: "other", summary: "release-notes",
                              display: #"{"type":"skill","name":"release-notes","args":"{\"version\":\"1.2.0\"}"}"#,
                              output: "Loaded the skill")

    static let task = with(F.tool("t1", 150, name: "Task", kind: "agent", summary: "Find the slow query",
                                  display: #"{"type":"task","agent_type":"Explore","description":"Find the slow query","background":true}"#,
                                  output: "The slow query is in Sources/App/Report.swift:88.\nIt reads every row twice."),
                           #""child_conversation":"child-1""#)

    static let located = with(F.tool("l1", 160, name: "lookup", kind: "other", summary: "lookup",
                                     display: #"{}"#, output: "two places"),
                              #""locations":[{"path":"/Users/example/project/Sources/App/Model.swift","line":12},{"path":"/Users/example/project/README.md"}]"#)
    static let cleared = with(F.tool("c1", 170, name: "Bash", kind: "execute", summary: "make",
                                     display: #"{"type":"other"}"#), #""output_cleared":true"#)

    // MARK: Rows

    /// Each question with its choices, the chosen ones picked, an answer in words a picked choice of its own, an
    /// unanswered question saying so; a declined call says it was declined. Before: an INPUT box of JSON.
    @Test func questionRowsPairAnswersWithTheirQuestions() throws {
        let tc = try F.toolCall(Self.question)
        let view = try #require(tc.view)
        #expect(view.kind == .question)
        #expect(view.rows == [
            Row(kind: .question, text: "Which database should the service use?"),
            Row(kind: .choice, text: "Postgres", detail: "A server, the team knows it"),
            Row(kind: .choice, text: "SQLite", detail: "A file next to the service", picked: true),
            Row(kind: .question, text: "Add a cache?"),
            Row(kind: .choice, text: "Yes"), Row(kind: .choice, text: "No"),
            Row(kind: .note, text: "No answer recorded"),
            Row(kind: .question, text: "Anything else?"),
            Row(kind: .choice, text: "Keep the old config file", picked: true),
        ])
        #expect(view.count == "2 of 3 answered")
        #expect(tc.sections.isEmpty)

        let declined = try #require(try F.toolCall(Self.declined).view)
        #expect(declined.rows.last == Row(kind: .note, text: "No answer recorded"))
        let rejected = try #require(ZeroKitChatTimeline.questionView(questions: [["text": "Deploy now?"]], answers: [], state: "rejected"))
        #expect(rejected.rows == [Row(kind: .question, text: "Deploy now?"), Row(kind: .note, text: "Declined")])
        let secret = try #require(ZeroKitChatTimeline.questionView(questions: [["text": "Token?"]],
                                                                    answers: [["answers": ["abc"], "secret": true]], state: "succeeded"))
        #expect(secret.rows == [Row(kind: .question, text: "Token?"), Row(kind: .note, text: "Hidden")], "a secret answer is never shown")
    }

    /// A question call that ended without an answer from the user, as the record tells it (`decision.outcome`).
    static func ended(_ id: String, _ pos: Int, _ decision: String, answers: String = "[]") -> (String, String) {
        with(F.tool(id, pos, name: "ask", kind: "other", summary: "Which shape?",
                    display: #"{"type":"question","questions":[{"id":"q1","text":"Which shape should the badge have?","options":[{"label":"Circle"},{"label":"Square"}]}],"answers":\#(answers)}"#),
             #""decision":\#(decision)"#)
    }
    static let endings = [
        ended("e1", 210, #"{"outcome":"timed_out"}"#),
        ended("e2", 220, #"{"outcome":"auto_selected","label":"Square"}"#, answers: #"[{"question_id":"q1","answers":["Square"]}]"#),
        ended("e3", 230, #"{"outcome":"skipped"}"#),
        ended("e4", 240, #"{"outcome":"cancelled"}"#),
    ]

    /// A question call's ending stands where its answer would: timed out, skipped and cancelled in place of "No answer
    /// recorded"; one chosen at the timeout has the choice taken picked and says so under it, or with the label where
    /// no answer is recorded. Another outcome changes nothing. Before: "No answer recorded" for all four, and nothing
    /// under the choice taken at the timeout.
    @Test func questionRowsSayHowTheCallEnded() throws {
        let q = Row(kind: .question, text: "Which shape should the badge have?")
        let circle = Row(kind: .choice, text: "Circle"), square = Row(kind: .choice, text: "Square")
        let rows = try Self.endings.map { try #require(try F.toolCall($0).view).rows }
        #expect(rows[0] == [q, circle, square, Row(kind: .note, text: "Timed out")])
        #expect(rows[1] == [q, circle, Row(kind: .choice, text: "Square", picked: true), Row(kind: .note, text: "Chosen automatically")])
        #expect(rows[2] == [q, circle, square, Row(kind: .note, text: "Skipped")])
        #expect(rows[3] == [q, circle, square, Row(kind: .note, text: "Cancelled")])
        let unrecorded = try #require(try F.toolCall(Self.ended("e5", 250, #"{"outcome":"auto_selected","label":"Square"}"#)).view)
        #expect(unrecorded.rows.last == Row(kind: .note, text: "Chosen automatically · Square"))
        let bare = try #require(try F.toolCall(Self.ended("e6", 260, #"{"outcome":"auto_selected"}"#)).view)
        #expect(bare.rows.last == Row(kind: .note, text: "Chosen automatically"))
        let other = try #require(try F.toolCall(Self.ended("e7", 270, #"{"outcome":"answered"}"#)).view)
        #expect(other.rows.last == Row(kind: .note, text: "No answer recorded"))
    }

    /// A question call that got no answer (timed out, skipped, cancelled) ends its collapsed row in the ending's word in
    /// the quiet colour, not the success tick; one chosen at the timeout keeps the tick. Before: the tick for all four.
    @Test func unansweredQuestionRowsEndInTheirWordNotTheTick() throws {
        let marks = try Self.endings.map { try F.toolCall($0).endMark }
        #expect(marks == [.word("Timed out", danger: false), .tick, .word("Skipped", danger: false), .word("Cancelled", danger: false)])
        #expect(try F.toolCall(Self.ended("e7", 270, #"{"outcome":"answered"}"#)).endMark == .tick)
    }

    /// The four endings opened, light and dark: each row laid out at its measured height.
    @Test func questionEndingPictures() throws {
        for mode in F.modes.prefix(2) {
            let f = try F.Fixture(items: Self.endings, light: mode.light, width: mode.width, height: 1200)
            for (id, _) in Self.endings { f.click("tool:\(id)") }
            _ = try f.settle(shot: "question-endings-\(mode.name)")
            f.expectLaidOut("\(mode.name) endings")
        }
    }

    /// A plan's document is Markdown with its outcome; a skill its name and its arguments as JSON code; a sub-agent
    /// its type and its result; any call its locations as links and a dropped output in one line. Before: generic
    /// INPUT / OUTPUT boxes, locations and the dropped output not drawn.
    @Test func planSkillTaskLocationsAndClearedRows() throws {
        let plan = try F.toolCall(Self.plan)
        #expect(plan.view?.kind == .plan && plan.view?.count == "Edited by you · Rejected: Keep the old API")
        #expect(plan.planBlocks.count >= 4 && plan.sections.isEmpty)

        let skill = try F.toolCall(Self.skill)
        #expect(skill.view?.title == "release-notes" && skill.view?.language == "json")
        #expect(skill.view?.rows.map(\.text) == ["{", #"  "version" : "1.2.0""#, "}"])
        #expect(skill.sections.map(\.key) == ["out"], "what the call returned stays under the arguments")

        let task = try F.toolCall(Self.task)
        #expect(task.view?.kind == .task && task.view?.count == "Explore · background")
        #expect(task.view?.rows.map(\.text) == ["The slow query is in Sources/App/Report.swift:88.", "It reads every row twice."])

        let located = try F.toolCall(Self.located)
        #expect(located.extraView?.rows == [
            Row(kind: .file, text: "/Users/example/project/Sources/App/Model.swift:12", link: "/Users/example/project/Sources/App/Model.swift", linkLine: 12),
            Row(kind: .file, text: "/Users/example/project/README.md", link: "/Users/example/project/README.md"),
        ])
        #expect(located.sections.map(\.key) == ["out"])
        let cleared = try F.toolCall(Self.cleared)
        #expect(cleared.extraView?.rows == [Row(kind: .note, text: "Output no longer available")])
    }

    /// A location the opened view already shows is not listed again: a read's file at a line the read draws, an
    /// edit's file; another file, or a line the read does not draw, is. Before: a second card under the read view
    /// and under the diff view holding only the path the view's header shows.
    @Test func locationsTheOpenedViewShowsAreNotListedAgain() throws {
        let path = "/Users/example/project/Sources/App/Model.swift"
        let read = try F.toolCall(Self.with(F.read, #""locations":[{"path":"\#(path)","line":121},{"path":"Sources/App/Model.swift"}]"#))
        #expect(read.view?.kind == .read && read.extraView == nil)
        let readElsewhere = try F.toolCall(Self.with(F.read, #""locations":[{"path":"\#(path)","line":300},{"path":"/Users/example/project/README.md"}]"#))
        #expect(readElsewhere.extraView?.rows.map(\.text) == ["\(path):300", "/Users/example/project/README.md"])
        let edit = try F.toolCall(Self.with(F.edit, #""locations":[{"path":"\#(path)","line":10}]"#))
        #expect(!edit.diffFiles.isEmpty && edit.extraView == nil)
        // A call without a view lists them all.
        #expect(try F.toolCall(Self.located).extraView?.rows.count == 2)
    }

    // MARK: Drawn

    /// Opened: questions and choices are drawn as text (no JSON); the plan's Markdown is drawn with its outcome; the
    /// skill's name and arguments; the sub-agent's row has the one Open, which opens its conversation; locations are
    /// links to their lines; a dropped output one quiet line. Every row is laid out at its measured height, closed and opened.
    @Test func openedDetailViewsDrawTheirContent() throws {
        for mode in F.modes {
            let f = try F.Fixture(items: [Self.question, Self.declined, Self.plan, Self.skill, Self.task, Self.located, Self.cleared],
                                  light: mode.light, width: mode.width, height: 2600)
            var closed: [String: Float] = [:]
            for id in ["q1", "q2", "p1", "k1", "t1", "l1", "c1"] { closed[id] = f.height(id) }
            for id in ["q1", "q2", "p1", "k1", "t1", "l1", "c1"] { f.click("tool:\(id)") }
            let hits = try f.settle(shot: "detail-\(mode.name)")
            for id in ["q1", "q2", "p1", "k1", "t1", "l1", "c1"] {
                #expect((f.height(id) ?? 0) > (closed[id] ?? 0) + 15, "\(mode.name): \(id) opens")
            }

            #expect(f.lines("q1").map(\.text) == ["Which database should the service use?", "Postgres", "SQLite", "Add a cache?", "Yes", "No",
                                                  "Anything else?", "Keep the old config file"])
            let planLines = f.lines("p1").map(\.text)
            #expect(planLines.contains("Move the cache") && planLines.contains { $0.contains("current") && !$0.contains("**") },
                    "\(mode.name): the plan is drawn as Markdown: \(planLines)")
            #expect(F.hit(hits, "copy:tool:p1:view")?.label == "Copy plan")
            #expect(F.hit(hits, "copy:tool:k1:view")?.label == "Copy arguments")
            #expect(f.lines("k1").map(\.text).prefix(3) == ["{", #"  "version" : "1.2.0""#, "}"])

            // One Open: the row's; the opened view adds none.
            #expect(F.hit(hits, "subagent:t1:view") == nil, "\(mode.name): no second Open inside the opened view")
            let open = try #require(F.hit(hits, "subagent:t1"))
            #expect(open.label == "Open Find the slow query")
            var opened: String?
            f.controller.onOpenSubagent = { cid, _ in opened = cid }
            f.click("subagent:t1")
            #expect(opened == "child-1", "Open opens the sub-agent")
            #expect(f.lines("t1").map(\.text) == ["The slow query is in Sources/App/Report.swift:88.", "It reads every row twice."])

            #expect(F.hit(hits, "link:toolview:l1:extra:0")?.label == "/Users/example/project/Sources/App/Model.swift:12")
            #expect(f.lines("l1").map(\.text).suffix(2) == ["Sources/App/Model.swift:12", "README.md"], "paths as the folder sees them")
            #expect(f.lines("c1").isEmpty, "the dropped output is a note, not content")
            f.expectLaidOut(mode.name)

            let g = try F.Fixture(items: [Self.question, Self.plan], light: mode.light, width: mode.width, height: 1100)
            g.click("tool:q1")
            g.click("tool:p1")
            _ = try g.settle(shot: "question-plan-\(mode.name)")
            g.expectLaidOut("\(mode.name) question and plan")
        }
    }
}
#endif
