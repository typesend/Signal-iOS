//
// Copyright 2025 Signal Messenger, LLC
// SPDX-License-Identifier: AGPL-3.0-only
//

import Foundation

/// Tracks per-message state for whether markdown rendering is enabled.
///
/// By default, markdown rendering can be globally enabled or disabled.
/// Users can toggle individual messages to override the global setting.
///
/// This state is local-only and not synced across devices or sent over the wire.
@objc
public class MarkdownRenderState: NSObject {

    /// Messages that have been explicitly toggled to render as markdown
    /// (overriding a global "off" setting)
    private var enabledMessageIds = Set<InteractionSnapshotIdentifier>()

    /// Messages that have been explicitly toggled to NOT render as markdown
    /// (overriding a global "on" setting)
    private var disabledMessageIds = Set<InteractionSnapshotIdentifier>()

    /// Global default for markdown rendering.
    /// When true, messages render as markdown unless explicitly disabled.
    /// When false, messages render as plain text unless explicitly enabled.
    public var globalMarkdownEnabled: Bool = false

    /// Returns whether markdown rendering should be enabled for a given message.
    ///
    /// - Parameter interactionIdentifier: The message identifier
    /// - Returns: `true` if markdown should be rendered for this message
    public func shouldRenderMarkdown(
        interactionIdentifier: InteractionSnapshotIdentifier
    ) -> Bool {
        // Explicit per-message overrides take priority
        if enabledMessageIds.contains(interactionIdentifier) {
            return true
        }
        if disabledMessageIds.contains(interactionIdentifier) {
            return false
        }
        // Fall back to global setting
        return globalMarkdownEnabled
    }

    /// Toggles markdown rendering for a specific message.
    ///
    /// If the message was following the global default, it will be set to the opposite.
    /// If the message had an explicit override, the override is removed (returning to global default).
    ///
    /// - Parameter interactionIdentifier: The message identifier
    /// - Returns: The new state (true if markdown will be rendered)
    @discardableResult
    public func toggleMarkdown(
        interactionIdentifier: InteractionSnapshotIdentifier
    ) -> Bool {
        let currentState = shouldRenderMarkdown(interactionIdentifier: interactionIdentifier)

        // Clear any existing override
        enabledMessageIds.remove(interactionIdentifier)
        disabledMessageIds.remove(interactionIdentifier)

        // Set new state opposite to current
        if currentState {
            // Was enabled, now disable
            disabledMessageIds.insert(interactionIdentifier)
            return false
        } else {
            // Was disabled, now enable
            enabledMessageIds.insert(interactionIdentifier)
            return true
        }
    }

    /// Explicitly sets markdown rendering state for a message.
    ///
    /// - Parameters:
    ///   - enabled: Whether markdown should be rendered
    ///   - interactionIdentifier: The message identifier
    public func setMarkdownEnabled(
        _ enabled: Bool,
        interactionIdentifier: InteractionSnapshotIdentifier
    ) {
        // Clear existing overrides
        enabledMessageIds.remove(interactionIdentifier)
        disabledMessageIds.remove(interactionIdentifier)

        // Set override only if different from global default
        if enabled != globalMarkdownEnabled {
            if enabled {
                enabledMessageIds.insert(interactionIdentifier)
            } else {
                disabledMessageIds.insert(interactionIdentifier)
            }
        }
    }

    /// Clears any explicit override for a message, returning it to the global default.
    ///
    /// - Parameter interactionIdentifier: The message identifier
    public func clearOverride(
        interactionIdentifier: InteractionSnapshotIdentifier
    ) {
        enabledMessageIds.remove(interactionIdentifier)
        disabledMessageIds.remove(interactionIdentifier)
    }

    // MARK: - Snapshot

    public struct Snapshot: Equatable {
        let enabledIds: Set<InteractionSnapshotIdentifier>
        let disabledIds: Set<InteractionSnapshotIdentifier>
        let globalEnabled: Bool

        /// Returns whether markdown rendering should be enabled for a given message.
        public func shouldRenderMarkdown(
            interactionIdentifier: InteractionSnapshotIdentifier
        ) -> Bool {
            // Explicit per-message overrides take priority
            if enabledIds.contains(interactionIdentifier) {
                return true
            }
            if disabledIds.contains(interactionIdentifier) {
                return false
            }
            // Fall back to global setting
            return globalEnabled
        }
    }

    public func snapshot() -> Snapshot {
        return Snapshot(
            enabledIds: enabledMessageIds,
            disabledIds: disabledMessageIds,
            globalEnabled: globalMarkdownEnabled
        )
    }
}
