//
//  BinSortOrder.swift
//  WXYCDJ
//
//  The DJ-selectable orders for the Bin list (artist, album, genre, shelf)
//  and the pure sort + section grouping behind them. BinViewModel applies the
//  order; BinView persists the choice and renders genre and shelf order as
//  sections.
//
//  Created by Kate Bailey on 12/16/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import Foundation
import WXYCAPI

enum BinSortOrder: String, CaseIterable, Identifiable, Sendable {
    /// The artist's filing name ("Molina, Juana"), then album title — shelf
    /// order, and what the bin always sorted by before this was selectable.
    case artist
    /// Album title, then artist filing name.
    case album
    /// Genre, then artist filing name, then album title. Releases with no
    /// genre go last.
    case genre
    /// The order releases sit on the station's shelves: 32 genre-and-medium
    /// sections, then artist and album. See ``ShelfOrder``.
    case shelf

    static let `default`: BinSortOrder = .artist

    /// Section header for releases whose genre is missing or blank.
    static let noGenreTitle = "No Genre"

    var id: Self { self }

    var title: String {
        switch self {
        case .artist: "Artist"
        case .album: "Album"
        case .genre: "Genre"
        case .shelf: "Shelf Order"
        }
    }

    /// SF Symbol shown beside the title in the sort menu.
    var systemImage: String {
        switch self {
        case .artist: "person"
        case .album: "opticaldisc"
        case .genre: "tag"
        case .shelf: "books.vertical"
        }
    }

    /// Sorts `entries` into this order. Every order ends on `albumId`, so rows
    /// equal on every display key still land in a fixed order: `GET /djs/bin`
    /// has no ORDER BY, and without a total order the list could reshuffle
    /// between refreshes.
    func sort(_ entries: [BinEntry]) -> [BinEntry] {
        entries.sorted { lhs, rhs in
            for key in keys {
                let result = key(lhs, rhs)
                if result != .orderedSame { return result == .orderedAscending }
            }
            return lhs.albumId < rhs.albumId
        }
    }

    /// Groups entries already sorted in this order into consecutive runs that
    /// share a section header: one per genre (releases with no genre form a
    /// trailing ``noGenreTitle`` section), or one per shelf section. `nil` for
    /// the orders the list shows without headers.
    func sections(_ sorted: [BinEntry]) -> [Section]? {
        let title: (BinEntry) -> String
        switch self {
        case .artist, .album:
            return nil
        case .genre:
            title = { Self.genre(of: $0) ?? Self.noGenreTitle }
        case .shelf:
            title = { ShelfOrder.sectionTitle(ShelfOrder.placement(of: $0).section) }
        }
        var sections: [Section] = []
        for entry in sorted {
            let entryTitle = title(entry)
            if sections.last?.title == entryTitle {
                sections[sections.count - 1].entries.append(entry)
            } else {
                sections.append(Section(title: entryTitle, entries: [entry]))
            }
        }
        return sections
    }

    struct Section: Identifiable, Equatable {
        let title: String
        var entries: [BinEntry]
        var id: String { title }
    }

    // MARK: - Comparison keys

    private typealias Key = (BinEntry, BinEntry) -> ComparisonResult

    private var keys: [Key] {
        switch self {
        case .artist: [Self.byArtist, Self.byAlbum]
        case .album: [Self.byAlbum, Self.byArtist]
        case .genre: [Self.byGenre, Self.byArtist, Self.byAlbum]
        case .shelf: [ShelfOrder.compare]
        }
    }

    private static func byArtist(_ lhs: BinEntry, _ rhs: BinEntry) -> ComparisonResult {
        lhs.sortName.localizedStandardCompare(rhs.sortName)
    }

    private static func byAlbum(_ lhs: BinEntry, _ rhs: BinEntry) -> ComparisonResult {
        lhs.albumTitle.localizedStandardCompare(rhs.albumTitle)
    }

    /// A missing genre sorts after every present one rather than first, which
    /// is where an empty string would otherwise put it.
    private static func byGenre(_ lhs: BinEntry, _ rhs: BinEntry) -> ComparisonResult {
        switch (genre(of: lhs), genre(of: rhs)) {
        case let (l?, r?): l.localizedStandardCompare(r)
        case (.some, nil): .orderedAscending
        case (nil, .some): .orderedDescending
        case (nil, nil): .orderedSame
        }
    }

    /// The entry's genre, or `nil` when it is missing or only whitespace.
    private static func genre(of entry: BinEntry) -> String? {
        guard let trimmed = entry.genreName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }
}
