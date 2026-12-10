import SwiftUI

/// A single table rendered as a card on the ERD canvas: a header with the table
/// name and a collapse chevron, and a body listing columns with PK/FK glyphs and
/// types. Sizing is driven by `ERDMetrics` so it matches the geometry the edge
/// layer and exporters compute. Interaction (drag/collapse/hide) is layered on
/// by the canvas in a later step; this view only renders.
struct ERDTableNodeView: View {
    let node: ERDNode
    var isSelected: Bool = false
    var isRelated: Bool = false
    var showsColumns = true
    var onSelect: (() -> Void)?

    private var hasColumnBody: Bool { showsColumns && !node.isCollapsed }

    private var outline: Color {
        if isSelected { return Theme.accent }
        return isRelated ? Theme.diagramRelated : Theme.diagramOutline
    }

    private var headerBackground: Color {
        if isSelected { return Theme.accent.opacity(0.24) }
        if isRelated { return Theme.diagramRelated.opacity(0.20) }
        return Theme.diagramHeader
    }

    var body: some View {
        VStack(spacing: 0) {
            accessibleHeader
            if hasColumnBody {
                Rectangle().fill(Theme.line).frame(height: ERDMetrics.headerDividerHeight)
                columnRows
            }
        }
        .frame(
            width: ERDMetrics.nodeWidth,
            height: ERDMetrics.nodeHeight(columnCount: node.columns.count, collapsed: !hasColumnBody),
            alignment: .top
        )
        .background(Theme.diagramCard)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(outline, lineWidth: isSelected || isRelated ? 3 : 1.5)
        )
        .shadow(color: .black.opacity(showsColumns ? 0.18 : 0), radius: 6, x: 0, y: 2)
    }

    @ViewBuilder
    private var accessibleHeader: some View {
        if let onSelect {
            let name = "\(node.schema).\(node.name)"
            header
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(isRelated ? "\(name), related table" : name)
                .accessibilityAddTraits(.isButton)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityIdentifier(A11yID.Diagram.table(node.id))
                .accessibilityAction { onSelect() }
        } else {
            header
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            if showsColumns {
                Image(systemName: node.isCollapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Theme.ink3)
            }
            Text(node.name)
                .font(Theme.mono(size: showsColumns ? 12 : 18, weight: .bold))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            if isRelated {
                Image(systemName: "link")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.diagramRelated)
                    .accessibilityHidden(true)
            }
            if node.isCollapsed {
                Text("\(node.columns.count)")
                    .font(Theme.mono(size: 10))
                    .foregroundStyle(Theme.ink2)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: ERDMetrics.headerHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(headerBackground)
    }

    private var columnRows: some View {
        VStack(spacing: 0) {
            ForEach(node.columns) { column in
                columnRow(column)
            }
        }
        .padding(.vertical, ERDMetrics.bodyVerticalPadding)
    }

    private func columnRow(_ column: ERDColumn) -> some View {
        HStack(spacing: 6) {
            glyph(for: column)
                .frame(width: 12)
            Text(column.name)
                .font(Theme.mono(size: 11, weight: column.isPrimaryKey ? .bold : .regular))
                .foregroundStyle(column.isNullable ? Theme.ink2 : Theme.ink)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 6)
            Text(column.type)
                .font(Theme.mono(size: 10))
                .foregroundStyle(Theme.typePillColor(dataType: column.type))
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .frame(height: ERDMetrics.rowHeight)
    }

    @ViewBuilder
    private func glyph(for column: ERDColumn) -> some View {
        if column.isPrimaryKey {
            Image(systemName: "key.fill")
                .font(.system(size: 9))
                .foregroundStyle(Theme.amber)
        } else if column.isForeignKey {
            Image(systemName: "link")
                .font(.system(size: 9))
                .foregroundStyle(Theme.blue)
        } else {
            Color.clear
        }
    }
}
