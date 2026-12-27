// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import AppKit

// Source evidence is independent from the integrity of the saved files.
// Prefer a known bad picture to a transport estimate, even when a group
// of earlier one-second measurements overlaps that same picture.
struct ReviewCue {
    let atMS: Int
    let message: String
    var leadIn: Int { max(0,atMS-2000) }
    init?(_ source: ArchiveSession) {
        guard source.finished, source.failure == nil, source.captureLog?.issue == nil,
              source.evidence?.warning == nil, source.segments.allSatisfy({ $0.error == nil }) else { return nil }
        let flags = source.events.filter { !$0.isRecoveryNote } + source.segments.flatMap(\.events)
        let incomplete = source.segments.reduce(0) { $0 + $1.damaged }
        if incomplete > 0, let first = source.segments.first(where:{ $0.damaged > 0 }) {
            atMS = first.events.first { !$0.uncertain && $0.reason == "Incomplete frame" }?.atMS ?? first.startMS
            message = incomplete == 1 ? "One incomplete picture" : "\(incomplete) incomplete pictures"
        } else if let event = flags.min(by:{ $0.atMS < $1.atMS }) {
            atMS = event.atMS
            message = event.reason
        } else { return nil }
    }
}

extension ArchiveMark {
    var ribbonID: String { "live-" + id.uuidString }
}

struct RibbonNote: Identifiable, Equatable {
    enum Kind { case flagged, moment, peak, join }
    var id: String
    var time: Int
    var through: Int?
    var name: String
    var kind: Kind
    var savedID: UUID?
    var detail: String?
    var symbol: String {
        switch kind {
        case .moment: return "star.fill"
        case .flagged: return "exclamationmark.triangle"
        case .peak: return "waveform"
        case .join: return "arrow.triangle.merge"
        }
    }
    var interval: String {
        if let through, through > time { return Paper.time(time)+" – "+Paper.time(through) }
        return Paper.time(time)
    }
    var spoken: String {
        let type = kind == .moment ? "Moment" : kind == .peak ? "Audio peak" : kind == .join ? "Recording join" : "Signal check"
        let end = through.flatMap { $0 > time ? " through " + Spoken.time($0,precise:true) : nil } ?? ""
        return type + ", " + name + ", " + Spoken.time(time,precise:true) + end
    }

    // Keep source order within a millisecond. A simultaneous bookmark, a
    // dropout and an audio peak are three destinations, never a single pin.
    static func ordered(_ items: [Self]) -> [Self] {
        items.enumerated().sorted { a,b in
            a.element.time == b.element.time ? a.offset < b.offset : a.element.time < b.element.time
        }.map(\.element)
    }

    // When no point is selected, include the current millisecond. A jump
    // selects a particular note by identity, not just by time.
    static func target(_ notes: [Self], at ms: Int, id: String?, next: Bool) -> Int? {
        let selection = id.flatMap { id in notes.firstIndex { $0.id == id } }
        let pair = neighbors(notes,at:ms,selected:selection)
        return next ? pair.next : pair.previous
    }

    // RibbonNote.list orders by time with a stable order for simultaneous
    // marks. Resolve both directions together, including all ties at ms.
    static func neighbors(_ notes: [Self], at ms: Int, selected: Int?) -> (previous: Int?,next: Int?) {
        if let i = selected, notes.indices.contains(i) {
            return (i > 0 ? i-1 : nil,i+1 < notes.count ? i+1 : nil)
        }
        var lower = 0, upper = notes.count
        while lower < upper {
            let mid = lower+(upper-lower)/2
            if notes[mid].time < ms { lower = mid+1 } else { upper = mid }
        }
        let first = lower
        if first < notes.count, notes[first].time == ms {
            upper = notes.count
            while lower < upper {
                let mid = lower+(upper-lower)/2
                if notes[mid].time <= ms { lower = mid+1 } else { upper = mid }
            }
        }
        return (lower > 0 ? lower-1 : nil,first < notes.count ? first : nil)
    }

    static func summary(_ notes: [Self]) -> String {
        let moments = notes.lazy.filter { $0.kind == .moment }.count
        let peaks = notes.lazy.filter { $0.kind == .peak }.count
        let joins = notes.lazy.filter { $0.kind == .join }.count
        let flags = notes.count-moments-peaks-joins
        var parts = [String]()
        if moments > 0 { parts.append(Spoken.count(moments,"moment")) }
        if flags > 0 { parts.append(Spoken.count(flags,"signal check")) }
        if peaks > 0 { parts.append(Spoken.count(peaks,"audio peak")) }
        if joins > 0 { parts.append(Spoken.count(joins,"recording join")) }
        return parts.isEmpty ? "No moments or checks" : parts.joined(separator:", ")
    }

    static func list(_ clip: TakeLink, _ source: ArchiveSession?) -> [Self] {
        var items = clip.moments.map { mark in
            var note = mark.uncertain ? "Frame uncertain or missing" : ""
            if let p = mark.part, let f = mark.frame {
                note = "Part \(p) · frame \(f)" + (mark.uncertain ? " · check picture" : "")
            }
            return Self(id:mark.id.uuidString,time:mark.atMS,name:mark.name,kind:.moment,savedID:mark.id,detail:note)
        }
        guard let source else { return ordered(items) }
        for (i,ms) in (source.manualJoinsMS ?? []).enumerated() {
            items.append(Self(id:"join-\(i)",time:ms,name:"Resumed after pause",kind:.join,
                              detail:"The recording resumes here. The movie skips the time spent paused."))
        }
        for mark in source.moments {
            let frame = mark.part.flatMap { p in mark.frame.map { f in "Part \(p) · frame \(f)" } }
            let hint = (mark.estimated ? "Preview time estimated" : "Marked live") + (mark.uncertain == true ? " · stale or interrupted" : "")
            items.append(Self(id:mark.ribbonID,time:mark.atMS,name:mark.name,kind:.moment,
                              detail:frame.map { $0 + " · " + hint } ?? hint))
        }
        for (i,event) in (source.events + source.segments.flatMap(\.events)).enumerated() {
            if event.isRecoveryNote { continue }
            items.append(Self(id:"event-\(i)",time:event.atMS,through:event.throughMS,
                name:event.reason,kind:.flagged,detail:event.track + (event.uncertain ? " · timing estimate" : "")))
        }
        for s in source.segments {
            guard let limits = s.audioLimits else { continue }
            for (name,channel) in [("White",limits.left),("Red",limits.right)] {
                if let first = channel.firstMS {
                    items.append(Self(id:"peak-\(name)-\(s.id)",time:first,
                        name:"\(name) audio reached full scale",kind:.peak,
                        detail:"Part \(s.id) · \(channel.hits) samples in \(channel.blocks) blocks. Check by ear."))
                }
            }
        }
        return ordered(items)
    }
}

struct PreservationStamp: View {
    let source: ArchiveSession
    var body: some View {
        if let date = source.closed, source.finished {
            VStack(spacing:2) {
                HStack(spacing:6) {
                    Image(systemName:"checkmark.seal")
                    Text("PRESERVED").tracking(1.45).font(.system(size:12,weight:.heavy,design:.rounded))
                }
                Divider().overlay(Sleeve.teal)
                Text(date.formatted(date:.abbreviated,time:.omitted).uppercased())
                    .font(.system(size:11,weight:.bold,design:.monospaced))
            }.frame(width:123).padding(.vertical,5).padding(.horizontal,6).foregroundStyle(Sleeve.teal)
                .overlay(RoundedRectangle(cornerRadius:5).stroke(Sleeve.teal,lineWidth:1.6))
                .overlay(RoundedRectangle(cornerRadius:4).inset(by:3).stroke(Sleeve.teal.opacity(0.7),lineWidth:0.6))
                .rotationEffect(.degrees(-2))
                .reading("Files verified",date.formatted(date:.long,time:.omitted))
                .help("Tape Shelf checked these files against the incoming samples. Play the recording to check the picture and sound.")
        }
    }
}

struct NoteStepper: View {
    let notes: [RibbonNote]
    let position: PlaybackPosition
    @ObservedObject var selection: NoteSelection
    var action: (Bool) -> Void
    let reveal: (String) -> Void
    @Environment(\.readingStyle) private var style
    var body: some View {
        let index = selection.id.flatMap { selected in notes.firstIndex { $0.id == selected } }
        VStack(alignment:.leading,spacing:7) {
            let summary = RibbonNote.summary(notes)
            ViewThatFits(in:.horizontal) {
                Text(summary).fixedSize()
                Text("Moments & checks (\(notes.count))")
            }.font(style.label.weight(.semibold)).foregroundStyle(Enamel.muted)
                .accessibilityLabel(summary).help(summary)
            AtPlayhead(position:position) { ms in
                let pair = RibbonNote.neighbors(notes,at:ms,selected:index)
                NoteButtons(previous:pair.previous.map { notes[$0] },following:pair.next.map { notes[$0] },
                            selection:index,count:notes.count,source:ObjectIdentifier(position),action:action)
                    .equatable()
            }
        }
        // A lazy row may be built during scrollTo. Wait until the selection
        // has changed so the new row reads the current value on first draw.
        .onChange(of:selection.id) { _,id in
            if let id { reveal(id) }
        }
    }
}

private struct NoteButtons: View, Equatable {
    let previous, following: RibbonNote?
    let selection: Int?
    let count: Int
    let source: ObjectIdentifier
    let action: (Bool) -> Void
    @Environment(\.readingStyle) private var style
    nonisolated static func == (a: Self,b: Self) -> Bool {
        a.previous == b.previous && a.following == b.following &&
        a.selection == b.selection && a.count == b.count && a.source == b.source
    }
    private func key(next: Bool) -> some View {
        let target = next ? following : previous
        let label = next ? "Next moment or check" : "Previous moment or check"
        let hint = target?.spoken ?? (next ? "End of list" : "Start of list")
        return Button {
            // AppKit may retain the shortcut's original action across updates.
            // Resolve the destination from the live player at invocation.
            action(next)
        } label: {
            HStack(spacing:4) {
                if !next { Image(systemName:"chevron.left").font(.caption) }
                Text(next ? "Next" : "Previous")
                if next { Image(systemName:"chevron.right").font(.caption) }
            }
        }
        .buttonStyle(PaperKey(compact:true))
        .keyboardShortcut(next ? .rightArrow : .leftArrow,modifiers:[.option,.command])
        .accessibilityLabel(label).accessibilityHint(hint)
        .help(label + (next ? "  ⌥⌘→\n" : "  ⌥⌘←\n") + hint)
        .disabled(target == nil)
    }

    var body: some View {
        HStack(spacing:6) {
            key(next:false)
            Spacer(minLength:0)
            if let i = selection {
                ViewThatFits(in:.horizontal) {
                    Text("\(i+1) / \(count)").fixedSize()
                    Text("\(i+1)").fixedSize()
                }.font(style.code).lineLimit(1)
                    .accessibilityLabel("Selected item \(i+1) of \(count)")
            }
            Spacer(minLength:0)
            key(next:true)
        }
    }
}
