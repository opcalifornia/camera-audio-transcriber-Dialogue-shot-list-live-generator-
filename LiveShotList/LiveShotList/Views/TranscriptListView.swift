import SwiftUI

/// Scrolling transcript, auto-scrolled to newest. Uses `List` (not a plain
/// `VStack` inside a `ScrollView`) deliberately — `List` recycles offscreen
/// rows instead of keeping every row's view alive simultaneously, which is
/// what keeps this from degrading over a 3-hour session that can accumulate
/// thousands of finalized segments.
struct TranscriptListView: View {
    let segments: [TranscriptSegment]
    let interimText: String

    private static let interimRowID = "interim-row"

    var body: some View {
        ScrollViewReader { proxy in
            List {
                ForEach(segments) { segment in
                    TranscriptRow(segment: segment)
                        .id(segment.id.uuidString)
                }
                if !interimText.isEmpty {
                    InterimRow(text: interimText)
                        .id(Self.interimRowID)
                }
            }
            .listStyle(.plain)
            .environment(\.defaultMinListRowHeight, 0)
            .onChange(of: segments.count) { _, _ in scrollToBottom(proxy) }
            .onChange(of: interimText) { _, _ in scrollToBottom(proxy) }
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        let target = interimText.isEmpty ? segments.last?.id.uuidString : Self.interimRowID
        guard let target else { return }
        withAnimation(.easeOut(duration: 0.2)) {
            proxy.scrollTo(target, anchor: .bottom)
        }
    }
}

private struct TranscriptRow: View {
    let segment: TranscriptSegment

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(segment.startOffset.asClockString)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .leading)
            Text(segment.text)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 3)
        .listRowSeparator(.hidden)
    }
}

private struct InterimRow: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text("now")
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .leading)
            Text(text)
                .font(.body.italic())
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 3)
        .listRowSeparator(.hidden)
    }
}
