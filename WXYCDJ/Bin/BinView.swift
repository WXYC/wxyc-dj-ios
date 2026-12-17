//
//  BinView.swift
//  WXYCDJ
//
//  Shows the DJ's bin. Pull-to-refresh hits GET /djs/bin; swipe-to-remove
//  hits DELETE /djs/bin. Tapping a row pushes the album detail. The toolbar's
//  sort menu orders the list by artist, album, genre, or shelf order (the
//  last two render as sections); the choice persists across launches.
//
//  Created by Jake on 5/14/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import SwiftUI
import WXYCAPI

struct BinView: View {
    @Environment(AppDependencies.self) private var deps
    @State private var viewModel: BinViewModel?
    /// The DJ's chosen order, persisted across launches. Pushed into the view
    /// model on change rather than read by it, so the view model stays free of
    /// `UserDefaults` and tests construct it with an explicit order.
    @AppStorage("binSortOrder") private var sortOrder: BinSortOrder = .default

    var body: some View {
        Group {
            if let viewModel {
                content(for: viewModel)
            } else {
                ProgressView()
            }
        }
        // Hoisted onto the always-mounted Group (was nested in the non-empty
        // `default` case), keyed on the shared AlbumRoute. BinEntry decodes
        // the full /djs/bin projection (issue #80), so a bin row routes a
        // fallback-bearing AlbumRoute via BinEntry.detailFallback — the
        // detail header renders instantly (offline included), and
        // AlbumDetailView still fetches /library/info to replace it with the
        // authoritative row. (issue #19 step 6, issue #87)
        .navigationDestination(for: AlbumRoute.self) { route in
            AlbumDetailView(albumId: route.id, fallback: route.fallback, origin: .bin)
        }
        .navigationTitle("My Bin")
        .toolbar { sortMenu }
        .onChange(of: sortOrder) { _, newValue in
            // Animated, so rows slide to their new places instead of jumping.
            withAnimation(.snappy) {
                viewModel?.sortOrder = newValue
            }
        }
        .onAppear {
            if viewModel == nil {
                let vm = BinViewModel(
                    api: deps.api,
                    binStore: deps.binStore,
                    errorReporter: deps.errorReporter,
                    analytics: deps.analytics,
                    sortOrder: sortOrder
                )
                viewModel = vm
                // Load the persisted snapshot first (instant offline render),
                // then top up from the network. (issue #60)
                Task {
                    await vm.loadSnapshot()
                    await vm.refresh()
                }
            }
        }
    }

    @ViewBuilder
    private func content(for viewModel: BinViewModel) -> some View {
        switch viewModel.state {
        case .loading where viewModel.entries.isEmpty:
            ProgressView()
        case .error(let message) where viewModel.entries.isEmpty:
            ContentUnavailableView("Couldn't load bin",
                                   systemImage: "exclamationmark.triangle",
                                   description: Text(message))
        case .loaded where viewModel.entries.isEmpty:
            ContentUnavailableView("Bin is empty",
                                   systemImage: "tray",
                                   description: Text("Add releases from the Search tab."))
        default:
            List {
                if let sections = viewModel.sortOrder.sections(viewModel.entries) {
                    ForEach(sections) { section in
                        Section {
                            rows(section.entries, viewModel: viewModel)
                        } header: {
                            BinSectionHeader(section: section)
                        }
                    }
                } else {
                    rows(viewModel.entries, viewModel: viewModel)
                }
            }
            .listStyle(.plain)
            .refreshable { await viewModel.refresh() }
            // The list itself stays mounted on a remove failure (state stays
            // .loaded), so the error has to surface in a non-destructive way.
            // Tap-to-dismiss alert is enough; the row is still there to retry.
            .alert(
                "Couldn't remove",
                isPresented: Binding(
                    get: { viewModel.removeError != nil },
                    set: { if !$0 { viewModel.removeError = nil } }
                ),
                presenting: viewModel.removeError
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: { message in
                Text(message)
            }
        }
    }

    private func rows(_ entries: [BinEntry], viewModel: BinViewModel) -> some View {
        ForEach(entries) { entry in
            NavigationLink(value: AlbumRoute(id: entry.albumId, fallback: entry.detailFallback)) {
                BinRow(entry: entry)
            }
            .swipeActions {
                Button("Remove", role: .destructive) {
                    Task { await viewModel.remove(entry) }
                }
            }
        }
    }

    /// The current order's name beside the sort arrows, so the DJ can see how
    /// the list is ordered without opening the menu.
    private var sortMenu: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Picker(selection: $sortOrder) {
                    ForEach(BinSortOrder.allCases) { order in
                        Label(order.title, systemImage: order.systemImage).tag(order)
                    }
                } label: {
                    Text("Sort By")
                }
                .pickerStyle(.inline)
            } label: {
                HStack(spacing: 5) {
                    Text(sortOrder.title)
                        .font(.subheadline.weight(.medium))
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.footnote.weight(.semibold))
                }
                .padding(.horizontal, 4)
            }
            .accessibilityLabel("Sort by \(sortOrder.title)")
        }
    }
}

/// Header for one run of a sectioned order (a genre, or a shelf section): its
/// name with a release count, styled like the row's ``FormatCapsule``.
private struct BinSectionHeader: View {
    let section: BinSortOrder.Section

    var body: some View {
        HStack(spacing: 6) {
            // `Color.secondary`, not `.secondary`: a list header already
            // dims its content, so the hierarchical style would land a level
            // lighter than the artist line in the rows below.
            Text(section.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.secondary)
            Text(section.entries.count, format: .number)
                .font(.caption2.weight(.medium))
                .monospacedDigit()
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.secondary.opacity(0.2), in: .capsule)
                .foregroundStyle(Color.secondary)
        }
        .textCase(nil)
        .accessibilityElement(children: .combine)
    }
}

struct BinRow: View {
    let entry: BinEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(entry.albumTitle).bold().lineLimit(1)
            Text(entry.artistName).foregroundStyle(.secondary).lineLimit(1)
            HStack(spacing: 6) {
                // An unfiled add or a V/A compilation has no call-number legs,
                // so `callNumber` is "" — an empty Text is still a laid-out
                // subview, and the HStack's spacing would indent the capsule
                // 6pt out of line with the title/artist above. Omit it instead.
                if !entry.callNumber.isEmpty {
                    Text(entry.callNumber)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                if let format = entry.formatName, !format.isEmpty {
                    FormatCapsule(format: format)
                }
            }
        }
        .padding(.vertical, 2)
    }
}
