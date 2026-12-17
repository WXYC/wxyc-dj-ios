//
//  ShelfOrderTests.swift
//  WXYCDJTests
//
//  Pins the Bin's "Shelf Order" sort: how a release's medium, genre and V/A
//  status are read, which of the 32 shelf sections it lands in, and the sort
//  keys within and across sections.
//
//  Created by Kate Bailey on 12/16/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import Foundation
import Testing
@testable import WXYCAPI
@testable import WXYCDJ

@Suite("ShelfOrder")
struct ShelfOrderTests {
    // MARK: - Medium

    @Test(arguments: [
        ("cd", ShelfOrder.Medium.cd),
        ("cdr", .cd),
        ("CD", .cd),
        ("vinyl", .vinyl),
        ("vinyl 12\"", .vinyl),
        ("vinyl 7\"", .vinyl),
        ("vinyl 10\"", .vinyl),
        ("VINYL", .vinyl),
        ("cassette", .other),
        ("", .other),
    ])
    func mediumFromFormatName(format: String, expected: ShelfOrder.Medium) {
        #expect(ShelfOrder.medium(ofFormat: format) == expected)
    }

    @Test func missingFormatIsOtherMedium() {
        #expect(ShelfOrder.medium(ofFormat: nil) == .other)
    }

    // MARK: - Genre

    @Test(arguments: [
        ("Hiphop", ShelfOrder.Genre.hiphop),
        ("Hip-Hop", .hiphop),
        ("hip hop", .hiphop),
        ("ROCK", .rock),
        ("OCS", .ocs),
        ("Soundtracks", .soundtracks),
        ("Electronic", .electronic),
        ("Xmas", .xmas),
    ])
    func genreMatchesIgnoringCaseAndPunctuation(name: String, expected: ShelfOrder.Genre) {
        #expect(ShelfOrder.genre(named: name) == expected)
    }

    @Test func unknownOrMissingGenreMatchesNothing() {
        #expect(ShelfOrder.genre(named: "Polka") == nil)
        #expect(ShelfOrder.genre(named: "") == nil)
        #expect(ShelfOrder.genre(named: nil) == nil)
    }

    // MARK: - V/A

    @Test(arguments: ["V/A", "v/a", " V / A ", "Z-M", "z-b", "Z - N"])
    func callLettersMarkingVariousArtists(letters: String) {
        #expect(ShelfOrder.isVariousArtists(codeLetters: letters))
    }

    @Test(arguments: ["MOL", "VA", "Z-", "Z-MM", "Z-1", "ZM", ""])
    func callLettersForNamedArtists(letters: String) {
        #expect(!ShelfOrder.isVariousArtists(codeLetters: letters))
    }

    @Test func missingCallLettersAreNamedArtist() {
        #expect(!ShelfOrder.isVariousArtists(codeLetters: nil))
    }

    /// V/A is read from the call letters, never the artist name.
    @Test func artistNameDoesNotDecideVariousArtists() {
        let named = entry(artist: "Various Artists", genre: "Rock", format: "vinyl", letters: "VAR")
        let compilation = entry(artist: "Soundtracks - M", genre: "Rock", format: "vinyl", letters: "V/A")
        #expect(ShelfOrder.placement(of: named) == .init(section: 1, isVariousArtists: false))
        #expect(ShelfOrder.placement(of: compilation) == .init(section: 2, isVariousArtists: true))
    }

    // MARK: - Sections

    @Test(arguments: [
        ("Rock", "vinyl", "MOL", 1),
        ("Rock", "vinyl 12\"", "V/A", 2),
        ("Reggae", "vinyl", "MAR", 3),
        ("Blues", "vinyl", "JOH", 4),
        ("OCS", "vinyl", "OCS", 5),
        ("Latin", "vinyl", "BUA", 6),
        ("Africa", "vinyl", "KUT", 7),
        ("Asia", "vinyl", "SHA", 8),
        ("Reggae", "cd", "MAR", 9),
        ("Rock", "cd", "Z-M", 10),
        ("Rock", "cdr", "PRA", 11),
        ("Classical", "vinyl", "BAC", 12),
        ("Jazz", "vinyl", "COL", 13),
        ("Xmas", "vinyl", "XMA", 14),
        ("Comedy", "vinyl", "PRY", 15),
        ("Blues", "cd", "JOH", 16),
        ("Soundtracks", "cd", "V/A", 17),
        ("Electronic", "vinyl 12\"", "CHU", 18),
        ("Hip-Hop", "vinyl", "MFD", 19),
        ("Spoken", "vinyl", "GIN", 20),
        ("Soundtracks", "vinyl", "MOR", 21),
        ("Classical", "cd", "BAC", 22),
        ("Jazz", "cd", "COL", 23),
        ("Xmas", "cd", "XMA", 24),
        ("Electronic", "cd", "CHU", 25),
        ("OCS", "cd", "OCS", 26),
        ("Spoken", "cd", "GIN", 27),
        ("Hiphop", "cd", "MFD", 28),
        ("Asia", "cd", "SHA", 29),
        ("Africa", "cd", "KUT", 30),
        ("Latin", "cd", "BUA", 31),
        ("Rock", "cassette", "MOL", 32),
        ("Polka", "vinyl", "YAN", 32),
    ])
    func sectionNumber(genre: String, format: String, letters: String, expected: Int) {
        let row = entry(artist: "Artist", genre: genre, format: format, letters: letters)
        #expect(ShelfOrder.placement(of: row).section == expected)
    }

    @Test func missingFormatOrGenreIsEverythingElse() {
        #expect(ShelfOrder.placement(of: entry(artist: "A", genre: "Rock", format: nil)).section == 32)
        #expect(ShelfOrder.placement(of: entry(artist: "A", genre: nil, format: "cd")).section == 32)
    }

    /// Only Rock splits by V/A; everywhere else a compilation shares the section.
    @Test func onlyRockSplitsVariousArtists() {
        let named = entry(artist: "Juana Molina", genre: "Latin", format: "cd", letters: "MOL")
        let va = entry(artist: "Various Artists - Latin", genre: "Latin", format: "cd", letters: "V/A")
        #expect(ShelfOrder.placement(of: named).section == 31)
        #expect(ShelfOrder.placement(of: va).section == 31)
    }

    @Test func sectionTitles() {
        #expect(ShelfOrder.sectionTitle(1) == "Rock vinyl")
        #expect(ShelfOrder.sectionTitle(2) == "Rock vinyl · V/A")
        #expect(ShelfOrder.sectionTitle(10) == "Rock CD · V/A")
        #expect(ShelfOrder.sectionTitle(11) == "Rock CD")
        #expect(ShelfOrder.sectionTitle(19) == "Hiphop vinyl")
        #expect(ShelfOrder.sectionTitle(26) == "OCS CD")
        #expect(ShelfOrder.sectionTitle(32) == "Everything Else")
    }

    // MARK: - Sort keys

    @Test func sectionsSortInShelfOrder() {
        let rockCDNamed = entry(id: 1, artist: "Aaa", genre: "Rock", format: "cd", letters: "AAA")
        let rockCDVA = entry(id: 2, artist: "Zzz", genre: "Rock", format: "cd", letters: "V/A")
        let reggaeVinyl = entry(id: 3, artist: "Aaa", genre: "Reggae", format: "vinyl", letters: "AAA")
        let rockVinylVA = entry(id: 4, artist: "Aaa", genre: "Rock", format: "vinyl", letters: "Z-A")
        let rockVinylNamed = entry(id: 5, artist: "Zzz", genre: "Rock", format: "vinyl", letters: "ZZZ")
        let cassette = entry(id: 6, artist: "Aaa", genre: "Rock", format: "cassette", letters: "AAA")

        let sorted = BinSortOrder.shelf.sort([cassette, rockCDNamed, rockCDVA, reggaeVinyl, rockVinylVA, rockVinylNamed])
        #expect(sorted.map(\.albumId) == [5, 4, 3, 2, 1, 6])
    }

    /// Within "everything else": genre, then format as stored, ahead of artist.
    @Test func everythingElseSortsByGenreThenFormat() {
        let rockTape = entry(id: 1, artist: "Aaa", genre: "Rock", format: "cassette")
        let polkaVinyl = entry(id: 2, artist: "Aaa", genre: "Polka", format: "vinyl")
        let jazzTape = entry(id: 3, artist: "Zzz", genre: "Jazz", format: "cassette")
        let jazzDAT = entry(id: 4, artist: "Zzz", genre: "Jazz", format: "DAT")

        let sorted = BinSortOrder.shelf.sort([rockTape, polkaVinyl, jazzTape, jazzDAT])
        #expect(sorted.map(\.albumId) == [3, 4, 2, 1])
    }

    /// Releases missing a genre or format can't be placed alphabetically, so they
    /// go after the present ones within "everything else".
    @Test func everythingElsePutsMissingGenreAndFormatLast() {
        let noGenre = entry(id: 1, artist: "Aaa", genre: nil, format: "cd")
        let jazzTape = entry(id: 2, artist: "Zzz", genre: "Jazz", format: "cassette")
        let jazzNoFormat = entry(id: 3, artist: "Aaa", genre: "Jazz", format: nil)

        let sorted = BinSortOrder.shelf.sort([noGenre, jazzNoFormat, jazzTape])
        #expect(sorted.map(\.albumId) == [2, 3, 1])
    }

    @Test func namedArtistsBeforeVariousArtistsWithinASection() {
        let va = entry(id: 1, artist: "Aaa Compilation", genre: "Jazz", format: "cd", letters: "V/A")
        let named = entry(id: 2, artist: "Zzz", genre: "Jazz", format: "cd", letters: "ZZZ")
        #expect(BinSortOrder.shelf.sort([va, named]).map(\.albumId) == [2, 1])
    }

    /// The full stored artist name, so compilation buckets stay in letter order.
    @Test func artistSortsByFullStoredName() {
        let n = entry(id: 1, artist: "Various Artists - Rock - N", genre: "Rock", format: "vinyl", letters: "V/A")
        let b = entry(id: 2, artist: "Various Artists - Rock - B", genre: "Rock", format: "vinyl", letters: "V/A")
        let m = entry(id: 3, artist: "Various Artists - Rock - M", genre: "Rock", format: "vinyl", letters: "V/A")
        #expect(BinSortOrder.shelf.sort([n, b, m]).map(\.albumId) == [2, 3, 1])
    }

    /// Shelf order uses the artist name, not the filing name the Artist order uses.
    @Test func artistIgnoresFilingName() {
        let molina = BinEntry(
            albumId: 1, albumTitle: "DOGA", artistName: "Juana Molina",
            alphabeticalName: "Molina, Juana", codeLetters: "MOL", formatName: "cd", genreName: "Rock"
        )
        let pratt = BinEntry(
            albumId: 2, albumTitle: "Quiet Signs", artistName: "Jessica Pratt",
            alphabeticalName: "Pratt, Jessica", codeLetters: "PRA", formatName: "cd", genreName: "Rock"
        )
        #expect(BinSortOrder.shelf.sort([molina, pratt]).map(\.albumId) == [2, 1])
    }

    /// Case and accents are ignored, so these artists tie and album title decides.
    @Test func artistComparisonIgnoresCaseAndAccents() {
        let lower = entry(id: 1, artist: "jessica Pratt", album: "Quiet Signs", genre: "Rock", format: "cd")
        let upper = entry(id: 2, artist: "Jessica Pratt", album: "On Your Own Love Again", genre: "Rock", format: "cd")
        #expect(BinSortOrder.shelf.sort([lower, upper]).map(\.albumId) == [2, 1])

        let accented = entry(id: 3, artist: "Émilie", album: "B", genre: "Rock", format: "cd")
        let plain = entry(id: 4, artist: "Emilie", album: "C", genre: "Rock", format: "cd")
        let other = entry(id: 5, artist: "Emilio", album: "A", genre: "Rock", format: "cd")
        #expect(BinSortOrder.shelf.sort([other, plain, accented]).map(\.albumId) == [3, 4, 5])
    }

    @Test func shelfSectionsGroupByShelfSection() {
        let rockVinyl = entry(id: 1, artist: "Aaa", genre: "Rock", format: "vinyl")
        let rockVinylVA = entry(id: 2, artist: "Aaa", genre: "Rock", format: "vinyl", letters: "V/A")
        let jazzCD = entry(id: 3, artist: "Aaa", genre: "Jazz", format: "cd")
        let jazzCD2 = entry(id: 4, artist: "Bbb", genre: "Jazz", format: "cd")
        let tape = entry(id: 5, artist: "Aaa", genre: "Jazz", format: "cassette")

        let sorted = BinSortOrder.shelf.sort([tape, jazzCD2, jazzCD, rockVinylVA, rockVinyl])
        let sections = BinSortOrder.shelf.sections(sorted)

        #expect(sections?.map(\.title) == ["Rock vinyl", "Rock vinyl · V/A", "Jazz CD", "Everything Else"])
        #expect(sections?.map { $0.entries.map(\.albumId) } == [[1], [2], [3, 4], [5]])
    }

    // MARK: - Helpers

    private func entry(
        id: Int = 1,
        artist: String,
        album: String = "Album",
        genre: String?,
        format: String?,
        letters: String? = nil
    ) -> BinEntry {
        BinEntry(
            albumId: id, albumTitle: album, artistName: artist,
            codeLetters: letters, formatName: format, genreName: genre
        )
    }
}
