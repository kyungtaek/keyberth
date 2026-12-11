import CoreGraphics

/// Keyberth's generated input must never suppress the user's physical input.
/// Fail closed if an isolated event source cannot be created.
enum SyntheticInput {
    static func source() -> CGEventSource? {
        guard let source = CGEventSource(stateID: .privateState) else { return nil }
        source.localEventsSuppressionInterval = 0
        let allowed: CGEventFilterMask = [.permitLocalKeyboardEvents, .permitLocalMouseEvents, .permitSystemDefinedEvents]
        source.setLocalEventsFilterDuringSuppressionState(allowed, state: .eventSuppressionStateSuppressionInterval)
        source.setLocalEventsFilterDuringSuppressionState(allowed, state: .eventSuppressionStateRemoteMouseDrag)
        return source
    }
}
