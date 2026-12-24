import SwiftUI
import Testing
import UIKit
@testable import ReDollars

@MainActor
@Suite("文本工具面板的开合与输入栏宿主")
struct ComposerToolsPanelTests {

    // MARK: - 时间线

    @Test("展开时卡片先长到位，工具后淡入；两端都是静止值")
    func timelineGrowsCardBeforeShowingTools() {
        let closed = ComposerToolsTimeline(progress: 0, reduceMotion: false)
        #expect(closed.expansion == 0)
        #expect(closed.toolsOpacity == 0)

        let open = ComposerToolsTimeline(progress: 1, reduceMotion: false)
        #expect(open.expansion == 1)
        #expect(open.toolsOpacity == 1)

        // 工具开始露面时，卡片已经长过大半，图标不会浮在消息上。
        let early = ComposerToolsTimeline(progress: 0.4, reduceMotion: false)
        #expect(early.toolsOpacity == 0)
        #expect(early.expansion > 0.5)
        #expect(ComposerToolsTimeline(progress: 0.7, reduceMotion: false).expansion == 1)
    }

    @Test("进度单调，途中掉头不会跳回去再来")
    func timelineIsMonotonic() {
        let steps = stride(from: 0.0, through: 1.0, by: 0.02).map {
            ComposerToolsTimeline(progress: $0, reduceMotion: false)
        }
        for (previous, next) in zip(steps, steps.dropFirst()) {
            #expect(next.expansion >= previous.expansion)
            #expect(next.toolsOpacity >= previous.toolsOpacity)
        }
    }

    @Test("减弱动态效果时卡片不做位移，只淡入淡出")
    func reduceMotionOnlyFades() {
        #expect(ComposerToolsTimeline(progress: 0, reduceMotion: true).expansion == 0)
        let mid = ComposerToolsTimeline(progress: 0.3, reduceMotion: true)
        #expect(mid.expansion == 1)
        #expect(mid.toolsOpacity == 0.3)
    }

    @Test("面板高度由常量推出，链接行比两排按钮矮")
    func growthComesFromConstants() {
        let buttons = ComposerToolsMetrics.barHeight(showsLinkRow: false)
        let link = ComposerToolsMetrics.barHeight(showsLinkRow: true)
        #expect(buttons == 76)
        #expect(link == 36)
        #expect(ComposerToolsMetrics.growth(barHeight: buttons, layout: .double) == 85)
        #expect(ComposerToolsMetrics.growth(barHeight: buttons, layout: .single) == 90)
        #expect(ComposerToolsMetrics.growth(barHeight: link, layout: .double) == 45)
    }

    // MARK: - 收起途中画面不换行

    @Test("从链接行直接收起时，面板保持链接行直到下次打开")
    func closingFromLinkRowKeepsItOnScreen() {
        let state = ComposerFormatterState()
        let text = "点这里打开"
        let range = NSRange(location: 1, length: 2)
        state.handleSelectionChange(text: text, selection: range, isFocused: true, isComposing: false)
        #expect(!state.showsLinkRow)

        #expect(state.enterLinkMode(text: text, liveSelection: range))
        #expect(state.showsLinkRow)

        state.handleProgrammaticTextChange(newText: "")
        #expect(!state.isVisible)
        #expect(!state.isLinkMode)
        #expect(state.showsLinkRow)

        _ = state.toggleManualMode(text: "", liveSelection: NSRange(location: 0, length: 0))
        #expect(state.isVisible)
        #expect(!state.showsLinkRow)
    }

    // MARK: - 宿主

    @Test("内容变高时宿主外框与底边都不动，只有键盘变化才平移")
    func hostFrameIgnoresContentHeight() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        let controller = UIViewController()
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true }

        let pin = ComposerWindowPin<EmptyView>.ComposerPinView()
        pin.frame = controller.view.bounds
        controller.view.addSubview(pin)

        func show(height: CGFloat, clearance: CGFloat) throws -> CGRect {
            pin.update(
                content: Color.clear.frame(height: height),
                clearance: clearance, columnWidth: nil, animationDuration: 0
            )
            window.layoutIfNeeded()
            let host = try #require(pin.subviews.first)
            return host.convert(host.bounds, to: window)
        }

        let closed = try show(height: 90, clearance: 300)
        let open = try show(height: 175, clearance: 300)
        #expect(open == closed)
        #expect(closed.maxY == window.bounds.maxY - 300)

        let lifted = try show(height: 175, clearance: 360)
        #expect(lifted.size == closed.size)
        #expect(lifted.maxY == closed.maxY - 60)
    }

    // MARK: - 发送失败时的草稿

    @Test("没发出去的文字还给输入框，等待期间新打的字也留下")
    func unsentTextReturnsWithoutLosingNewDraft() {
        #expect(ChatScreen.draftRestoring(unsent: "第一条", current: "") == "第一条")
        #expect(ChatScreen.draftRestoring(unsent: "第一条", current: "第一条") == "第一条")
        #expect(ChatScreen.draftRestoring(unsent: "第一条", current: "第二条") == "第一条\n第二条")
    }
}
