/// Silent Route core: the data model, link parser and config generators.
///
/// Everything in this module is pure — no files, no network, no processes —
/// so the code that decides what goes where can be tested exhaustively.
public enum VPNCore {
    /// The sing-box release the generated configs are written for.
    /// Must match `singbox.pin`.
    public static let singBoxVersion = "1.13.16"

    /// sha256 of the extracted sing-box binary per architecture (`uname -m`
    /// naming). Must match `singbox.pin`; the helper refuses any other binary.
    public static let singBoxSHA256: [String: String] = [
        "arm64": "f073b39e01eba314fcf18830646851fb75394956e57b7b3c824968b79d83f656",
        "x86_64": "aaf9dd105855c243b835465625241e06a81b8c377350e5c88250021b16c6e911",
    ]

    /// The Xray release next to sing-box (`XrayConfig`). Must match
    /// `xray.pin`.
    public static let xrayVersion = "26.11.9"

    /// sha256 of the extracted Xray binary per architecture, as for
    /// sing-box. Must match `xray.pin`.
    public static let xraySHA256: [String: String] = [
        "arm64": "1b2d5ebe3a4c332203db24b81a052c6d6688a7f80705090f031b7416013ee1b2",
        "x86_64": "e0421c5877c4819f672b5bc56e553502a4e14efcc17ec88691240a5d7f52cc31",
    ]
}
