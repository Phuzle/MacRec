import AppKit
import SwiftUI
import Testing
@testable import MacRec

@Suite struct MotionTests {
    @Test func reduceMotionTurnsEveryAnimationOff() {
        #expect(Motion.enter(reduced: true) == nil)
        #expect(Motion.leave(reduced: true) == nil)
        #expect(Motion.change(reduced: true) == nil)
        #expect(Motion.snap(reduced: true) == nil)
    }

    @Test func otherwiseTheyRun() {
        #expect(Motion.enter(reduced: false) != nil)
        #expect(Motion.leave(reduced: false) != nil)
        #expect(Motion.change(reduced: false) != nil)
        #expect(Motion.snap(reduced: false) != nil)
    }

    @Test func durationsMatchTheWebTokens() {
        // web/src/index.css: --motion-exit 120ms, --motion-fast 150ms, --motion-base 250ms, --motion-slow 300ms.
        #expect(Motion.exit == 0.12)
        #expect(Motion.fast == 0.15)
        #expect(Motion.base == 0.25)
        #expect(Motion.slow == 0.30)
    }
}

@MainActor @Suite struct RegionViewTests {
    private func key(_ code: UInt16) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                         characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: code)!
    }
    private func mouse(_ type: NSEvent.EventType, _ p: NSPoint) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                           eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    @Test func answersOnceWhileItFadesOut() {
        let v = RegionView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        var answers: [CGRect?] = []
        v.onDone = { answers.append($0) }
        v.keyDown(with: key(53))
        v.keyDown(with: key(53))
        v.mouseDown(with: mouse(.leftMouseDown, NSPoint(x: 10, y: 10)))
        v.mouseUp(with: mouse(.leftMouseUp, NSPoint(x: 10, y: 10)))
        #expect(answers.count == 1)
        #expect(answers.first! == nil)
    }

    @Test func aTinyDragIsNoSelection() {
        let v = RegionView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        var answers: [CGRect?] = []
        v.onDone = { answers.append($0) }
        v.mouseDown(with: mouse(.leftMouseDown, NSPoint(x: 10, y: 10)))
        v.mouseDragged(with: mouse(.leftMouseDragged, NSPoint(x: 30, y: 30)))
        v.mouseUp(with: mouse(.leftMouseUp, NSPoint(x: 30, y: 30)))
        #expect(answers.count == 1)
        #expect(answers.first! == nil)
    }
}
