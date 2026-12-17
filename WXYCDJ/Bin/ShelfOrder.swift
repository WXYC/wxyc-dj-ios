//
//  ShelfOrder.swift
//  WXYCDJ
//
//  The physical shelf layout behind the Bin's "Shelf Order" sort: reads each
//  release's medium, genre and V/A status, places it in one of 32 shelf
//  sections, and compares two releases the way they sit on the shelves.
//
//  Created by Kate Bailey on 12/16/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import Foundation
import WXYCAPI

enum ShelfOrder {
    enum Medium: Sendable, Equatable {
        case vinyl, cd, other

        var title: String {
            switch self {
            case .vinyl: "vinyl"
            case .cd: "CD"
            case .other: "Other"
            }
        }
    }

    /// The library's genres, spelled as the database names them.
    enum Genre: String, CaseIterable, Sendable {
        case africa = "Africa"
        case asia = "Asia"
        case blues = "Blues"
        case classical = "Classical"
        case comedy = "Comedy"
        case hiphop = "Hiphop"
        case jazz = "Jazz"
        case latin = "Latin"
        case ocs = "OCS"
        case reggae = "Reggae"
        case rock = "Rock"
        case soundtracks = "Soundtracks"
        case spoken = "Spoken"
        case xmas = "Xmas"
        case electronic = "Electronic"
    }

    /// Where a release sits: its shelf section (1–32) and whether it is a
    /// compilation, which orders after named artists within a section.
    struct Placement: Sendable, Equatable {
        let section: Int
        let isVariousArtists: Bool
    }

    /// The section every release that matches no shelf lands in.
    static let everythingElseSection = 32

    // MARK: - Reading a release

    /// `vinyl` anywhere in the format wins, then `cd` (which covers `cdr`).
    static func medium(ofFormat format: String?) -> Medium {
        let lowered = (format ?? "").lowercased()
        if lowered.contains("vinyl") { return .vinyl }
        if lowered.contains("cd") { return .cd }
        return .other
    }

    /// Matches ignoring case and anything that isn't a letter or digit, so
    /// `Hip-Hop` reads as `Hiphop`. `nil` for a genre with no shelf.
    static func genre(named name: String?) -> Genre? {
        guard let name else { return nil }
        let key = alphanumericKey(name)
        guard !key.isEmpty else { return nil }
        return Genre.allCases.first { alphanumericKey($0.rawValue) == key }
    }

    /// A compilation is decided by the call letters, never the artist name:
    /// some compilation buckets are named like `Soundtracks - M`. Both `V/A`
    /// and the legacy `Z-<letter>` form count, ignoring case and whitespace.
    static func isVariousArtists(codeLetters: String?) -> Bool {
        guard let codeLetters else { return false }
        let compact = codeLetters.filter { !$0.isWhitespace }.uppercased()
        if compact == "V/A" { return true }
        return compact.count == 3
            && compact.hasPrefix("Z-")
            && compact.last?.isLetter == true
    }

    static func placement(of entry: BinEntry) -> Placement {
        let isVA = isVariousArtists(codeLetters: entry.codeLetters)
        let medium = medium(ofFormat: entry.formatName)
        let section = genre(named: entry.genreName).flatMap { genre in
            shelves.firstIndex { shelf in
                shelf.genre == genre && shelf.medium == medium && shelf.accepts(isVariousArtists: isVA)
            }
        }
        return Placement(
            section: section.map { $0 + 1 } ?? everythingElseSection,
            isVariousArtists: isVA
        )
    }

    /// Header text for a section number, e.g. "Rock vinyl · V/A".
    static func sectionTitle(_ section: Int) -> String {
        guard shelves.indices.contains(section - 1) else { return "Everything Else" }
        let shelf = shelves[section - 1]
        let base = "\(shelf.genre.rawValue) \(shelf.medium.title)"
        return shelf.artists == .variousOnly ? "\(base) · V/A" : base
    }

    // MARK: - Comparing

    /// The shelf sort keys, in order: section; within "everything else" only,
    /// genre then format as stored; named artists before V/A; full artist
    /// name; album title. Text comparisons ignore case and accents.
    static func compare(_ lhs: BinEntry, _ rhs: BinEntry) -> ComparisonResult {
        let left = placement(of: lhs)
        let right = placement(of: rhs)
        if left.section != right.section {
            return left.section < right.section ? .orderedAscending : .orderedDescending
        }
        if left.section == everythingElseSection {
            let byGenre = compareMissingLast(lhs.genreName, rhs.genreName)
            if byGenre != .orderedSame { return byGenre }
            let byFormat = compareMissingLast(lhs.formatName, rhs.formatName)
            if byFormat != .orderedSame { return byFormat }
        }
        if left.isVariousArtists != right.isVariousArtists {
            return left.isVariousArtists ? .orderedDescending : .orderedAscending
        }
        let byArtist = compareText(lhs.artistName, rhs.artistName)
        if byArtist != .orderedSame { return byArtist }
        return compareText(lhs.albumTitle, rhs.albumTitle)
    }

    // MARK: - Private

    private enum ArtistFilter {
        case any, namedOnly, variousOnly
    }

    private struct Shelf {
        let genre: Genre
        let medium: Medium
        let artists: ArtistFilter

        init(_ genre: Genre, _ medium: Medium, _ artists: ArtistFilter = .any) {
            self.genre = genre
            self.medium = medium
            self.artists = artists
        }

        func accepts(isVariousArtists: Bool) -> Bool {
            switch artists {
            case .any: true
            case .namedOnly: !isVariousArtists
            case .variousOnly: isVariousArtists
            }
        }
    }

    /// Sections 1–31 in shelf order; section N is `shelves[N - 1]`. Only Rock
    /// splits named artists from V/A.
    private static let shelves: [Shelf] = [
        Shelf(.rock, .vinyl, .namedOnly),
        Shelf(.rock, .vinyl, .variousOnly),
        Shelf(.reggae, .vinyl),
        Shelf(.blues, .vinyl),
        Shelf(.ocs, .vinyl),
        Shelf(.latin, .vinyl),
        Shelf(.africa, .vinyl),
        Shelf(.asia, .vinyl),
        Shelf(.reggae, .cd),
        Shelf(.rock, .cd, .variousOnly),
        Shelf(.rock, .cd, .namedOnly),
        Shelf(.classical, .vinyl),
        Shelf(.jazz, .vinyl),
        Shelf(.xmas, .vinyl),
        Shelf(.comedy, .vinyl),
        Shelf(.blues, .cd),
        Shelf(.soundtracks, .cd),
        Shelf(.electronic, .vinyl),
        Shelf(.hiphop, .vinyl),
        Shelf(.spoken, .vinyl),
        Shelf(.soundtracks, .vinyl),
        Shelf(.classical, .cd),
        Shelf(.jazz, .cd),
        Shelf(.xmas, .cd),
        Shelf(.electronic, .cd),
        Shelf(.ocs, .cd),
        Shelf(.spoken, .cd),
        Shelf(.hiphop, .cd),
        Shelf(.asia, .cd),
        Shelf(.africa, .cd),
        Shelf(.latin, .cd),
    ]

    private static func alphanumericKey(_ text: String) -> String {
        String(text.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    private static func compareText(_ lhs: String, _ rhs: String) -> ComparisonResult {
        lhs.compare(rhs, options: [.caseInsensitive, .diacriticInsensitive], range: nil, locale: .current)
    }

    /// Alphabetical, with a missing or blank value after every present one.
    private static func compareMissingLast(_ lhs: String?, _ rhs: String?) -> ComparisonResult {
        let left = lhs.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        let right = rhs.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        switch (left, right) {
        case let (l?, r?): return compareText(l, r)
        case (.some, nil): return .orderedAscending
        case (nil, .some): return .orderedDescending
        case (nil, nil): return .orderedSame
        }
    }
}
