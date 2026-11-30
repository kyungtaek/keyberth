import XCTest
@testable import MicroCore

final class AppProfileTests: XCTestCase {
    func testEncoderDefaultsBelongToEachProfile() {
        for input in ["ENC_CCW","ENC_CW","ENC_PRESS"] {
            XCTAssertEqual(AppProfile.cmux.defaultBinding(input), input)
            for profile in AppProfile.initial where profile != .cmux {
                XCTAssertEqual(profile.defaultBinding(input), "none")
            }
        }
    }

    func testSlackActionCoverageAndUnreadPermalinks() {
        XCTAssertEqual(SlackAction.inputs.count, 17)
        XCTAssertEqual(SlackAction.inputs.count, SlackAction.labels.count)
        for input in SlackAction.inputs {
            XCTAssertEqual(SlackAction.input(AppProfile.slack.defaultBinding(input)), input)
        }
        XCTAssertNil(SlackAction.input("slack.ENC_PRESS"))
        let url = URL(string:"https://example.slack.com/archives/C123/p1712345678123456")!
        XCTAssertEqual(SlackAction.permalink(url)?.channel, "C123")
        XCTAssertEqual(SlackAction.permalink(url)?.timestamp, "1712345678123456")
        XCTAssertNil(SlackAction.permalink(URL(string:"https://example.org/archives/C123/p1712345678123456")!))
        XCTAssertNil(SlackAction.permalink(URL(string:"https://example.slack.com/archives/C123")!))
    }
    func testSlackDestinationsAndViews() {
        XCTAssertTrue(AppProfile.allCases.contains { $0.isSlack && $0.selectable })
        for view in ["unreads","activity","todos"] { XCTAssertEqual(SlackAction.input("slack."+view),view) }
        XCTAssertEqual(SlackAction.destination("open:https://app.slack.com/client/T123/D123")?.absoluteString,"slack://channel?team=T123&id=D123")
        XCTAssertEqual(SlackAction.destination("open:https://acme.slack.com/archives/C123/p123?x=1")?.absoluteString,"https://acme.slack.com/archives/C123")
        XCTAssertNil(SlackAction.input("slack.open:https://acme.slack.com.example.org/archives/C123"))
    }

    func testRecommendedChoiceMovement() {
        let menu="Question 1/1\n› 1. First\n  2. Second (Recommended)\n  3. Other\n tab to add notes | enter to submit answer | esc to interrupt"
        XCTAssertEqual(RecommendedChoice.movement(in:menu),1)
        XCTAssertEqual(RecommendedChoice.movement(in:menu.replacingOccurrences(of:"› 1.",with:"  1.").replacingOccurrences(of:"  3.",with:"› 3.")),-1)
        XCTAssertNil(RecommendedChoice.movement(in:menu+"\n$ "))
        XCTAssertNil(RecommendedChoice.movement(in:menu.replacingOccurrences(of:"First",with:"First (추천)")))
        XCTAssertNil(RecommendedChoice.movement(in:menu.replacingOccurrences(of:"(Recommended)",with:"")))
    }

    func testSlackChannelIdentityAcrossWorkspaces() throws {
        let channel=try XCTUnwrap(SlackConversation(team:"T123",channel:"C456"))
        func parse(_ value:String, _ team:String?=nil)->SlackConversation? {
            SlackConversation.parse(URL(string:value)!,currentTeam:team)
        }
        XCTAssertEqual(parse("https://app.slack.com/client/T123/C456"),channel)
        XCTAssertEqual(parse("https://acme.slack.com/archives/C456/p1234567890123456","T123"),channel)
        XCTAssertNil(parse("https://acme.slack.com/archives/C456"))
        XCTAssertNil(parse("https://app.slack.com.example.org/client/T123/C456"))
        XCTAssertNotEqual(parse("https://app.slack.com/client/T567/C456"),channel)
        XCTAssertEqual(parse(channel.deepLink.absoluteString),channel)
    }
    func testAssistantLayoutsMatchMicroPositions() {
        for profile in [AppProfile.t3,.claudeCode,.codex] {
            for slot in 1...6 {
                XCTAssertEqual(profile.defaultBinding(String(format:"K%02d", slot)), "recent."+String(slot))
            }
        }
        let expected: [AppProfile:[String]] = [

            .claude:["cmd+b","ctrl+cmd+f","cmd+=","cmd+-","ctrl+shift+tab","ctrl+tab","escape","cmd+a","backspace","cmd+z","cmd+d","cmd+n","enter"]
        ]
        for (profile, keys) in expected {
            XCTAssertEqual((1...13).map { profile.defaultBinding(String(format:"K%02d",$0)) }, keys)
            for direction in ["up","down","left","right"] {
                XCTAssertEqual(profile.defaultBinding("JOY_"+direction.uppercased()),direction)
            }
        }
        XCTAssertEqual((7...13).map {AppProfile.codex.defaultBinding(String(format:"K%02d",$0))},["agent.dots","agent.approve","agent.decline","agent.fork","agent.mic","agent.newChat","agent.submit"])
        XCTAssertEqual(AppProfile(rawValue:"app.org.example.Editor")?.bundleIDs,["org.example.Editor"])
        for index in 7...13 {
            let key=String(format:"K%02d",index)
            XCTAssertEqual(AppProfile.claudeCode.defaultBinding(key),AppProfile.claude.defaultBinding(key))
        }
    }

    func testT3PanelAndConversationBindings() {
        let inputs = ["JOY_DOWN","JOY_RIGHT","K07","K08","K09","K10","K11","K12","K13"]
        let actions = inputs.map { AppProfile.t3.defaultBinding($0) }
        XCTAssertEqual(actions, ["agent.terminal","agent.rightPanel","agent.newChat","agent.approve","agent.settle","agent.fork","agent.dictate","agent.stop","agent.submit"])
        XCTAssertNotNil(AppProfile.t3.agentActions["agent.decline"])
        XCTAssertNotNil(AppProfile.t3.agentActions["agent.nextPending"])
        XCTAssertTrue(actions.allSatisfy { AppProfile.t3.agentActions[$0] != nil })
        XCTAssertEqual(AppProfile.t3.defaultBinding("JOY_UP"),"up")
        XCTAssertEqual(AppProfile.t3.defaultBinding("JOY_LEFT"),"left")
    }

    func testBindingsAndApplicationIdentity() {
        let ids = AppProfile.allCases.flatMap(\.bundleIDs)
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertEqual(AppProfile.cmux.defaultBinding("K01"), "K01")
        XCTAssertEqual(AppProfile.slack.defaultBinding("K01"), "slack.K01")
        XCTAssertEqual(AppProfile.obsidian.defaultBinding("K01"), "cmd+o")
    }
}
