//
//  BinSortOrderTests.swift
//  WXYCDJTests
//
//  Pins the three Bin sort orders (artist, album, genre), their tie-breaks,
//  the genre grouping the list renders as sections, and that BinViewModel
//  re-sorts in place when the DJ picks a different order.
//
//  Created by Kate Bailey on 12/16/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import Foundation
import Testing
@testable import WXYCAPI
@testable import WXYCDJ

@Suite("BinSortOrder")
struct BinSortOrderTests {
    /// Three releases whose artist, album and genre orders all disagree, so
    /// each sort order produces a distinct sequence.
    static let molina = BinEntry(
        albumId: 100, albumTitle: "DOGA", artistName: "Juana Molina",
        alphabeticalName: "Molina, Juana", genreName: "Rock"
    )
    static let pratt = BinEntry(
        albumId: 200, albumTitle: "On Your Own Love Again", artistName: "Jessica Pratt",
        alphabeticalName: "Pratt, Jessica", genreName: "Folk"
    )
    static let chuquimamani = BinEntry(
        albumId: 300, albumTitle: "Edits", artistName: "Chuquimamani-Condori",
        alphabeticalName: "Chuquimamani-Condori", genreName: "Electronic"
    )
    static let all = [pratt, molina, chuquimamani]

    @Test func artistSortsByFilingName() {
        let sorted = BinSortOrder.artist.sort(Self.all)
        #expect(sorted.map(\.albumId) == [300, 100, 200])  // Chuquimamani, Molina, Pratt
    }

    @Test func albumSortsByAlbumTitle() {
        let sorted = BinSortOrder.album.sort(Self.all)
        #expect(sorted.map(\.albumId) == [100, 300, 200])  // DOGA, Edits, On Your Own…
    }

    @Test func genreSortsByGenreName() {
        let sorted = BinSortOrder.genre.sort(Self.all)
        #expect(sorted.map(\.albumId) == [300, 200, 100])  // Electronic, Folk, Rock
    }

    @Test func artistFallsBackToDisplayNameWithoutFilingName() {
        let noFilingName = BinEntry(albumId: 400, albumTitle: "Edits", artistName: "Aaa")
        let sorted = BinSortOrder.artist.sort([Self.molina, noFilingName])
        #expect(sorted.map(\.albumId) == [400, 100])
    }

    @Test func artistTieBreaksOnAlbumTitle() {
        let second = BinEntry(
            albumId: 101, albumTitle: "Halo", artistName: "Juana Molina",
            alphabeticalName: "Molina, Juana", genreName: "Rock"
        )
        let sorted = BinSortOrder.artist.sort([second, Self.molina])
        #expect(sorted.map(\.albumId) == [100, 101])  // DOGA before Halo
    }

    @Test func albumTieBreaksOnArtist() {
        let otherEdits = BinEntry(
            albumId: 301, albumTitle: "Edits", artistName: "Zzz", alphabeticalName: "Zzz"
        )
        let sorted = BinSortOrder.album.sort([otherEdits, Self.chuquimamani])
        #expect(sorted.map(\.albumId) == [300, 301])
    }

    @Test func genreTieBreaksOnArtistThenAlbum() {
        let rockA = BinEntry(
            albumId: 500, albumTitle: "Zeta", artistName: "Aaa", alphabeticalName: "Aaa",
            genreName: "Rock"
        )
        let rockB = BinEntry(
            albumId: 501, albumTitle: "Alpha", artistName: "Aaa", alphabeticalName: "Aaa",
            genreName: "Rock"
        )
        let sorted = BinSortOrder.genre.sort([Self.molina, rockA, rockB])
        #expect(sorted.map(\.albumId) == [501, 500, 100])
    }

    /// A release with no genre (nil or blank) can't be placed alphabetically,
    /// so it goes after every genre rather than first.
    @Test func genreSortsMissingGenreLast() {
        let noGenre = BinEntry(albumId: 600, albumTitle: "A", artistName: "Aaa")
        let blankGenre = BinEntry(albumId: 601, albumTitle: "B", artistName: "Aaa", genreName: "  ")
        let sorted = BinSortOrder.genre.sort([noGenre, blankGenre, Self.molina])
        #expect(sorted.map(\.albumId) == [100, 600, 601])
    }

    /// Two rows equal on every display key still land in a fixed order, so the
    /// list never reshuffles between refreshes (the server sends no ORDER BY).
    @Test func identicalKeysFallBackToAlbumID() {
        let a = BinEntry(albumId: 701, albumTitle: "DOGA", artistName: "Juana Molina")
        let b = BinEntry(albumId: 700, albumTitle: "DOGA", artistName: "Juana Molina")
        for order in BinSortOrder.allCases {
            #expect(order.sort([a, b]).map(\.albumId) == [700, 701])
        }
    }

    @Test func genreSectionsGroupConsecutiveGenres() throws {
        let rockB = BinEntry(
            albumId: 101, albumTitle: "Halo", artistName: "Juana Molina",
            alphabeticalName: "Molina, Juana", genreName: "Rock"
        )
        let noGenre = BinEntry(albumId: 600, albumTitle: "A", artistName: "Aaa")
        let sorted = BinSortOrder.genre.sort([rockB, noGenre, Self.pratt, Self.molina])
        let sections = try #require(BinSortOrder.genre.sections(sorted))

        #expect(sections.map(\.title) == ["Folk", "Rock", BinSortOrder.noGenreTitle])
        #expect(sections.map { $0.entries.map(\.albumId) } == [[200], [100, 101], [600]])
    }

    @Test func artistAndAlbumHaveNoSections() {
        #expect(BinSortOrder.artist.sections(Self.all) == nil)
        #expect(BinSortOrder.album.sections(Self.all) == nil)
    }

    @Test func artistIsTheDefault() {
        #expect(BinSortOrder.default == .artist)
    }
}

@Suite("BinViewModel sorting", .serialized)
@MainActor
struct BinViewModelSortingTests {
    @Test func refreshAppliesTheInjectedSortOrder() async throws {
        let (client, session) = try await SignedInClient.make()
        let viewModel = BinViewModel(api: client, sortOrder: .album)

        session.enqueue(StubRequestSession.Stub(
            statusCode: 200,
            body: Data(Fixtures.binResponseJSON.utf8)
        ))
        await viewModel.refresh()

        #expect(viewModel.entries.map(\.albumTitle) == ["DOGA", "On Your Own Love Again"])
    }

    @Test func changingSortOrderResortsLoadedEntries() async throws {
        let (client, _) = try await SignedInClient.make()
        let store = SpyBinStore(initial: BinSortOrderTests.all)
        let viewModel = BinViewModel(api: client, binStore: store)
        await viewModel.loadSnapshot()
        #expect(viewModel.entries.map(\.albumId) == [300, 100, 200])

        viewModel.sortOrder = .genre
        #expect(viewModel.entries.map(\.albumId) == [300, 200, 100])

        viewModel.sortOrder = .album
        #expect(viewModel.entries.map(\.albumId) == [100, 300, 200])
    }

    /// Re-sorting is display-only: it must not write the snapshot.
    @Test func changingSortOrderDoesNotPersist() async throws {
        let (client, _) = try await SignedInClient.make()
        let store = SpyBinStore(initial: BinSortOrderTests.all)
        let viewModel = BinViewModel(api: client, binStore: store)
        await viewModel.loadSnapshot()

        viewModel.sortOrder = .genre
        #expect(store.saveCalls.isEmpty)
    }
}
