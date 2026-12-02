import Foundation
import SwiftUI
import Testing

@testable import DinnerOS

/// Build 124: on the iPhone Duo's cover screen a long sheet's Save is pinned under the form,
/// since the bar's own scrolls out of reach; and a QA-only switch fails one save so UI tests can
/// check the button after a failure.
struct CoverScreenConfirmTests {
    @Test func pinsOnTheCoverScreenUpright() {
        // The cover screen's button column: a safe area on one side only.
        let cover = EdgeInsets(top: 0, leading: 56, bottom: 0, trailing: 0)
        #expect(DSCoverScreenConfirm.pins(vertical: .regular, safeArea: cover))
    }

    @Test func leavesEveryOtherScreenAlone() {
        let phone = EdgeInsets(top: 59, leading: 0, bottom: 34, trailing: 0)
        let sideways = EdgeInsets(top: 0, leading: 59, bottom: 21, trailing: 59)
        #expect(!DSCoverScreenConfirm.pins(vertical: .regular, safeArea: phone))
        #expect(!DSCoverScreenConfirm.pins(vertical: .compact, safeArea: sideways))
        // Held sideways with a one-sided inset still keeps the top bar.
        #expect(
            !DSCoverScreenConfirm.pins(
                vertical: .compact, safeArea: EdgeInsets(top: 0, leading: 59, bottom: 0, trailing: 0)))
        #expect(
            !DSCoverScreenConfirm.pins(vertical: nil, safeArea: EdgeInsets(top: 0, leading: 56, bottom: 0, trailing: 0))
        )
    }

    #if DEBUG
        @Test func failsEachListedWriteOnce() {
            let fail = QAFailOnce(spec: " /invitations , /companions,")
            #expect(fail.shouldFail(method: .post, path: "/api/v1/households/h1/invitations"))
            #expect(!fail.shouldFail(method: .post, path: "/api/v1/households/h1/invitations"))
            #expect(fail.shouldFail(method: .patch, path: "/api/v1/households/h1/companions/c1"))
            #expect(!fail.shouldFail(method: .post, path: "/api/v1/households/h1/companions"))
        }

        @Test func neverFailsAReadOrAnUnlistedWrite() {
            let fail = QAFailOnce(spec: "/companions")
            #expect(!fail.shouldFail(method: .get, path: "/api/v1/households/h1/companions"))
            #expect(!fail.shouldFail(method: .post, path: "/api/v1/households/h1/recipes"))
            #expect(fail.shouldFail(method: .post, path: "/api/v1/households/h1/companions"))
        }

        @Test func failsNothingWhenUnset() {
            #expect(!QAFailOnce(spec: nil).shouldFail(method: .post, path: "/api/v1/households"))
            #expect(!QAFailOnce(spec: "").shouldFail(method: .post, path: "/api/v1/households"))
        }

        @Test func failsWithAPlainServerError() {
            #expect(QAFailOnce.error.status == 500)
            #expect(QAFailOnce.error.code == "qa_failed_once")
        }
    #endif
}
