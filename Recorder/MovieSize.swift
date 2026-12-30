// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

// An optional estimate for quality-based MP4. Up to three short intervals of
// the kept picture and sound go to a pipe. Never write a sample to disk.
struct MovieSize {
    struct Sample {
        let part: SegmentInfo
        let range: Range<Int>
    }

    static func samples(in map: ReviewMap, parts: [SegmentInfo]) -> [Sample] {
        let count = min(3,max(1,map.duration/4_000))
        return (0..<count).compactMap { i in
            let target = (2*i+1)*map.duration/(2*count)
            guard let source = map.sourceMS(at:target),
                  let span = map.spans.first(where:{ $0.source.contains(source) }),
                  let part = parts.first(where:{ $0.verified && $0.videoFrames > 0 && $0.soundFrames > 0 &&
                      $0.startMS <= source && $0.endMS > source }) else { return nil }
            let available = span.source.clamped(to:part.startMS..<part.endMS)
            let duration = min(3_000,available.count)
            guard duration >= 400 else { return nil }
            let start = min(available.upperBound-duration,max(available.lowerBound,source-duration/2))
            return Sample(part:part,range:start..<(start+duration))
        }
    }

    static func estimate(_ request: MovieSelection, session: ArchiveSession,
                         options: ReviewOptions, job: ReviewJob) throws -> Int64 {
        try job.check()
        let failure = "Couldn’t estimate this footage."
        guard session.finished, session.id == request.id, session.mediaKey == request.key,
              session.media.playbackLimit == nil else { throw ArchiveError(failure) }
        let map = try ReviewMap(request.cuts,duration:session.lengthMS,range:request.range)
        let tools = try MediaTools.locate()
        var bytes = 0, sampled = 0
        for sample in samples(in:map,parts:session.segments) {
            try job.check()
            let file = SegmentPaths(request.folder,sample.part).master
            guard RecordingFolder.regular(file) else { throw ArchiveError(failure) }
            let input = try MasterInput(file,part:sample.part,check:job.check)
            let offset = sample.range.lowerBound-sample.part.startMS
            let args = MediaTools.base + ["-protocol_whitelist","fd","-ss","\(offset)ms","-f","matroska","-i","fd:",
                                          "-t","\(sample.range.count)ms"] + options.mp4Encoding +
                       ["-movflags","frag_keyframe+empty_moov","-f","mp4","pipe:1"]
            try job.stream(tools.ffmpeg,args,source:input.source,failure:failure) { pipe in
                while let data = try pipe.read(upToCount:64*1024), !data.isEmpty {
                    try job.check()
                    bytes += data.count
                }
            }
            try input.confirm()
            sampled += sample.range.count
        }
        guard bytes > 0, sampled > 0,
              let projected = Int64(exactly:(Double(bytes)*Double(map.duration)/Double(sampled)).rounded()) else {
            throw ArchiveError(failure)
        }
        return projected
    }
}
