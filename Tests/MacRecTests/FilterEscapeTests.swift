import Testing
@testable import MacRec

/// The RNNoise model path goes into -filter_complex (issue #20). Checked against ffmpeg 8 with a real model at such a path.
@Suite struct FilterEscapeTests {
    @Test func plainPathIsUnchanged() {
        #expect(Processor.filterValue("/Applications/MacRec.app/Contents/Resources/sh.rnnn")
                == "/Applications/MacRec.app/Contents/Resources/sh.rnnn")
    }

    @Test func escapesBothLevels() {
        #expect(Processor.filterValue("/a/Pat's: x, [d]; e\\f/m.rnnn") == "/a/Pat\\\\\\'s\\\\: x\\, \\[d\\]\\; e\\\\\\\\f/m.rnnn")
    }
}
