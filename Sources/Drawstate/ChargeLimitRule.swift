#if !APP_STORE
struct ChargeLimitTransition {
    private var previousTarget: Int?
    private var handledTarget: Int?

    mutating func observe(_ target: Int?, reported: Int?) -> Int? {
        let stable = target == previousTarget
        previousTarget = target
        guard stable, let target, target != handledTarget, let reported else { return nil }
        handledTarget = target
        return target == reported ? nil : target
    }

    func needsConfirmation(of target: Int, reported: Int) -> Bool {
        target != reported && target != handledTarget
    }

    mutating func resetObservation() {
        previousTarget = nil
    }
}
#endif
