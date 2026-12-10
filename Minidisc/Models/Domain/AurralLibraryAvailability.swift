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
    let libraryAlbumId: Int?
    let libraryTrackId: Int?
    let durationMs: Int?
    let streamFormat: String?
}

nonisolated enum AurralTrackSource: Sendable {
    case queued(AurralAvailableTrack, albumID: Int, trackID: Int)
    case albumFile(albumID: String, recordingID: String)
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
    private var albumIDsByRecording: [String: String] = [:]
    private var tracksByRecording: [String: AurralAvailableTrack] = [:]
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
        albumIDsByRecording = Dictionary(albums.values.flatMap { album in
            (album.ownedTrackMbids ?? []).map { ($0.lowercased(), album.libraryAlbumId) }
        }, uniquingKeysWith: { first, _ in first })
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
        tracksByRecording = Dictionary(tracks.compactMap { track in
            track.trackMbid.map { ($0.lowercased(), track) }
        }, uniquingKeysWith: { first, _ in first })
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

    func source(for track: AurralArtistCatalog.Track, artist: String) -> AurralTrackSource? {
        let id = track.trackMbid.flatMap { $0.isEmpty ? nil : $0.lowercased() }
        let file = id.flatMap { tracksByRecording[$0] } ?? tracksByTitle[track.title.lowercased()]?.first { file in
            guard id == nil || (file.trackMbid ?? "").isEmpty,
                  file.artist.caseInsensitiveCompare(artist) == .orderedSame else { return false }
            if let albumID = file.albumMbid, let expected = track.albumMbid {
                return albumID.caseInsensitiveCompare(expected) == .orderedSame
            }
            guard let album = file.album, let expected = track.album, !expected.isEmpty else { return false }
            return album.caseInsensitiveCompare(expected) == .orderedSame
        }
        if let file, let albumID = file.libraryAlbumId, let trackID = file.libraryTrackId {
            return .queued(file, albumID: albumID, trackID: trackID)
        }
        if let id {
            if let album = track.albumMbid.flatMap({ albums[$0.lowercased()] }),
               album.ownedTrackMbids?.contains(where: { $0.lowercased() == id }) == true {
                return .albumFile(albumID: album.libraryAlbumId, recordingID: id)
            }
            if let albumID = albumIDsByRecording[id] {
                return .albumFile(albumID: albumID, recordingID: id)
            }
        }
        return nil
    }
}
