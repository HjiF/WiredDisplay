import Foundation

/// Transport over which a Mac reached or is connected to the iPad.
public enum PeerTransport: String, Codable, Sendable, Equatable {
    case usb
    case wifi
}

/// Verified per-Mac availability shown in the iPad switcher UI.
/// Never inferred from the iPad's own Bonjour advertisement.
public enum PeerAvailability: Sendable, Equatable {
    case connected(PeerTransport)
    case available(PeerTransport)
    case notDetected
}

/// Verified contact from a trusted Mac (post-`authProof` identity check).
public struct PeerObservation: Sendable, Equatable {
    public let transport: PeerTransport
    public let observedAt: Date

    public init(transport: PeerTransport, observedAt: Date) {
        self.transport = transport
        self.observedAt = observedAt
    }
}

/// Explicit target selection policy for multi-Mac switching on the iPad.
public enum ConnectionTarget: Sendable, Equatable {
    /// Used only when 0 or 1 Mac is paired (preserves simple K-021 first-run behavior).
    case auto
    /// Used when >= 2 Macs are paired and no Mac is actively targeted (prevents silent hijacks).
    case idle
    /// Locked to a specific paired Mac; `fallbackFingerprint` remembers the prior Mac for Cancel/recovery.
    case specific(fingerprint: String, fallbackFingerprint: String?)
    /// Pairing a brand-new Mac over USB-C only; `previousFingerprint` remembers the prior Mac for Cancel.
    case pairNewOverUSB(previousFingerprint: String?)
}

/// Pure decision returned when a Mac completes identity verification and offers a session.
public enum IncomingOfferDecision: Sendable, Equatable {
    case accept
    case rejectWithBye(String)
    /// In `pairNewOverUSB`, an already-paired Mac plugged in over USB-C should guide the user to its card.
    case redirectToExistingCard(fingerprint: String)
}

/// Pure, unit-tested state machine governing multi-Mac targeting, cancellation,
/// non-hijack enforcement, verified availability, and clean peer removal (K-026).
public struct TargetMacPolicy: Sendable, Equatable {
    public static let defaultObservationTTL: TimeInterval = 15.0

    public private(set) var target: ConnectionTarget
    public private(set) var connectedFingerprint: String?
    public private(set) var connectedTransport: PeerTransport?
    public private(set) var verifiedObservations: [String: PeerObservation]
    public var observationTTL: TimeInterval

    public init(pairedCount: Int, observationTTL: TimeInterval = Self.defaultObservationTTL) {
        self.target = pairedCount <= 1 ? .auto : .idle
        self.connectedFingerprint = nil
        self.connectedTransport = nil
        self.verifiedObservations = [:]
        self.observationTTL = observationTTL
    }

    /// User explicitly selects a paired Mac card (or row in Controls).
    public mutating func selectMac(fingerprint: String) {
        let fallback: String? = (connectedFingerprint == fingerprint) ? nil : connectedFingerprint
        target = .specific(fingerprint: fingerprint, fallbackFingerprint: fallback)
    }

    /// User starts "Connect a New Mac" (USB-C only). Existing paired Macs stay intact.
    public mutating func beginPairNewOverUSB() {
        let previous: String?
        if let connected = connectedFingerprint {
            previous = connected
        } else if case let .specific(fp, _) = target {
            previous = fp
        } else {
            previous = nil
        }
        target = .pairNewOverUSB(previousFingerprint: previous)
    }

    /// User taps Cancel during switching or Connect a New Mac.
    /// Restores the prior Mac explicitly if it is still paired; never silently drops to `.auto` on multi-Mac.
    public mutating func cancelSelection(pairedFingerprints: Set<String>) {
        let fallbackToIdleOrAuto: ConnectionTarget = pairedFingerprints.count <= 1 ? .auto : .idle
        switch target {
        case let .specific(_, fallback):
            if let fallback, pairedFingerprints.contains(fallback) {
                target = .specific(fingerprint: fallback, fallbackFingerprint: nil)
            } else {
                target = fallbackToIdleOrAuto
            }
        case let .pairNewOverUSB(previous):
            if let previous, pairedFingerprints.contains(previous) {
                target = .specific(fingerprint: previous, fallbackFingerprint: nil)
            } else {
                target = fallbackToIdleOrAuto
            }
        case .auto, .idle:
            break
        }
    }

    /// Records a verified `authProof` contact from a trusted Mac.
    public mutating func recordVerifiedObservation(
        fingerprint: String,
        transport: PeerTransport,
        now: Date = Date()
    ) {
        verifiedObservations[fingerprint] = PeerObservation(transport: transport, observedAt: now)
    }

    /// Marks a Mac as actively connected and settles target lock onto it.
    public mutating func didConnect(
        fingerprint: String,
        transport: PeerTransport,
        now: Date = Date()
    ) {
        connectedFingerprint = fingerprint
        connectedTransport = transport
        recordVerifiedObservation(fingerprint: fingerprint, transport: transport, now: now)
        switch target {
        case .auto:
            break
        case .idle, .specific, .pairNewOverUSB:
            target = .specific(fingerprint: fingerprint, fallbackFingerprint: nil)
        }
    }

    /// Marks the active Mac as disconnected without clearing explicit target lock
    /// (so Reconnecting / Back to Mac A remains predictable).
    public mutating func didDisconnect(fingerprint: String) {
        if connectedFingerprint == fingerprint {
            connectedFingerprint = nil
            connectedTransport = nil
        }
    }

    /// Updates state after a Mac has been successfully removed from `TrustStore`.
    /// Never silently selects another Mac when the active or targeted Mac is removed.
    public mutating func didRemoveMac(fingerprint: String, remainingCount: Int) {
        verifiedObservations.removeValue(forKey: fingerprint)
        if connectedFingerprint == fingerprint {
            connectedFingerprint = nil
            connectedTransport = nil
        }
        let cleanState: ConnectionTarget = remainingCount <= 1 ? .auto : .idle
        switch target {
        case .auto:
            target = cleanState
        case .idle:
            target = cleanState
        case let .specific(wanted, fallback):
            if wanted == fingerprint {
                target = cleanState
            } else if fallback == fingerprint {
                target = .specific(fingerprint: wanted, fallbackFingerprint: nil)
            }
        case let .pairNewOverUSB(previous):
            if previous == fingerprint {
                target = .pairNewOverUSB(previousFingerprint: nil)
            }
        }
    }

    /// Evaluates whether an incoming Mac connection (after identity verification) should be accepted.
    public mutating func evaluateIncomingOffer(
        fingerprint: String,
        isTrusted: Bool,
        transport: PeerTransport,
        now: Date = Date()
    ) -> IncomingOfferDecision {
        if isTrusted {
            recordVerifiedObservation(fingerprint: fingerprint, transport: transport, now: now)
        }

        switch target {
        case .auto:
            if !isTrusted {
                return transport == .usb ? .accept : .rejectWithBye("unpaired")
            }
            if let active = connectedFingerprint, active != fingerprint {
                return .rejectWithBye("targeting another Mac")
            }
            return .accept

        case .idle:
            if !isTrusted {
                return .rejectWithBye(transport == .usb ? "waiting for selection" : "unpaired")
            }
            return .rejectWithBye("waiting for selection")

        case let .specific(wanted, _):
            guard isTrusted else {
                return .rejectWithBye("unpaired")
            }
            if fingerprint == wanted {
                return .accept
            }
            return .rejectWithBye("targeting another Mac")

        case .pairNewOverUSB:
            guard transport == .usb else {
                return .rejectWithBye("pairing new Mac over USB-C")
            }
            if isTrusted {
                return .redirectToExistingCard(fingerprint: fingerprint)
            }
            return .accept
        }
    }

    /// Computes non-color-only availability for a paired Mac at `now`.
    public func availability(for fingerprint: String, now: Date = Date()) -> PeerAvailability {
        if connectedFingerprint == fingerprint, let transport = connectedTransport {
            return .connected(transport)
        }
        if let obs = verifiedObservations[fingerprint],
           now.timeIntervalSince(obs.observedAt) <= observationTTL,
           now.timeIntervalSince(obs.observedAt) >= -5.0 {
            return .available(obs.transport)
        }
        return .notDetected
    }
}

/// Formats human-readable disambiguators when two or more paired Macs share the same name.
public enum MacDisplayFormatter {
    public static func shortID(for fingerprint: String) -> String {
        let cleaned = fingerprint.filter { $0.isLetter || $0.isNumber }
        return String(cleaned.suffix(4)).uppercased()
    }

    /// Returns a concise secondary subtitle disambiguator for `peer` among `peers`:
    /// - Unique name: returns trimmed `model` if present, else `nil`.
    /// - Duplicate name: returns `model` if unique among same-named peers; otherwise appends/uses `ID XXXX`.
    public static func disambiguator(
        for peer: TrustStore.TrustedPeer,
        among peers: [TrustStore.TrustedPeer]
    ) -> String? {
        let normalizedName = normalize(peer.name)
        let sameNamed = peers.filter { normalize($0.name) == normalizedName }
        let trimmedModel = peer.model?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanModel = (trimmedModel?.isEmpty == false) ? trimmedModel : nil

        if sameNamed.count <= 1 {
            return cleanModel
        }

        if let cleanModel {
            let matchingModelCount = sameNamed.filter {
                $0.model?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == cleanModel.lowercased()
            }.count
            if matchingModelCount == 1 {
                return cleanModel
            }
            return "\(cleanModel) · ID \(shortID(for: peer.fingerprint))"
        }

        return "ID \(shortID(for: peer.fingerprint))"
    }

    private static func normalize(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
