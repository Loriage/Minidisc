import Foundation
import Observation

nonisolated struct AurralAlbumMatch: Decodable, Sendable {
    let libraryAlbumId: String
    let status: String
    let managed: Bool
    let ownedTrackMbids: [String]?
}

nonisolated struct AurralAvailableTrack: Decodable, Sendable {
    let trackMbid: String?
    let title: String
    let artist: String
    let album: String?
    let albumMbid: String?
}

@Observable
final class AurralLibraryAvailability {
    private var albums: [String: AurralAlbumMatch] = [:]
    private var recordingIDs: Set<String> = []
    private var playableIDs: Set<String> = []
    private var tracksByTitle: [String: [AurralAvailableTrack]] = [:]

    func loadAlbums(_ ids: [String], client: AurralClient) async {
        guard let matches = try? await client.albumLibraryMatches(ids), !Task.isCancelled else { return }
        updateAlbums(ids, with: matches)
    }

    func updateAlbums(_ ids: [String], with matches: [String: AurralAlbumMatch]) {
        for id in ids {
            let key = id.lowercased()
            albums[key] = matches[key]
        }
        recordingIDs = Set(albums.values.flatMap { ($0.ownedTrackMbids ?? []).map { $0.lowercased() } })
    }

    func updateTracks(_ tracks: [AurralAvailableTrack]) {
        tracksByTitle = Dictionary(grouping: tracks) { $0.title.lowercased() }
        playableIDs = Set(tracks.compactMap { $0.trackMbid?.lowercased() })
    }

    var hasArtistTracks: Bool { !tracksByTitle.isEmpty }

    func albumIsAvailable(_ id: String) -> Bool? {
        albums[id.lowercased()].map { $0.status == "available" }
    }

    func hasTrack(_ track: AurralArtistCatalog.Track, artist: String) -> Bool {
        let id = track.trackMbid.flatMap { $0.isEmpty ? nil : $0.lowercased() }
        if let id, recordingIDs.contains(id) || playableIDs.contains(id) { return true }
        return tracksByTitle[track.title.lowercased()]?.contains { file in
            guard id == nil || (file.trackMbid ?? "").isEmpty,
                  file.artist.caseInsensitiveCompare(artist) == .orderedSame else { return false }
            if let albumID = file.albumMbid, let expected = track.albumMbid {
                return albumID.caseInsensitiveCompare(expected) == .orderedSame
            }
            guard let album = file.album, let expected = track.album, !expected.isEmpty else { return false }
            return album.caseInsensitiveCompare(expected) == .orderedSame
        } == true
    }
}
