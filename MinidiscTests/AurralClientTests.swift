import Foundation
import Testing
@testable import Minidisc

@Suite("Aurral requests and Flows")
struct AurralClientTests {
    private func client(account: Bool = false) -> AurralClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AurralProtocol.self]
        return AurralClient(baseURL: URL(string: "https://music.invalid/aurral")!,
                            credential: account ? .account(username: "user", password: "example") : .apiKey("personal"),
                            session: URLSession(configuration: config))
    }

    @Test func catalogRequestsUseTheRightMusicBrainzIdentifiers() async throws {
        let client = client(account: true)
        let user = try await client.user()
        #expect(user.canRequestAlbums && user.canRequestArtists)
        #expect(!user.canAccessPlaylists)
        for kind in [AurralSearchItem.Kind.album, .artist] {
            let results = try await client.search("A & B", kind: kind)
            try await client.request(#require(results.first))
        }
    }

    @Test func activityOnlyIncludesJobsAwaitingReview() async throws {
        let client = client()
        let jobs = try await client.reviewJobs()
        let items = AurralActivityItem.group(jobs)
        #expect(items.count == 1)
        let album = try #require(items.first { $0.title == "Woman From Tokyo" })
        #expect(album.jobs.map(\.id) == ["review-1", "review-2"])
        try await client.resolve(album.jobs[0], action: .approve)
        try await client.resolve(album.jobs[1], action: .deny)
    }

    @Test func historyUsesServerGroupingAndCompletionDates() async throws {
        let api = client()
        let page = try await api.history(limit: 2)
        #expect(page.total == 3)
        #expect(page.items.map(\.displayTitle) == ["Future Present Past", "Poison Ivy"])
        let album = try #require(page.items.first)
        #expect(album.displaySubtitle == "The Strokes")
        let completed = try Date("2026-01-02T03:04:05Z", strategy: .iso8601)
        #expect(album.date == completed)
        let track = try #require(page.items.last)
        #expect(track.status == "failed")
        #expect(track.date != nil)
        let next = try await api.history(offset: page.items.count, limit: 2)
        #expect(next.items.map(\.displayTitle) == ["Created a playlist"])
        #expect(next.items.first?.date == nil)
    }

    @Test func discoverShelvesUseProviderIdentityAndWebOrdering() async throws {
        let api = client()
        let personal = try await api.madeForYouPlaylists()
        #expect(personal.map(\.playlistID) == ["new-to-you", "blend-weekly", "new-releases", "daily"])
        let editorial = try await api.playlistShelf()
        #expect(editorial.forYou.map(\.name) == ["Rock"])
        #expect(editorial.browse.map(\.name) == ["Workout", "Nineties"])
        let community = try #require(try await api.communityPlaylists().first)
        #expect(community.id != editorial.forYou.first?.id)
        #expect(community.curator == "@ember" && community.trackCount == 35)
        let detail = try await api.browsePlaylist(community)
        #expect(detail.tracks.first?.trackName == "Sunlight")
        #expect(detail.libraryPlaylistId == nil)
        #expect(try await api.saveBrowsePlaylist(community) == "saved")
    }

    @Test func playlistPlaybackUsesSavedIDAndOnlyCompleteTracksInServerOrder() async throws {
        let api = client()
        let playlist = try #require(try await api.communityPlaylists().first)
        let id = try await api.saveBrowsePlaylist(playlist)
        let queue = try await api.playbackQueue(playlistID: id)
        #expect(queue.startIndex == 0)
        #expect(queue.tracks.map(\.title) == ["Sunlight", "Moonlight", "Sunlight"])
        let first = try #require(queue.tracks.first)
        #expect(first.artist == "Artist" && first.albumName == "Day" && first.duration == 213)
        #expect(first.audioFormat == "FLAC")
        let cover = try #require(first.coverArtId)
        #expect(await api.artwork(forPlaybackID: cover) == Data("playlist-cover".utf8))
        let restored = try JSONDecoder().decode(DisplayableSong.self, from: JSONEncoder().encode(first))
        let file = try #require(restored.aurralFile)
        #expect(file == first.aurralFile)
        #expect(file.albumKey == nil)
        let stream = try await api.stream(for: file)
        #expect(stream.url.path == "/aurral/api/playlists/stream/lib:42")
        #expect(stream.url.query == nil)
        #expect(stream.customHeaders.first { $0.key.lowercased() == "x-api-key" }?.value == "personal")
        let account = client(account: true)
        await #expect(throws: URLError.self) { try await account.stream(for: file) }
        await #expect(throws: AurralNoPlayableTracks.self) { try await api.playbackQueue(playlistID: "downloading") }
    }

    @Test func playbackRestoresPrePlaylistAlbumAndRecordingReferences() async throws {
        let api = client()
        for route in ["file-stream", "stream"] {
            let field = route == "stream" ? #","route":"stream""# : ""
            let json = #"{"scope":"\#(api.playbackScope)","albumID":61,"trackID":5\#(field)}"#
            let file = try JSONDecoder().decode(AurralFileReference.self, from: Data(json.utf8))
            let stream = try await api.stream(for: file)
            #expect(stream.url.path == "/aurral/api/library/\(route)/61/5")
        }
    }

    @Test func flowLifecyclePreservesUneditedRules() async throws {
        let client = client()
        let user = try await client.user()
        #expect(user.canAccessPlaylists && !user.canRequestArtists)
        let templates = try await client.templates()
        #expect(templates.map(\.id) == ["weekly"])
        #expect(templates.first?.artworkUrl == "/api/playlists/flow-templates/weekly/cover")
        try await client.createFlow(name: "Morning", templateID: "weekly")
        let flows = try await client.flows()
        let flow = try #require(flows.first)
        #expect(flow.scheduleTime == "06:30")
        #expect(flow.discoverPresetId == "weekly")
        #expect(flow.artworkRevision == 3)
        try await client.editFlow(id: flow.id, changes: .init(name: "Evening", size: 15, scheduleDays: [0, 4], scheduleTime: "18:30"))
        try await client.setEnabled(true, id: flow.id)
        try await client.generateFlow(id: flow.id)
        try await client.deleteFlow(id: flow.id)
    }

    @Test func libraryOpensAlbumsUsingTheInstanceArtistID() async throws {
        let client = client()
        let artists = try await client.artists()
        let artist = try #require(artists.first)
        #expect(artist.statistics?.albumCount == 2)
        #expect(artist.monitored == true)
        let albums = try await client.albums(for: artist.id)
        #expect(albums.first?.albumName == "Release")
        #expect(albums.first?.trackProgress == "7/9")
        #expect(albums.last?.trackProgress == nil)
        #expect(try await client.serverVersion() == "3.2.0")
    }

    @Test func artistActionsResolveIdentityAndPreserveFiles() async throws {
        let client = client()
        let user = try await client.user()
        #expect(!user.canChangeMonitoring && !user.canDeleteArtist)
        #expect(try await client.libraryArtist(mbid: "absent") == nil)
        let artist = try await client.addArtist(mbid: "a", name: "Artist")
        let existing = try #require(try await client.libraryArtist(mbid: "a"))
        #expect(artist.id == existing.id)
        let releases = try await client.missingReleases(mbid: "a", artistID: existing.id)
        #expect(releases.map(\.id) == ["rg"])
        try await client.requestAlbum(id: "rg", title: "Album", artistMbid: "a", artistName: "Artist")
        try await client.setAlbumMonitoring(false, id: "9")
        #expect(try await client.deleteArtist(existing).remains == true)
    }

    @Test func monitoringPreviewsBeforeSavingAndRestoresExclusions() async throws {
        let client = client()
        var draft = try await client.monitoring(mbid: "a")
        draft.monitored = true
        draft.useDefault = false
        draft.rules = draft.defaultRules
        draft.rules?.latestCount = 3
        let plan = try await client.previewMonitoring(draft, mbid: "a")
        #expect(plan.releases?.first?.title == "Planned album")
        #expect(plan.skipped?.first?.reason == "complete")
        let exclusions = try await client.exclusions(mbid: "a")
        try await client.allowAgain(try #require(exclusions.first))
        try await client.saveMonitoring(draft, mbid: "a")
        draft.monitored = false
        try await client.saveMonitoring(draft, mbid: "a")
    }

    @Test func monitoringFromTheCatalogAddsTheArtistWithServerDefaults() async throws {
        let api = client()
        let artist = try await api.addArtist(mbid: "new-artist", name: "New Artist", monitor: true)
        #expect(artist.monitored == true)
        let existing = try await api.addArtist(mbid: "a", name: "Artist", monitor: true)
        #expect(existing.monitored == true)
    }

    @Test func quickMonitoringUsesServerDefaultsAndLeavesAnActiveArtistAlone() async throws {
        let api = client()
        try await api.setArtistMonitoring(true, mbid: "a")
        try await api.setArtistMonitoring(true, mbid: "already-monitored")
        try await api.setArtistMonitoring(false, mbid: "already-monitored")
    }

    @Test func artistCatalogIncludesReleasesWithoutLibraryAlbums() async throws {
        let client = client()
        let catalog = try await client.artistCatalog(mbid: "catalog", name: "Artist")
        #expect(catalog.releases(in: .albums).map(\.title) == ["Studio"])
        #expect(catalog.releases(in: .singles).map(\.title) == ["EP"])
        #expect(catalog.releases(in: .compilations).map(\.title) == ["Compilation"])
        #expect(catalog.topTracks.first?.title == "Song")
        #expect(catalog.similar.first?.name == "Related")
        #expect(!catalog.isEmpty)
        #expect(try await client.artistPlaylists(mbid: "catalog", name: "Artist").first?.name == "Mix")
        let page = try await client.moreAppearances(mbid: "catalog", excluding: ["first"])
        #expect(page.items.map(\.title) == ["Collaboration"])
        #expect(!page.hasMore)
    }

    @Test func libraryArtworkUsesLibraryIDsEvenWithoutAnArtistMBID() async throws {
        let api = client()
        let artist = try JSONDecoder().decode(AurralArtist.self, from: Data(#"{"id":"812","artistName":"The Toxic Avenger & Greg Kozo","images":[]}"#.utf8))
        #expect(artist.mbid == nil)
        #expect(try await api.libraryArtistCover(artist.id) == Data("artist-cover".utf8))
        #expect(try await api.albumCover("1520") == Data("album-cover".utf8))
        #expect(try await api.albumCover("legacy") == Data("fallback-cover".utf8))
    }

    @Test func discographyGroupsLibraryReleasesAndCountsMonitoringSeparatelyFromCompleteFiles() async throws {
        let api = client()
        let artist = AurralArtist(id: "812", mbid: nil, artistName: "Duo", monitored: false, statistics: nil, images: nil)
        let albums = try await api.discographyAlbums(for: artist)
        #expect(albums.count == 3)
        let catalog = try JSONDecoder().decode(AurralArtistCatalog.self, from: Data(#"{"id":"a","release-groups":[{"id":"00000000-0000-4000-8000-000000000002","title":"This Is What We Do","primary-type":"Album"}],"appears-on-release-groups":[],"topTracks":[],"similar":[],"genres":[]}"#.utf8))
        for source in [nil, catalog] {
            let discography = AurralArtistDiscography(catalog: source, library: albums)
            let records = try #require(discography.sections[.albums])
            let singles = try #require(discography.sections[.singles])
            #expect(records.count == 2)
            #expect(singles.count == 1)
            #expect(singles.first?.album?.albumName == "This Is What We Do")
            #expect(singles.first?.album?.releaseType?.lowercased() == "ep")
            let status = AurralLibraryAvailability()
            #expect(status.monitoredCount(for: records) == 1)
            #expect(status.monitoredCount(for: singles) == 1)
            status.didSetMonitoring(false, libraryID: "2", releaseID: "00000000-0000-4000-8000-000000000002")
            #expect(status.monitoredCount(for: singles) == 0)
        }
    }

    @Test func requestLabelUsesAurralReleaseType() {
        #expect(AurralReleaseGroup.requestTitle(for: "Single").key == "Request single")
        #expect(AurralReleaseGroup.requestTitle(for: " ep ").key == "Request EP")
        for type in ["Album", "Other", nil] {
            #expect(AurralReleaseGroup.requestTitle(for: type).key == "Request album")
        }
    }

    @Test func artistWithOnlyBioAndLinksHasNoVisibleSections() throws {
        let json = #"{"id":"a","release-groups":[],"appears-on-release-groups":[],"topTracks":[],"similar":[],"genres":[],"bio":"Artist biography","links":[{"target":"https://artist.example"}]}"#
        let catalog = try JSONDecoder().decode(AurralArtistCatalog.self, from: Data(json.utf8))
        #expect(catalog.isEmpty)
    }

    @Test func catalogAlbumLoadsItsTracksAndRequestsTheCreditedArtist() async throws {
        let api = client()
        let album = try await api.releaseGroup(id: "soundtrack")
        let rows = try await api.albumTracks(for: .catalog(id: album.id, title: nil, cover: nil))
        #expect(rows.map(\.title) == ["Opening", "Closing"])
        #expect(rows.map(\.discNumber) == [1, 2])
        #expect(rows.first?.length == 61000 && rows.last?.length == nil)
        #expect(try await api.albumRequestState(releaseID: album.id) == .canRequest)
        let credit = try #require(album.credits?.first)
        try await api.requestAlbum(id: album.id, title: album.title,
                                   artistMbid: try #require(credit.artist?.id), artistName: try #require(credit.name))
    }

    @Test func catalogBookmarkCreatesAMissingReleaseAndCanThenTurnItOff() async throws {
        let api = client()
        let album = AurralAlbumSource.catalog(id: "soundtrack", title: "Soundtrack", cover: nil)
        let availability = AurralLibraryAvailability()
        await availability.loadAlbums(["soundtrack"], client: api)
        #expect(availability.albumMonitoring(releaseID: album.releaseID, libraryAlbum: nil) == nil)

        let id = try await api.monitorCatalogAlbum(album)
        #expect(id == "241")
        availability.didSetMonitoring(true, libraryID: id, releaseID: album.releaseID)
        let state = try #require(availability.albumMonitoring(releaseID: album.releaseID, libraryAlbum: nil))
        #expect(state.monitored)
        #expect(availability.albumIsAvailable("soundtrack") != true)
        try await api.setAlbumMonitoring(false, id: state.libraryID)
        availability.didSetMonitoring(false, libraryID: id, releaseID: album.releaseID)
        #expect(availability.albumMonitoring(releaseID: album.releaseID, libraryAlbum: nil)?.monitored == false)
    }

    @Test func catalogBookmarkReusesLibraryAlbumOnAnotherArtistsPage() async throws {
        let api = client()
        let album = AurralAlbumSource.catalog(id: "pending", title: "Compilation", cover: nil)
        #expect(try await api.monitorCatalogAlbum(album) == "77")
    }

    @Test func libraryAlbumUsesItsLocalIDAndChecksExistingDownloads() async throws {
        let api = client()
        let album = try #require(try await api.albums(for: "52").first)
        let source = AurralAlbumSource.library(album)
        #expect(source.libraryAlbum?.id == "9")
        #expect(try await api.albumTracks(for: source).first?.title == "Local track")
        #expect(try await api.albumRequestState(releaseID: "present") == .inLibrary(albumID: "9"))
        #expect(try await api.albumRequestState(releaseID: "pending") == .requested)
    }

    @Test func albumPlaybackUsesLibraryFilesInDiscOrder() async throws {
        let api = client()
        let queue = try await api.playbackQueue(albumID: "61", title: "Double album", artist: "Band", metadata: [])
        #expect(queue.startIndex == 0)
        #expect(queue.tracks.map(\.title) == ["Opening", "Closing"])
        let first = try #require(queue.tracks.first)
        #expect(first.duration == 61)
        #expect(first.artist == "Band")
        let reference = try #require(first.aurralFile)
        let stream = try await api.stream(for: reference)
        #expect(stream.url.path == "/aurral/api/library/file-stream/61/5")
        #expect(stream.url.query == nil)
        #expect(stream.customHeaders.first { $0.key.lowercased() == "x-api-key" }?.value == "personal")
        let restored = try JSONDecoder().decode(DisplayableSong.self, from: JSONEncoder().encode(first))
        #expect(restored.aurralFile == reference)
        let account = client(account: true)
        await #expect(throws: URLError.self) { try await account.stream(for: reference) }
        let accountFile = AurralFileReference(scope: account.playbackScope, albumID: 61, trackID: 5)
        let accountStream = try await account.stream(for: accountFile)
        #expect(accountStream.customHeaders["Authorization"] == "Bearer session")
    }

    @Test func artistBadgesReflectAvailableFilesIndependentlyOfMonitoring() async throws {
        let api = client()
        let availability = AurralLibraryAvailability()
        await availability.loadAlbums(["PRESENT", "present", "pending", "absent"], client: api)
        availability.updateTracks(try await api.availableTracks(forArtist: "strokes"))
        #expect(availability.albumIsAvailable("Present") == true)
        let partialAlbum = try #require(try await api.albums(for: "52").first)
        #expect(!availability.releaseIsComplete(releaseID: "present", album: partialAlbum))
        #expect(availability.albumIsAvailable("pending") == false)
        #expect(availability.albumIsAvailable("absent") == nil)

        func song(_ recordingID: String?, _ album: String = "Angles") -> AurralArtistCatalog.Track {
            .init(id: "song", title: "Machu Picchu", album: album, albumMbid: nil,
                  trackMbid: recordingID, artworkUrl: nil, durationMS: nil)
        }
        for (recording, path) in [("PARTIAL-TRACK", "file-stream/77/53"), ("queue-track", "stream/61/20")] {
            let track = song(recording)
            let source = try #require(availability.source(for: track, artist: "The Strokes"))
            let queue = try await api.playbackQueue(for: track, artist: "The Strokes", source: source)
            #expect(queue.tracks.map(\.title) == ["Machu Picchu"])
            let reference = try #require(queue.tracks.first?.aurralFile)
            let stream = try await api.stream(for: reference)
            #expect(stream.url.path == "/aurral/api/library/\(path)")
        }
        #expect(availability.source(for: song(nil), artist: "The Strokes") != nil)
        #expect(availability.source(for: song("different-recording"), artist: "The Strokes") == nil)
        #expect(availability.source(for: song(nil, "Live"), artist: "The Strokes") == nil)
        #expect(availability.source(for: song(nil), artist: "Different artist") == nil)
    }

    @Test func largeDiscographiesLookUpEveryReleaseWithinTheBatchLimit() async throws {
        let ids = (0...100).map { String(format: "release-%03d", $0) }
        let matches = try await client().albumLibraryMatches(ids + [ids[0].uppercased(), ""])
        #expect(Set(matches.keys) == Set(ids))
    }

    @Test func deniedRequestSurfacesTheServerMessage() async throws {
        do {
            try await client().deleteFlow(id: "other")
            Issue.record("Deletion should require access")
        } catch {
            #expect(error.localizedDescription == "Flow not found")
        }
    }
}

private nonisolated final class AurralProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private func payload() -> NSDictionary {
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while true {
                let read = stream.read(&buffer, maxLength: buffer.count)
                guard read > 0 else { break }
                data.append(buffer, count: read)
            }
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? NSDictionary ?? [:]
    }

    private func fixture(url: URL) -> (Int, String) {
        let path = url.path
        let method = request.httpMethod ?? ""
        let body = payload()
        if path == "/aurral/api/auth/login", method == "POST", body == ["username": "user", "password": "example"] {
            return (200, #"{"token":"session","user":{"role":"user","permissions":{"addArtist":true,"addAlbum":true}}}"#)
        }
        guard request.value(forHTTPHeaderField: "Authorization") == "Bearer session"
                || request.value(forHTTPHeaderField: "X-Api-Key") == "personal" else { return (401, "{}") }
        switch (method, path) {
        case ("GET", "/aurral/api/library") where url.query?.contains("artistId=812") == true && url.query?.contains("availableOnly=false") == true:
            if URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "page" })?.value == "1" {
                return (200, #"""
                {"hasMore":true,"items":[
                    {"id":1,"artistId":812,"title":"Alone Together","metadata":{"albumType":"Album"},"trackCount":14,"availableTrackCount":14,"monitored":false},
                    {"id":2,"artistId":812,"title":"This Is What We Do","releaseGroupMbid":"00000000-0000-4000-8000-000000000002","metadata":{"tags":{"releasetype":["ep"]}},"trackCount":6,"availableTrackCount":6,"monitored":true}]}
                """#)
            }
            return (200, #"""
            {"hasMore":false,"items":[
                {"id":3,"artistId":812,"title":"Modular Session #4","metadata":{"releaseType":"Album"},"trackCount":6,"availableTrackCount":5,"monitored":true},
                {"id":4,"artistId":7,"title":"Guest credit","monitored":true}]}
            """#)
        case ("GET", "/aurral/api/library/artists/812/cover") where request.value(forHTTPHeaderField: "Accept") == "image/*":
            return (200, "artist-cover")
        case ("GET", "/aurral/api/library/albums/1520/cover") where request.value(forHTTPHeaderField: "Accept") == "image/*":
            return (200, "album-cover")
        case ("GET", "/aurral/api/library/albums/legacy/cover"):
            return (404, #"{"error":"Artwork not found"}"#)
        case ("GET", "/aurral/api/library/artwork/album/legacy") where url.query == "w=180":
            return (200, "fallback-cover")
        case ("GET", "/aurral/api/artists/release-group/soundtrack"):
            return (200, #"{"id":"soundtrack","title":"Soundtrack","artist-credit":[{"name":"Various Artists","artist":{"id":"various"}}]}"#)
        case ("GET", "/aurral/api/artists/release-group/soundtrack/tracks"):
            return (200, #"[{"title":"Opening","trackNumber":1,"discNumber":1,"length":61000},{"title":"Closing","trackNumber":1,"discNumber":2}]"#)
        case ("GET", "/aurral/api/library/tracks") where url.query == "albumId=61":
            return (200, #"""
            [{"title":"Closing","discNumber":2,"streamPath":"/library/file-stream/61/2"},
             {"title":"Opening","discNumber":1,"length":61000,"streamPath":"/library/file-stream/61/5"},
             {"title":"Unavailable","discNumber":1},
             {"title":"Other album","streamPath":"/library/file-stream/77/5"}]
            """#)
        case ("GET", "/aurral/api/library/tracks") where url.query == "albumId=9":
            return (200, #"[{"id":"23","title":"Local track","trackNumber":1,"discNumber":1}]"#)
        case ("GET", "/aurral/api/library/tracks") where url.query == "albumId=77":
            return (200, #"[{"title":"Other recording","mbid":"other","streamPath":"/library/file-stream/77/52"},{"title":"Machu Picchu","mbid":"partial-track","streamPath":"/library/file-stream/77/53"}]"#)
        case ("GET", "/aurral/api/library/artists/strokes/queue"):
            return (200, #"{"tracks":[{"title":"Machu Picchu","artist":"The Strokes","album":"Angles","trackMbid":"queue-track","libraryAlbumId":61,"libraryTrackId":20,"durationMs":209000}]}"#)
        case ("POST", "/aurral/api/library/albums/lookup/batch"):
            switch body["mbids"] as? [String] {
            case ["absent", "pending", "present"]:
                return (200, #"{"present":{"libraryAlbumId":"9","managed":false,"status":"available"},"pending":{"libraryAlbumId":"77","managed":true,"status":"partial","ownedTrackMbids":["partial-track"]}}"#)
            case let ids? where !ids.isEmpty && ids.count <= 100 && Set(ids).count == ids.count
                && ids.allSatisfy({ $0.hasPrefix("release-") }):
                let albums = Dictionary(uniqueKeysWithValues: ids.map {
                    ($0, ["libraryAlbumId": $0, "managed": false, "status": "available"] as [String: Any])
                })
                let json = try? JSONSerialization.data(withJSONObject: albums)
                return (200, json.flatMap { String(data: $0, encoding: .utf8) } ?? "{}")
            case ["soundtrack"]: return (200, "{}")
            case ["present"]: return (200, #"{"present":{"libraryAlbumId":"9","managed":false,"status":"available"}}"#)
            case ["pending"]: return (200, #"{"pending":{"libraryAlbumId":"77","managed":true,"status":"partial"}}"#)
            default: break
            }
        case ("GET", "/aurral/api/library/albums/77/status"):
            return (200, #"{"status":"downloading"}"#)
        case ("POST", "/aurral/api/library/albums/request") where body == ["albumMbid":"soundtrack","albumName":"Soundtrack","artistMbid":"various","artistName":"Various Artists"]:
            return (201, #"{"album":{"id":"241","monitored":true}}"#)
        case ("PUT", "/aurral/api/library/albums/241") where body == ["monitored":false]: return (200, "{}")
        case ("PUT", "/aurral/api/library/albums/77") where body == ["monitored":true]: return (200, "{}")
        case ("GET", "/aurral/api/library/artists"):
            return (200, #"[{"id":"52","artistName":"Artist","monitored":true,"statistics":{"albumCount":2}}]"#)
        case ("GET", "/aurral/api/library/albums") where url.query == "artistId=52":
            return (200, #"[{"id":"9","albumName":"Release","releaseGroupMbid":"present","statistics":{"trackFileCount":7,"trackCount":9}},{"id":"10","albumName":"Unknown tracks"}]"#)
        case ("GET", "/aurral/api/health/bootstrap"):
            return (200, #"{"appVersion":"3.2.0"}"#)
        case ("GET", "/aurral/api/auth/me") where request.value(forHTTPHeaderField: "X-Api-Key") == "personal":
            return (200, #"{"user":{"role":"user","permissions":{"accessPlaylists":true,"addArtist":false}}}"#)
        case ("GET", "/aurral/api/search"):
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard items.contains(.init(name: "q", value: "A & B")) else { break }
            if items.contains(.init(name: "scope", value: "artist")) {
                return (200, #"{"items":[{"type":"artist","id":"a","name":"Artist","inLibrary":false}]}"#)
            }
            if items.contains(.init(name: "scope", value: "album")) {
                return (200, #"{"items":[{"type":"album","id":"rg","title":"Album","artistName":"Artist","artistMbid":"a","inLibrary":false}]}"#)
            }
        case ("POST", "/aurral/api/library/artists") where body == ["foreignArtistId":"a","artistName":"Artist"]:
            return (201, #"{"artist":{"id":"52","mbid":"a","artistName":"Artist"}}"#)
        case ("POST", "/aurral/api/library/artists") where body == ["foreignArtistId":"new-artist", "artistName":"New Artist", "monitoring":["monitored":true, "useDefault":true]]:
            return (201, #"{"artist":{"id":"55","mbid":"new-artist","artistName":"New Artist","monitored":true}}"#)
        case ("POST", "/aurral/api/library/artists") where body == ["foreignArtistId":"a", "artistName":"Artist", "monitoring":["monitored":true, "useDefault":true]]:
            return (200, #"{"artist":{"id":"52","mbid":"a","artistName":"Artist","monitored":false}}"#)
        case ("GET", "/aurral/api/library/artists/absent"): return (404, "{}")
        case ("GET", "/aurral/api/library/artists/a"): return (200, #"{"id":"52","mbid":"a","artistName":"Artist"}"#)
        case ("GET", "/aurral/api/artists/catalog") where url.query?.contains("appearsOnLimit=24") == true:
            return (200, """
            {"id":"catalog","release-groups":[
                {"id":"1","title":"Studio","primary-type":"Album"},
                {"id":"2","title":"EP","primary-type":"EP"},
                {"id":"3","title":"Compilation","primary-type":"Album","secondary-types":["Compilation"]},
                {"id":"4","title":"Soundtrack","primary-type":"Album","secondary-types":["Soundtrack"]}],
             "appears-on-release-groups":[],"appears-on-has-more":true,"topTracks":[{"id":"s","title":"Song"}],
             "similar":[{"id":"artist","name":"Related"}],"genres":[],
             "links":[{"target":"https://artist.example"},{"target":"https://artist.example"},{"target":"file:///local"}]}
            """)
        case ("GET", "/aurral/api/artists/catalog/playlists") where url.query == "artistName=Artist":
            return (200, #"{"playlists":[{"id":"7","name":"Mix","provider":"deezer"}]}"#)
        case ("POST", "/aurral/api/artists/catalog/appears-on") where body["excludeIds"] as? [String] == ["first"]:
            return (200, #"{"items":[{"id":"second","title":"Collaboration"}],"hasMore":false}"#)
        case ("GET", "/aurral/api/artists/a") where url.query == "mode=core":
            return (200, #"{"release-groups":[{"id":"present","title":"Release"},{"id":"rg","title":"Album"}]}"#)
        case ("GET", "/aurral/api/library/artists/a/monitoring"):
            return (200, #"{"monitored":false,"useDefault":true,"defaultRules":{"catalog":"latest","latestCount":1,"newReleases":true,"types":["album"],"extraTypes":[],"edition":"standard","topTracks":0}}"#)
        case ("GET", "/aurral/api/library/artists/already-monitored/monitoring"):
            return (200, #"{"monitored":true,"useDefault":false,"defaultRules":{"catalog":"all","latestCount":1,"newReleases":true,"types":["album"],"extraTypes":[],"edition":"standard","topTracks":0}}"#)
        case ("PUT", "/aurral/api/library/artists/already-monitored") where (body["monitoring"] as? NSDictionary) == ["monitored":false]:
            return (200, "{}")
        case ("POST", "/aurral/api/library/artists/a/monitoring/preview"), ("PUT", "/aurral/api/library/artists/a"):
            let monitoring = body["monitoring"] as? NSDictionary
            if method == "PUT", monitoring == ["monitored":false] || monitoring == ["monitored":true, "useDefault":true] {
                return (200, "{}")
            }
            guard monitoring?["monitored"] as? Bool == true, monitoring?["useDefault"] as? Bool == false,
                  (monitoring?["rules"] as? NSDictionary)?["latestCount"] as? Int == 3 else { break }
            return (200, #"{"monitoring":{"releases":[{"title":"Planned album"}],"skipped":[{"title":"Owned","reason":"complete"}]}}"#)
        case ("GET", "/aurral/api/library/monitoring/exclusions") where url.query == "artistMbid=a":
            return (200, #"[{"id":7,"kind":"album","title":"Removed"}]"#)
        case ("DELETE", "/aurral/api/library/monitoring/exclusions/7"): return (200, "{}")
        case ("PUT", "/aurral/api/library/albums/9") where body == ["monitored":false]: return (200, "{}")
        case ("DELETE", "/aurral/api/library/artists/a") where url.query == "deleteFiles=false":
            return (200, #"{"success":true,"remains":true}"#)
        case ("POST", "/aurral/api/library/albums/request") where body == ["artistName":"Artist","albumName":"Album","artistMbid":"a","albumMbid":"rg"]:
            return (200, "{}")
        case ("GET", "/aurral/api/requests/page") where url.query == "view=history&offset=0&limit=2":
            return (200, #"""
            {"total":3,"items":[
              {"id":"album","status":"completed","statusLabel":"Completed","title":"Album download","albumName":"Future Present Past","artistName":"The Strokes","completedAt":"2026-01-02T03:04:05.000Z","requestedAt":"2026-01-01T10:00:00Z","children":[{"id":"child"}]},
              {"id":"track","status":"failed","title":"Failed to download Poison Ivy","albumName":"Woman From Tokyo","trackName":"Poison Ivy","requestedAt":"2026-01-01T12:00:00Z"}
            ]}
            """#)
        case ("GET", "/aurral/api/requests/page") where url.query == "view=history&offset=2&limit=2":
            return (200, #"{"total":3,"items":[{"id":"event","status":"completed","title":"Created a playlist","trackName":" ","requestedAt":"invalid"}]}"#)
        case ("GET", "/aurral/api/playlists/jobs") where url.query == "status=blocked":
            return (200, #"""
            [
              {"id":"review-1","status":"blocked","playlistType":"library","trackName":"Woman From Tokyo","albumName":"Woman From Tokyo","albumMbid":"album"},
              {"id":"review-2","status":"blocked","playlistType":"library","trackName":"Poison Ivy","albumName":"Woman From Tokyo","albumMbid":"album"},
              {"id":"missing","status":"failed","trackName":"Missing"},
              {"id":"done","status":"done","trackName":"Completed"},
              {"id":"running","status":"downloading","trackName":"Downloading"}
            ]
            """#)
        case ("POST", "/aurral/api/playlists/jobs/review-1/approve"),
             ("POST", "/aurral/api/playlists/jobs/review-2/deny"):
            return (200, "{}")
        case ("GET", "/aurral/api/discover/playlists/made-for-you"):
            return (200, #"{"discovery":[{"provider":"discovery","id":"new-to-you","name":"New to You"},{"provider":"discovery","id":"new-releases","name":"New Releases"}],"mixes":[{"provider":"mix","id":"daily","name":"Daily"},{"provider":"mix","id":"blend-weekly","name":"Blend"}]}"#)
        case ("GET", "/aurral/api/discover/playlists"):
            let playlist = #"{"provider":"deezer","id":"1","name":"Rock"}"#
            return (200, #"{"forYou":[\#(playlist)],"categories":[{"group":"decade","id":"90","name":"Nineties","playlists":[\#(playlist)]},{"group":"genre","id":"empty","name":"Empty","playlists":[]},{"group":"mood","id":"workout","name":"Workout","playlists":[\#(playlist)]}]}"#)
        case ("GET", "/aurral/api/discover/playlists/community"):
            return (200, #"{"playlists":[{"provider":"community","id":"1","name":"Ember Radio","curator":"@ember","trackCount":35}]}"#)
        case ("GET", "/aurral/api/discover/playlists/community/1"):
            return (200, #"{"tracks":[{"trackName":"Sunlight","artistName":"Artist","durationMs":213000}],"libraryPlaylistId":null}"#)
        case ("POST", "/aurral/api/discover/playlists/community/1/library"):
            return (200, #"{"playlistId":"saved","alreadyAdded":false}"#)
        case ("GET", "/aurral/api/playlists/jobs/saved"):
            return (200, #"""
            [
              {"id":"lib:42","status":"done","trackName":"Sunlight","artistName":"Artist","albumName":"Day","durationMs":213000,"streamFormat":"flac"},
              {"id":"waiting","status":"downloading","trackName":"Pending"},
              {"id":"review","status":"blocked","trackName":"Review"},
              {"id":"sample","status":"saved","trackName":"Preview"},
              {"id":"job-1","status":"done","trackName":"Moonlight"},
              {"id":"lib:42","status":"done","trackName":"Sunlight"}
            ]
            """#)
        case ("GET", "/aurral/api/playlists/jobs/downloading"):
            return (200, #"[{"id":"waiting","status":"pending","trackName":"Pending"}]"#)
        case ("GET", "/aurral/api/playlists/artwork/saved"):
            return (200, "playlist-cover")
        case ("GET", "/aurral/api/playlists/flow-templates"):
            return (200, #"{"templates":[{"id":"weekly","name":"Weekly","artworkUrl":"/api/playlists/flow-templates/weekly/cover","available":true},{"id":"hidden","name":"Hidden","available":false}]}"#)
        case ("POST", "/aurral/api/playlists/flows") where body == ["name":"Morning","templateId":"weekly"]:
            return (200, "{}")
        case ("GET", "/aurral/api/playlists/status"):
            return (200, #"{"flows":[{"id":"f","name":"Morning","discoverPresetId":"weekly","artworkRevision":3,"size":20,"enabled":false,"scheduleTime":"06:30","scheduleDays":[1],"tags":["pop"]}],"staticPlaylists":[{"id":"mix"}]}"#)
        case ("PUT", "/aurral/api/playlists/flows/f") where body == ["name":"Evening","size":15,"scheduleDays":[0,4],"scheduleTime":"18:30"]:
            return (200, "{}")
        case ("PUT", "/aurral/api/playlists/flows/f/enabled") where body == ["enabled":true]:
            return (200, "{}")
        case ("POST", "/aurral/api/playlists/start/f"), ("DELETE", "/aurral/api/playlists/flows/f"):
            return (200, "{}")
        case ("DELETE", "/aurral/api/playlists/flows/other"):
            return (404, #"{"error":"Flow not found"}"#)
        default: break
        }
        return (422, #"{"error":"Unexpected request"}"#)
    }

    override func startLoading() {
        let url = request.url!
        let (status, json) = fixture(url: url)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
