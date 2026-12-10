import SwiftUI

/// Referrals across every household, for the people who run DinnerOS.
struct ReferralsReportView: View {
    let summary: PlusReferralSummary

    var body: some View {
        List {
            Section {
                LabeledContent("Codes Used", value: summary.codesUsed.formatted())
                LabeledContent("Joined in the Last 7 Days", value: summary.joinedThisWeek.formatted())
                LabeledContent("Joined in All", value: summary.joinedAllTime.formatted())
                if let pending = summary.pending, let qualified = summary.qualified, let expired = summary.expired {
                    LabeledContent("Pending", value: pending.formatted())
                    LabeledContent("Qualified", value: qualified.formatted())
                    LabeledContent("Expired", value: expired.formatted())
                }
            } footer: {
                DSSectionFooter {
                    Text(summary.footerText ?? "Codes used counts households whose code someone used.")
                }
            }
            Section {
                if summary.topReferrers.isEmpty {
                    Text("No one has used a code yet.")
                        .foregroundStyle(DS.Colors.secondaryText)
                } else {
                    ForEach(Array(summary.topReferrers.enumerated()), id: \.offset) { _, referrer in
                        LabeledContent(referrer.name, value: referrer.count.formatted())
                    }
                }
            } header: {
                DSSectionHeader {
                    Text("Most Shared")
                }
            }
        }
        .navigationTitle("Referrals")
        .navigationBarTitleDisplayMode(.inline)
    }
}
