import Foundation
import zlib

/// Streaming SAX XMLTV parser supporting both plain `.xml` and gzip-compressed `.xml.gz` / `xmltv.php` payloads.
public enum XMLTVParser {
    private static let placeholderTitles: Set<String> = [
        "no information available",
        "no information",
        "no epg",
        "no data",
        "n/a",
        "-",
    ]

    /// Transparently decompresses gzipped XMLTV payloads (`0x1f 0x8b`) using system `zlib`.
    public static func decompressIfGzipped(_ data: Data) -> Data {
        guard data.count >= 2, data[data.startIndex] == 0x1F, data[data.index(after: data.startIndex)] == 0x8B else {
            return data
        }
        return gunzip(data) ?? data
    }

    private static func gunzip(_ data: Data) -> Data? {
        guard !data.isEmpty else { return Data() }
        var stream = z_stream()
        let initStatus = inflateInit2_(&stream, MAX_WBITS + 32, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else { return nil }
        defer { inflateEnd(&stream) }

        var output = Data()
        output.reserveCapacity(min(data.count * 4, 32 * 1024 * 1024))
        let chunkSize = 65_536
        var outBuffer = [UInt8](repeating: 0, count: chunkSize)

        let ok: Bool = data.withUnsafeBytes { rawPtr in
            guard let base = rawPtr.bindMemory(to: Bytef.self).baseAddress else { return false }
            stream.next_in = UnsafeMutablePointer(mutating: base)
            stream.avail_in = uInt(data.count)

            while true {
                let status: Int32 = outBuffer.withUnsafeMutableBytes { outRaw in
                    stream.next_out = outRaw.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    output.append(outBuffer, count: produced)
                }
                if status == Z_STREAM_END {
                    return true
                }
                if status != Z_OK {
                    return false
                }
            }
        }
        return ok ? output : nil
    }

    /// Parses XMLTV data and maps programs to matching `StalkerChannel.id` keys.
    /// Matches XMLTV `channel` attribute against `channel.epgChannelID`, `channel.id`, and normalized display name.
    public static func parse(
        data: Data,
        channels: [StalkerChannel],
        timeOffsetMinutes: Int = 0,
        windowStart: Date = Date().addingTimeInterval(-7 * 86_400),
        windowEnd: Date = Date().addingTimeInterval(48 * 3_600)
    ) -> [String: [StalkerEPGProgram]] {
        let xmlData = decompressIfGzipped(data)
        guard !xmlData.isEmpty else { return [:] }

        var idLookup: [String: [String]] = [:]
        var nameLookup: [String: [String]] = [:]
        var fallbackBaseNameLookup: [String: [String]] = [:]
        for ch in channels {
            if let epgID = ch.epgChannelID?.nilIfBlank {
                let key = epgID.lowercased()
                if !(idLookup[key]?.contains(ch.id) ?? false) {
                    idLookup[key, default: []].append(ch.id)
                }
            }
            let idKey = ch.id.lowercased()
            if !(idLookup[idKey]?.contains(ch.id) ?? false) {
                idLookup[idKey, default: []].append(ch.id)
            }

            let legacyNorm = normalizeChannelName(ch.name)
            if !legacyNorm.isEmpty, !(nameLookup[legacyNorm]?.contains(ch.id) ?? false) {
                nameLookup[legacyNorm, default: []].append(ch.id)
            }

            let identity = ChannelFamilyGrouper.canonicalIdentity(for: ch.name)
            if !identity.familyKey.isEmpty, !(nameLookup[identity.familyKey]?.contains(ch.id) ?? false) {
                nameLookup[identity.familyKey, default: []].append(ch.id)
            }
            if !identity.baseKeyWithoutLanguage.isEmpty,
               !(fallbackBaseNameLookup[identity.baseKeyWithoutLanguage]?.contains(ch.id) ?? false) {
                fallbackBaseNameLookup[identity.baseKeyWithoutLanguage, default: []].append(ch.id)
            }
        }

        let delegate = XMLTVSAXDelegate(
            idLookup: idLookup,
            nameLookup: nameLookup,
            fallbackBaseNameLookup: fallbackBaseNameLookup,
            timeOffsetSeconds: TimeInterval(timeOffsetMinutes * 60),
            windowStart: windowStart,
            windowEnd: windowEnd
        )
        let parser = XMLParser(data: xmlData)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = false
        _ = parser.parse()

        var sortedResult: [String: [StalkerEPGProgram]] = [:]
        sortedResult.reserveCapacity(delegate.programsByChannelID.count)
        for (chID, list) in delegate.programsByChannelID {
            sortedResult[chID] = list.sorted { $0.startTime < $1.startTime }
        }
        return sortedResult
    }

    public static func parseXMLTVDate(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 14 else { return nil }

        // Fast hand-parsed YYYYMMDDHHMMSS [±HHMM] avoiding DateFormatter overhead across 100k+ programmes.
        let bytes = Array(trimmed.utf8)
        func digits(_ start: Int, _ count: Int) -> Int? {
            guard start + count <= bytes.count else { return nil }
            var acc = 0
            for i in start..<(start + count) {
                let b = bytes[i]
                guard b >= 48 && b <= 57 else { return nil }
                acc = acc * 10 + Int(b - 48)
            }
            return acc
        }

        guard let year = digits(0, 4),
              let month = digits(4, 2),
              let day = digits(6, 2),
              let hour = digits(8, 2),
              let minute = digits(10, 2),
              let second = digits(12, 2) else {
            return nil
        }

        var tzOffsetSeconds = 0
        if let signIdx = bytes.dropFirst(14).firstIndex(where: { $0 == 43 || $0 == 45 }) {
            let sign = bytes[signIdx] == 45 ? -1 : 1
            if let tzH = digits(signIdx + 1, 2), let tzM = digits(signIdx + 3, 2) {
                tzOffsetSeconds = sign * (tzH * 3600 + tzM * 60)
            }
        }

        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.timeZone = TimeZone(secondsFromGMT: tzOffsetSeconds)
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = second
        return comps.date
    }

    fileprivate static func normalizeChannelName(_ raw: String) -> String {
        raw.lowercased()
            .replacingOccurrences(of: " hd", with: "")
            .replacingOccurrences(of: " fhd", with: "")
            .replacingOccurrences(of: " 4k", with: "")
            .replacingOccurrences(of: " uhd", with: "")
            .filter { $0.isLetter || $0.isNumber }
    }

    private final class XMLTVSAXDelegate: NSObject, XMLParserDelegate {
        let idLookup: [String: [String]]
        let nameLookup: [String: [String]]
        let fallbackBaseNameLookup: [String: [String]]
        let timeOffsetSeconds: TimeInterval
        let windowStart: Date
        let windowEnd: Date

        // Maps XMLTV `<channel id>` -> matched local `StalkerChannel.id` list.
        var xmlIDToLocalChannelIDs: [String: [String]] = [:]
        var programsByChannelID: [String: [StalkerEPGProgram]] = [:]

        private var currentChannelXMLID: String?
        private var currentElement: String = ""
        private var currentText: String = ""

        private var progChannelXMLID: String?
        private var progStart: Date?
        private var progStop: Date?
        private var progTitle: String = ""
        private var progDesc: String = ""
        private var progCategory: String = ""

        init(
            idLookup: [String: [String]],
            nameLookup: [String: [String]],
            fallbackBaseNameLookup: [String: [String]],
            timeOffsetSeconds: TimeInterval,
            windowStart: Date,
            windowEnd: Date
        ) {
            self.idLookup = idLookup
            self.nameLookup = nameLookup
            self.fallbackBaseNameLookup = fallbackBaseNameLookup
            self.timeOffsetSeconds = timeOffsetSeconds
            self.windowStart = windowStart
            self.windowEnd = windowEnd
        }

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String]
        ) {
            currentElement = elementName
            currentText = ""

            if elementName == "channel" {
                let xmlID = attributeDict["id"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                currentChannelXMLID = xmlID.isEmpty ? nil : xmlID
                if let xmlID = currentChannelXMLID, let matched = idLookup[xmlID.lowercased()] {
                    xmlIDToLocalChannelIDs[xmlID.lowercased()] = matched
                }
            } else if elementName == "programme" {
                let chKey = attributeDict["channel"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
                if !chKey.isEmpty,
                   (xmlIDToLocalChannelIDs[chKey] != nil || idLookup[chKey] != nil),
                   let rawStart = attributeDict["start"],
                   let start = XMLTVParser.parseXMLTVDate(rawStart) {
                    let shiftedStart = start.addingTimeInterval(timeOffsetSeconds)
                    let shiftedStop: Date
                    if let rawStop = attributeDict["stop"], let stop = XMLTVParser.parseXMLTVDate(rawStop) {
                        shiftedStop = stop.addingTimeInterval(timeOffsetSeconds)
                    } else {
                        shiftedStop = shiftedStart.addingTimeInterval(1800)
                    }

                    if shiftedStop >= windowStart && shiftedStart <= windowEnd {
                        progChannelXMLID = chKey
                        progStart = shiftedStart
                        progStop = shiftedStop
                        progTitle = ""
                        progDesc = ""
                        progCategory = ""
                    } else {
                        progChannelXMLID = nil
                    }
                } else {
                    progChannelXMLID = nil
                }
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if currentElement == "title" || currentElement == "desc" || currentElement == "category" || currentElement == "display-name" {
                currentText.append(string)
            }
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            if elementName == "display-name", let xmlID = currentChannelXMLID, !trimmed.isEmpty {
                let xmlKey = xmlID.lowercased()
                if xmlIDToLocalChannelIDs[xmlKey] == nil {
                    let identity = ChannelFamilyGrouper.canonicalIdentity(for: trimmed)
                    let legacyNorm = XMLTVParser.normalizeChannelName(trimmed)
                    if let matched = nameLookup[identity.familyKey]
                        ?? nameLookup[legacyNorm]
                        ?? fallbackBaseNameLookup[identity.baseKeyWithoutLanguage] {
                        xmlIDToLocalChannelIDs[xmlKey] = matched
                    }
                }
            } else if elementName == "channel" {
                currentChannelXMLID = nil
            } else if progChannelXMLID != nil {
                switch elementName {
                case "title":
                    if progTitle.isEmpty { progTitle = trimmed }
                case "desc":
                    if progDesc.isEmpty { progDesc = trimmed }
                case "category":
                    if progCategory.isEmpty { progCategory = trimmed }
                case "programme":
                    if let chKey = progChannelXMLID,
                       let start = progStart,
                       let stop = progStop,
                       !progTitle.isEmpty,
                       !XMLTVParser.placeholderTitles.contains(progTitle.lowercased()) {
                        let targets = xmlIDToLocalChannelIDs[chKey] ?? idLookup[chKey] ?? []
                        for localID in targets {
                            let prog = StalkerEPGProgram(
                                id: "xmltv:\(localID):\(Int(start.timeIntervalSince1970))",
                                channelID: localID,
                                title: progTitle,
                                description: progDesc,
                                category: progCategory,
                                startTime: start,
                                endTime: stop,
                                markArchive: nil
                            )
                            programsByChannelID[localID, default: []].append(prog)
                        }
                    }
                    progChannelXMLID = nil
                    progStart = nil
                    progStop = nil
                default:
                    break
                }
            }
            currentElement = ""
            currentText = ""
        }
    }
}
