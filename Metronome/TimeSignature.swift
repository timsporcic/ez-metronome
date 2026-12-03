/// Time signatures the metronome can count.
///
/// Every click is one beat of the signature: a quarter note in x/4 signatures
/// and an eighth note in x/8 signatures. The tempo display therefore always
/// shows clicks per minute.
nonisolated enum TimeSignature: String, CaseIterable {
    case twoFour = "2/4"
    case threeFour = "3/4"
    case fourFour = "4/4"
    case fiveFour = "5/4"
    case sixEight = "6/8"
    case sevenEight = "7/8"
    case nineEight = "9/8"
    case twelveEight = "12/8"

    /// Label used in menus, such as "6/8".
    var title: String {
        rawValue
    }

    /// Number of clicks in one bar, the upper number of the signature.
    var beatsPerBar: Int {
        switch self {
        case .twoFour: 2
        case .threeFour: 3
        case .fourFour: 4
        case .fiveFour: 5
        case .sixEight: 6
        case .sevenEight: 7
        case .nineEight: 9
        case .twelveEight: 12
        }
    }

    /// Note value that receives one click, the lower number of the signature.
    var noteValue: Int {
        switch self {
        case .twoFour, .threeFour, .fourFour, .fiveFour: 4
        case .sixEight, .sevenEight, .nineEight, .twelveEight: 8
        }
    }

    /// Number of clicks in each accent group.
    ///
    /// Compound signatures (6/8, 9/8 and 12/8) are felt in groups of three
    /// eighth notes. Every other signature forms a single group per bar.
    var groupSize: Int {
        switch self {
        case .sixEight, .nineEight, .twelveEight: 3
        default: beatsPerBar
        }
    }

    /// Returns the accent level of a beat.
    ///
    /// - Parameter beat: Zero-based beat position within the bar.
    /// - Returns: `.downbeat` for beat one, `.groupStart` for the first beat of
    ///   every later group, and `.regular` for all other beats.
    func accent(forBeat beat: Int) -> BeatAccent {
        if beat == 0 {
            return .downbeat
        }

        return beat % groupSize == 0 ? .groupStart : .regular
    }
}

/// Emphasis given to a single click within a bar.
nonisolated enum BeatAccent {
    /// Beat one of the bar.
    case downbeat

    /// First beat of a later three-beat group in a compound signature.
    case groupStart

    /// Any other beat.
    case regular
}
