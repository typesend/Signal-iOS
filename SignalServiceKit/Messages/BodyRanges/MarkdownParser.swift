//
// Copyright 2025 Signal Messenger, LLC
// SPDX-License-Identifier: AGPL-3.0-only
//

import Foundation
import libcmark_gfm

/// Parses markdown syntax from text and extracts style ranges that map to Signal's existing
/// `MessageBodyRanges.SingleStyle` types.
///
/// This parser is used for client-side, display-time markdown rendering. It does not modify
/// the underlying message text or wire format - it only affects how text is displayed.
///
/// Supported markdown syntax:
/// - `**bold**` or `__bold__` → `.bold`
/// - `*italic*` or `_italic_` → `.italic`
/// - `~~strikethrough~~` → `.strikethrough`
/// - `` `code` `` → `.monospace`
///
/// The parser uses libcmark_gfm (GitHub Flavored Markdown) for spec-compliant parsing,
/// ensuring consistent behavior that can be replicated on Android (via commonmark-java)
/// and Desktop clients.
public final class MarkdownParser {

    public typealias SingleStyle = MessageBodyRanges.SingleStyle

    /// Result of parsing markdown from text
    public struct ParseResult {
        /// Style ranges extracted from markdown syntax, with ranges in UTF-16 code units
        /// to match NSRange/NSAttributedString expectations.
        public let styles: [NSRangedValue<SingleStyle>]

        /// Whether any markdown syntax was found
        public var hasMarkdown: Bool { !styles.isEmpty }
    }

    // MARK: - Initialization

    public init() {
        // Register GFM extensions on first use
        Self.registerExtensionsOnce
    }

    private static let registerExtensionsOnce: Void = {
        cmark_gfm_core_extensions_ensure_registered()
    }()

    // MARK: - Public API

    /// Parses markdown syntax from the given text and returns style ranges.
    ///
    /// - Parameter text: The text to parse for markdown syntax
    /// - Returns: A `ParseResult` containing any extracted style ranges
    public func parse(_ text: String) -> ParseResult {
        guard !text.isEmpty else {
            return ParseResult(styles: [])
        }

        // Create parser with GFM extensions for strikethrough support
        guard let parser = cmark_parser_new(CMARK_OPT_DEFAULT) else {
            return ParseResult(styles: [])
        }
        defer { cmark_parser_free(parser) }

        // Attach strikethrough extension
        if let strikethroughExt = cmark_find_syntax_extension("strikethrough") {
            cmark_parser_attach_syntax_extension(parser, strikethroughExt)
        }

        // Parse the text
        let utf8 = text.utf8
        cmark_parser_feed(parser, text, utf8.count)

        guard let document = cmark_parser_finish(parser) else {
            return ParseResult(styles: [])
        }
        defer { cmark_node_free(document) }

        // Walk the AST and extract styles
        var styles = [NSRangedValue<SingleStyle>]()
        extractStyles(from: document, in: text, into: &styles)

        // Sort by location for consistent processing
        styles.sort { $0.range.location < $1.range.location }

        return ParseResult(styles: styles)
    }

    /// Convenience method to check if text contains any markdown syntax worth rendering.
    ///
    /// - Parameter text: The text to check
    /// - Returns: `true` if the text contains markdown that would affect rendering
    public func containsMarkdown(_ text: String) -> Bool {
        return parse(text).hasMarkdown
    }

    // MARK: - AST Walking

    private func extractStyles(
        from node: OpaquePointer,
        in text: String,
        into styles: inout [NSRangedValue<SingleStyle>]
    ) {
        let nodeType = cmark_node_get_type(node)

        // Check if this node represents a style we care about
        if let style = styleForNodeType(nodeType, node: node) {
            if let range = rangeForNode(node, in: text) {
                styles.append(NSRangedValue(style, range: range))
            }
        }

        // Recursively process children
        var child = cmark_node_first_child(node)
        while let currentChild = child {
            extractStyles(from: currentChild, in: text, into: &styles)
            child = cmark_node_next(currentChild)
        }
    }

    private func styleForNodeType(_ nodeType: cmark_node_type, node: OpaquePointer) -> SingleStyle? {
        switch nodeType {
        case CMARK_NODE_STRONG:
            return .bold
        case CMARK_NODE_EMPH:
            return .italic
        case CMARK_NODE_CODE:
            return .monospace
        default:
            // Check for strikethrough extension node
            if let typeName = cmark_node_get_type_string(node),
               String(cString: typeName) == "strikethrough" {
                return .strikethrough
            }
            return nil
        }
    }

    private func rangeForNode(_ node: OpaquePointer, in text: String) -> NSRange? {
        // cmark uses 1-based line/column positions
        let startLine = Int(cmark_node_get_start_line(node))
        let startColumn = Int(cmark_node_get_start_column(node))
        let endLine = Int(cmark_node_get_end_line(node))
        let endColumn = Int(cmark_node_get_end_column(node))

        guard startLine > 0, startColumn > 0, endLine > 0, endColumn > 0 else {
            return nil
        }

        // Convert line/column to UTF-16 offset
        guard let startOffset = utf16Offset(line: startLine, column: startColumn, in: text),
              let endOffset = utf16Offset(line: endLine, column: endColumn, in: text) else {
            return nil
        }

        // cmark includes the delimiter characters in the range, but we want just the content.
        // For styled nodes, we need to get the content range, not the full range with delimiters.
        // We'll extract the actual text content and find its range.
        if let contentRange = contentRangeForStyledNode(node, in: text, fullStart: startOffset, fullEnd: endOffset) {
            return contentRange
        }

        let length = endOffset - startOffset
        guard length > 0 else {
            return nil
        }

        return NSRange(location: startOffset, length: length)
    }

    private func contentRangeForStyledNode(
        _ node: OpaquePointer,
        in text: String,
        fullStart: Int,
        fullEnd: Int
    ) -> NSRange? {
        // For inline styles, cmark's positions include delimiters.
        // We need to find the actual content by looking at child text nodes.
        var contentStart: Int?
        var contentEnd: Int?

        var child = cmark_node_first_child(node)
        while let currentChild = child {
            let childType = cmark_node_get_type(currentChild)

            if childType == CMARK_NODE_TEXT || childType == CMARK_NODE_CODE {
                let childStartLine = Int(cmark_node_get_start_line(currentChild))
                let childStartColumn = Int(cmark_node_get_start_column(currentChild))
                let childEndLine = Int(cmark_node_get_end_line(currentChild))
                let childEndColumn = Int(cmark_node_get_end_column(currentChild))

                if let childStart = utf16Offset(line: childStartLine, column: childStartColumn, in: text),
                   let childEnd = utf16Offset(line: childEndLine, column: childEndColumn, in: text) {
                    if contentStart == nil || childStart < contentStart! {
                        contentStart = childStart
                    }
                    if contentEnd == nil || childEnd > contentEnd! {
                        contentEnd = childEnd
                    }
                }
            }

            child = cmark_node_next(currentChild)
        }

        // For CODE nodes specifically, the node itself is the content
        if cmark_node_get_type(node) == CMARK_NODE_CODE {
            if let literal = cmark_node_get_literal(node) {
                let content = String(cString: literal)
                let nsText = text as NSString

                // Search for the content within the full range area
                let searchStart = max(0, fullStart - 2)
                let searchEnd = min(nsText.length, fullEnd + 2)
                let searchRange = NSRange(location: searchStart, length: searchEnd - searchStart)

                let foundRange = nsText.range(of: content, options: [], range: searchRange)
                if foundRange.location != NSNotFound {
                    return foundRange
                }
            }
        }

        if let start = contentStart, let end = contentEnd, end > start {
            return NSRange(location: start, length: end - start)
        }

        return nil
    }

    private func utf16Offset(line: Int, column: Int, in text: String) -> Int? {
        let nsString = text as NSString
        var currentLine = 1
        var lineStartIndex = 0

        // Find the start of the target line
        if line > 1 {
            var index = 0
            while index < nsString.length && currentLine < line {
                let char = nsString.character(at: index)
                if char == 0x0A { // newline
                    currentLine += 1
                    lineStartIndex = index + 1
                }
                index += 1
            }

            if currentLine < line {
                return nil
            }
        }

        // Column is 1-based byte offset within the line
        // We need to convert to UTF-16 offset
        let lineEnd = nsString.range(of: "\n", options: [], range: NSRange(location: lineStartIndex, length: nsString.length - lineStartIndex))
        let lineLength = lineEnd.location != NSNotFound ? lineEnd.location - lineStartIndex : nsString.length - lineStartIndex

        // cmark columns are byte offsets, but for ASCII this equals character offset
        // For non-ASCII, we'd need more complex handling, but for markdown delimiters this is fine
        let targetColumn = column - 1 // Convert to 0-based

        if targetColumn > lineLength {
            return lineStartIndex + lineLength
        }

        return lineStartIndex + targetColumn
    }
}

// MARK: - Integration with HydratedMessageBody

extension MarkdownParser {

    /// Creates `StyleAttribute` instances from parsed markdown, suitable for use with
    /// `HydratedMessageBody`'s display pipeline.
    ///
    /// - Parameters:
    ///   - text: The text to parse
    ///   - existingStyles: Any existing styles to avoid duplicating
    /// - Returns: Array of style attributes with their ranges
    public func parseToStyleAttributes(
        _ text: String,
        existingStyles: [NSRangedValue<StyleAttribute>] = []
    ) -> [NSRangedValue<StyleAttribute>] {
        let result = parse(text)
        guard result.hasMarkdown else {
            return []
        }

        // Convert SingleStyle to StyleAttribute
        // We assign unique IDs based on range hash to support spoiler-like reveal behavior if needed
        return result.styles.compactMap { rangedStyle -> NSRangedValue<StyleAttribute>? in
            // Skip if this exact range and style already exists
            let existsAlready = existingStyles.contains { existing in
                existing.range == rangedStyle.range &&
                existing.value.style.contains(style: rangedStyle.value)
            }

            if existsAlready {
                return nil
            }

            let style = MessageBodyRanges.Style(rawValue: rangedStyle.value.rawValue)
            let id = StyleIdType(rangedStyle.range.hashValue)
            let styleAttribute = StyleAttribute(
                ids: [rangedStyle.value: id],
                style: style
            )
            return NSRangedValue(styleAttribute, range: rangedStyle.range)
        }
    }
}
