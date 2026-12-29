import AVFoundation

/// A minute of nothing: a real movie with a single black picture of 64x64, made with `AVAssetWriter`.
///
/// `Composer` draws photos itself, but a composition only lasts as long as there is something in it. While a photo is
/// shown, this movie takes up the time.
enum BlankMovie {
    static func track() async throws -> (asset: AVURLAsset, track: AVAssetTrack) {
        guard let data = Data(base64Encoded: contents, options: .ignoreUnknownCharacters) else { throw ClipProblem.unreadable }
        let url = FileManager.default.temporaryDirectory.appending(path: "com.minhtu2501.video-editor.blank.mov")
        if try !FileManager.default.fileExists(atPath: url.path) || Data(contentsOf: url) != data {
            try data.write(to: url, options: .atomic)
        }
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw ClipProblem.unreadable }
        return (asset, track)
    }

    private static let contents = """
    AAAAFGZ0eXBxdCAgAAAAAHF0ICAAAAAId2lkZQAAAIdtZGF0AAAANQYFLUdWStxcTEM/lO/FETzRQ6gBAAADAAEDAAADAAECAAHmAAsAAAMAAAMAAtB4
    DAORRwGAAAAAQiW4IB/eCOVM/4LMHptQ27MV46J60AESjwz+e+/xknhbgLhfiBe3ZzNq8Pp4KExAyQYAABeUCv/4Bkwj6JOGkJe34QAAAxNtb292AAAA
    bG12aGQAAAAA51joR+dY6EcAAAJYAACMoAABAAABAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAACAAACn3RyYWsAAABcdGtoZAAAAA/nWOhH51joRwAAAAEAAAAAAACMoAAAAAAAAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAA
    AAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAQAAAAEAAAAAAAER0YXB0AAAAFGNsZWYAAAAAAEAAAABAAAAAAAAUcHJvZgAAAAAAQAAAAEAAAAAAABRlbm9m
    AAAAAABAAAAAQAAAAAAAJGVkdHMAAAAcZWxzdAAAAAAAAAABAACMoAAAAAAAAQAAAAAB021kaWEAAAAgbWRoZAAAAADnWOhH51joRwAAAlgAAAAoVcQA
    AAAAADFoZGxyAAAAAG1obHJ2aWRlYXBwbAAAAAAAAAAAEENvcmUgTWVkaWEgVmlkZW8AAAF6bWluZgAAABR2bWhkAAAAAQBAgACAAIAAAAAAOGhkbHIA
    AAAAZGhscmFsaXNhcHBsAAAAAAAAAAAXQ29yZSBNZWRpYSBEYXRhIEhhbmRsZXIAAAAkZGluZgAAABxkcmVmAAAAAAAAAAEAAAAMYWxpcwAAAAEAAAEC
    c3RibAAAAJFzdHNkAAAAAAAAAAEAAACBYXZjMQAAAAAAAAABAAAAAAAAAAAAAAIAAAACAABAAEAASAAAAEgAAAAAAAAAAQVILjI2NAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAABj//wAAACdhdmNDAWQAC//hAAwnZAALrFZQw3gQYRQBAAQo7jyw/fj4AAAAAAAAAAAYc3R0cwAAAAAAAAABAAAAAQAAACgA
    AAANc2R0cAAAAAAgAAAAHHN0c2MAAAAAAAAAAQAAAAEAAAABAAAAAQAAABRzdHN6AAAAAAAAAH8AAAABAAAAFHN0Y28AAAAAAAAAAQAAACQ=
    """
}
