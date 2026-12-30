#if os(iOS)
import SwiftUI

/// The Unwatched, Filters and Sort chips above name search's results and a
/// folder's files, in the look of the library grid's.
struct LibraryFilterControls: View {
    let viewModel: any LibraryFiltering
    /// Off where the server can't filter: Sort alone.
    var offersFilters = true
    let sortFields: [LibrarySortField]
    /// Nil is the order called `defaultSortTitle`.
    let sort: LibrarySortOption?
    var defaultSortTitle: String? = nil
    let isDefaultSort: Bool
    let selectSort: (LibrarySortOption?) -> Void

    @State private var showsFilters = false

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                if offersFilters {
                    filterChips
                }

                Menu {
                    LibrarySortMenuSections(
                        fields: sortFields, selected: sort, defaultTitle: defaultSortTitle, select: selectSort
                    )
                } label: {
                    BrowseChipMenuLabel(
                        value: sort?.title ?? defaultSortTitle ?? "Sort",
                        systemImage: "arrow.up.arrow.down.circle",
                        isActive: !isDefaultSort,
                        accessibilityTitle: "Sort"
                    )
                }
            }
            // In a list row, a tap would otherwise press every button.
            .buttonStyle(.plain)
            .padding(.horizontal, LibraryFolderRowMetrics.margin)
            .padding(.vertical, 8)
        }
        .sheet(isPresented: $showsFilters) {
            LibraryFiltersSheet(viewModel: viewModel) { showsFilters = false }
        }
    }

    @ViewBuilder
    private var filterChips: some View {
        let isUnwatched = viewModel.filterState.watchStatus == .unwatched
        chip("Unwatched", systemImage: isUnwatched ? "checkmark.circle.fill" : "circle", isOn: isUnwatched) {
            var state = viewModel.filterState
            state.watchStatus = isUnwatched ? .all : .unwatched
            Task { await viewModel.applyFilters(state) }
        }

        let count = viewModel.filterState.activeCount
        chip(count > 0 ? "Filters \u{00B7} \(count)" : "Filters", systemImage: "slider.horizontal.3", isOn: count > 0) {
            showsFilters = true
        }
    }

    private func chip(
        _ title: String, systemImage: String, isOn: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(DuskFont.glyphMedium(ios: .headline))
                    .foregroundStyle(isOn ? Color.duskBackground : Color.duskTextSecondary)
                Text(title)
                    .font(DuskFont.buttonLabel(ios: .subheadline.weight(.medium)).monospacedDigit())
                    .foregroundStyle(isOn ? Color.duskBackground : Color.duskTextPrimary)
                    .lineLimit(1)
            }
            .browseChipPill(
                cornerRadius: 18,
                fill: isOn ? Color.duskTextPrimary : Color.duskSurface,
                stroke: isOn ? Color.clear : Color.duskTextSecondary.opacity(0.18)
            )
        }
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
#endif
