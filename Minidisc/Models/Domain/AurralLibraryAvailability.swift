import Foundation
import Observation

nonisolated struct AurralAlbumMatch: Decodable, Sendable {
    let libraryAlbumId: String
    let status: String
    let managed: Bool
    let ownedTrackMbids: [String]?
    let monitored: Bool?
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
    struct Monitoring {
        let libraryID: String
        let monitored: Bool
    }

    private var albums: [String: AurralAlbumMatch] = [:]
    private var monitoring: [String: Monitoring] = [:]
    @ObservationIgnored private var monitoringRevision = 0
    private var recordingIDs: Set<String> = []
    private var playableIDs: Set<String> = []
    private var tracksByTitle: [String: [AurralAvailableTrack]] = [:]

    func loadAlbums(_ ids: [String], client: AurralClient) async {
        let revision = monitoringRevision
        guard let matches = try? await client.albumLibraryMatches(ids), !Task.isCancelled else { return }
        for id in ids {
            let key = id.lowercased()
            let match = matches[key]
            albums[key] = match
            if revision == monitoringRevision || monitoring[key] == nil {
                monitoring[key] = match.flatMap { album in
                    album.monitored.map { Monitoring(libraryID: album.libraryAlbumId, monitored: $0) }
                }
            }
        }
        recordingIDs = Set(albums.values.flatMap { ($0.ownedTrackMbids ?? []).map { $0.lowercased() } })
    }

    func albumMonitoring(releaseID: String?, libraryAlbum: AurralLibraryAlbum?) -> Monitoring? {
        if let releaseID, let state = monitoring[releaseID.lowercased()] { return state }
        guard let libraryAlbum, let monitored = libraryAlbum.monitored else { return nil }
        return Monitoring(libraryID: libraryAlbum.id, monitored: monitored)
    }

    func didSetMonitoring(_ enabled: Bool, libraryID: String, releaseID: String?) {
        monitoringRevision += 1
        if let releaseID {
            monitoring[releaseID.lowercased()] = Monitoring(libraryID: libraryID, monitored: enabled)
        }
    }

    func updateTracks(_ tracks: [AurralAvailableTrack]) {
        tracksByTitle = Dictionary(grouping: tracks) { $0.title.lowercased() }
        playableIDs = Set(tracks.compactMap { $0.trackMbid?.lowercased() })
    }

    func monitoredCount(for releases: [AurralArtistDiscography.Entry]) -> Int {
        releases.count { albumMonitoring(releaseID: $0.releaseID, libraryAlbum: $0.album)?.monitored == true }
    }

    func albumIsAvailable(_ id: String) -> Bool? {
        albums[id.lowercased()].map { $0.status == "available" }
    }

    func releaseIsComplete(releaseID: String?, album: AurralLibraryAlbum?) -> Bool {
        if let album, album.statistics?.trackCount != nil || album.trackListComplete == false || album.available == false {
            return album.isComplete
        }
        return releaseID.flatMap(albumIsAvailable) ?? false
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
