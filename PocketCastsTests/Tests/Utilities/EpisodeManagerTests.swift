import XCTest
@testable import podcasts
import PocketCastsDataModel
import PocketCastsServer
import PocketCastsUtils

final class EpisodeManagerTests: DBTestCase {

    // MARK: - urlForEpisode streamingOnly Tests

    func testUrlForEpisodeStreamingOnlyWithNoDownloadedContent() {
        // Given: An episode that is not downloaded at all
        let episode = Episode()
        episode.uuid = "test-no-download-789"
        episode.downloadUrl = "https://example.com/remote-podcast.mp3"
        episode.episodeStatus = DownloadStatus.notDownloaded.rawValue

        // When: Calling urlForEpisode with streamingOnly: false
        let localUrl = EpisodeManager.urlForEpisode(episode, streamingOnly: false)

        // Then: Should return streaming URL (no local content available)
        XCTAssertEqual(localUrl?.absoluteString, "https://example.com/remote-podcast.mp3", "Should return streaming URL when no local content")

        // When: Calling urlForEpisode with streamingOnly: true
        let streamingUrl = EpisodeManager.urlForEpisode(episode, streamingOnly: true)

        // Then: Should return the same streaming URL
        XCTAssertEqual(streamingUrl?.absoluteString, "https://example.com/remote-podcast.mp3", "Should return streaming URL when streamingOnly is true")
        XCTAssertEqual(localUrl, streamingUrl, "Both calls should return the same URL when no local content exists")
    }

    func testUrlForEpisodeStreamingOnlyWithUserEpisode() {
        // Given: A user episode (uploaded content)
        let userEpisode = UserEpisode()
        userEpisode.uuid = "user-episode-abc"
        userEpisode.uploadStatus = UploadStatus.uploaded.rawValue

        // Mock the server settings token
        let originalToken = ServerSettings.syncingV2Token
        ServerSettings.syncingV2Token = "mock-token-123"

        defer {
            // Cleanup
            ServerSettings.syncingV2Token = originalToken
        }

        // When: Calling urlForEpisode with streamingOnly: true
        let streamingUrl = EpisodeManager.urlForEpisode(userEpisode, streamingOnly: true)

        // Then: Should return API URL for user episodes
        let expectedUrl = "\(ServerConstants.Urls.api())files/url/user-episode-abc?token=mock-token-123"
        XCTAssertEqual(streamingUrl?.absoluteString, expectedUrl, "Should return API URL for user episodes")
    }

    func testUrlForEpisodeReturnsNilForInvalidEpisode() {
        // Given: An episode with no downloadUrl and not a user episode
        let episode = Episode()
        episode.uuid = "invalid-episode"
        episode.downloadUrl = nil
        episode.episodeStatus = DownloadStatus.notDownloaded.rawValue

        // When: Calling urlForEpisode
        let url = EpisodeManager.urlForEpisode(episode, streamingOnly: true)

        // Then: Should return nil
        XCTAssertNil(url, "Should return nil for episodes with no valid URL")
    }

    func testUrlForEpisodeStreamingOnlyIgnoresLocalFiles() {
        // This test documents the fix for the Chromecast issue where
        // streamingOnly: true was still returning local file paths

        // Given: An episode with downloadUrl
        let episode = Episode()
        episode.uuid = "chromecast-test-episode"
        episode.downloadUrl = "https://feeds.example.com/podcast.mp3"
        episode.episodeStatus = DownloadStatus.notDownloaded.rawValue

        // When: Calling urlForEpisode with streamingOnly: true
        let streamingUrl = EpisodeManager.urlForEpisode(episode, streamingOnly: true)

        // Then: Should return streaming URL that Chromecast can access
        XCTAssertNotNil(streamingUrl, "Should return a valid URL")
        XCTAssertEqual(streamingUrl?.absoluteString, "https://feeds.example.com/podcast.mp3", "Should return the original streaming URL")
        XCTAssertFalse(streamingUrl?.isFileURL == true, "Should not return a local file URL when streamingOnly is true")
        XCTAssertTrue(streamingUrl?.scheme == "https", "Should return an HTTPS URL for Chromecast compatibility")

        // Ensure the URL doesn't contain local file system paths
        let urlString = streamingUrl?.absoluteString ?? ""
        XCTAssertFalse(urlString.contains("file://"), "Should not contain file:// scheme")
        XCTAssertFalse(urlString.contains("/var/mobile/"), "Should not contain local iOS paths")
        XCTAssertFalse(urlString.contains("/Users/"), "Should not contain local file system paths")
    }

    func testUrlForEpisodeStreamingOnlyLogicDifference() {
        // This test verifies the key fix: streamingOnly parameter changes behavior

        // Given: Two identical episodes with streaming URLs
        let episode1 = Episode()
        episode1.uuid = "streaming-logic-test-1"
        episode1.downloadUrl = "https://cdn.example.com/episode1.mp3"
        episode1.episodeStatus = DownloadStatus.notDownloaded.rawValue

        let episode2 = Episode()
        episode2.uuid = "streaming-logic-test-2"
        episode2.downloadUrl = "https://cdn.example.com/episode2.mp3"
        episode2.episodeStatus = DownloadStatus.notDownloaded.rawValue

        // When: Calling urlForEpisode with different streamingOnly values
        let url1 = EpisodeManager.urlForEpisode(episode1, streamingOnly: false)
        let url2 = EpisodeManager.urlForEpisode(episode2, streamingOnly: true)

        // Then: Both should return streaming URLs since episodes are not downloaded
        XCTAssertEqual(url1?.absoluteString, "https://cdn.example.com/episode1.mp3", "Should return streaming URL")
        XCTAssertEqual(url2?.absoluteString, "https://cdn.example.com/episode2.mp3", "Should return streaming URL")

        // Both should be suitable for external access (like Chromecast)
        XCTAssertTrue(url1?.scheme == "https", "Should be HTTPS for external access")
        XCTAssertTrue(url2?.scheme == "https", "Should be HTTPS for external access")
        XCTAssertFalse(url1?.isFileURL == true, "Should not be local file")
        XCTAssertFalse(url2?.isFileURL == true, "Should not be local file")
    }

    func testUrlForEpisodeUserEpisodeWithoutToken() {
        // Given: A user episode but no sync token available
        let userEpisode = UserEpisode()
        userEpisode.uuid = "user-episode-no-token"
        userEpisode.uploadStatus = UploadStatus.uploaded.rawValue

        // Mock no token available
        let originalToken = ServerSettings.syncingV2Token
        ServerSettings.syncingV2Token = nil

        defer {
            ServerSettings.syncingV2Token = originalToken
        }

        // When: Calling urlForEpisode
        let url = EpisodeManager.urlForEpisode(userEpisode, streamingOnly: true)

        // Then: Should return nil since no token available
        XCTAssertNil(url, "Should return nil when no sync token available for user episode")
    }

    // MARK: - cleanUpTmpFolder Tests

    func testCleanUpTmpFolderRemovesFilesOlderThanOneWeek() throws {
      // Given: A tmp directory with an old file (> 1 week)
      let tmpDir = NSTemporaryDirectory() + UUID().uuidString
      try FileManager.default.createDirectory(atPath: tmpDir, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(atPath: tmpDir) }

      let oldFilePath = (tmpDir as NSString).appendingPathComponent("old_episode.mp3")
      FileManager.default.createFile(atPath: oldFilePath, contents: Data("old".utf8))

      let eightDaysAgo = Date.now.addingTimeInterval(-8.days)
      try FileManager.default.setAttributes([.modificationDate: eightDaysAgo], ofItemAtPath: oldFilePath)

      // When
      EpisodeManager.cleanUpTmpFolder(folderPath: tmpDir)

      // Then: File should be deleted
      XCTAssertFalse(FileManager.default.fileExists(atPath: oldFilePath), "File older than 1 week should be removed")
    }

    func testCleanUpTmpFolderKeepsFilesNewerThanOneWeek() throws {
      // Given: A tmp directory with a recent file (< 1 week)
      let tmpDir = NSTemporaryDirectory() + UUID().uuidString
      try FileManager.default.createDirectory(atPath: tmpDir, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(atPath: tmpDir) }

      let recentFilePath = (tmpDir as NSString).appendingPathComponent("recent_episode.mp3")
      FileManager.default.createFile(atPath: recentFilePath, contents: Data("recent".utf8))

      let threeDaysAgo = Date.now.addingTimeInterval(-3.days)
      try FileManager.default.setAttributes([.modificationDate: threeDaysAgo], ofItemAtPath: recentFilePath)

      // When
      EpisodeManager.cleanUpTmpFolder(folderPath: tmpDir)

      // Then: File should still exist
      XCTAssertTrue(FileManager.default.fileExists(atPath: recentFilePath), "File newer than 1 week should be kept")
    }

    func testCleanUpTmpFolderMixedAgesDeletesOnlyOldFiles() throws {
      // Given: A tmp directory with both old and recent files
      let tmpDir = NSTemporaryDirectory() + UUID().uuidString
      try FileManager.default.createDirectory(atPath: tmpDir, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(atPath: tmpDir) }

      let oldFilePath = (tmpDir as NSString).appendingPathComponent("old.mp3")
      let recentFilePath = (tmpDir as NSString).appendingPathComponent("recent.mp3")
      FileManager.default.createFile(atPath: oldFilePath, contents: Data("old".utf8))
      FileManager.default.createFile(atPath: recentFilePath, contents: Data("recent".utf8))

      try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-10.days)], ofItemAtPath:
    oldFilePath)
      try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-1.days)], ofItemAtPath:
    recentFilePath)

      // When
      EpisodeManager.cleanUpTmpFolder(folderPath: tmpDir)

      // Then
      XCTAssertFalse(FileManager.default.fileExists(atPath: oldFilePath), "Old file should be removed")
      XCTAssertTrue(FileManager.default.fileExists(atPath: recentFilePath), "Recent file should be kept")
    }

    // MARK: - reconcileDownloadedFiles Tests

    private func makeDownloadedEpisode(contentType: String, status: DownloadStatus = .downloaded) -> Episode {
        let episode = Episode()
        episode.uuid = UUID().uuidString
        episode.podcastUuid = podcast.uuid
        episode.podcast_id = podcast.id
        episode.contentType = contentType
        episode.episodeStatus = status.rawValue
        dataManager.save(episode: episode)
        return episode
    }

    private func createFile(atPath path: String, ageInHours: Double = 2) throws {
        FileManager.default.createFile(atPath: path, contents: Data("test".utf8))
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-ageInHours.hours)], ofItemAtPath: path)
    }

    func testReconcileRemovesFileWithNoMatchingEpisode() throws {
        let orphanPath = (downloadManager.podcastsDirectory as NSString).appendingPathComponent("\(UUID().uuidString).mp3")
        try createFile(atPath: orphanPath)

        EpisodeManager.reconcileDownloadedFiles(dataManager: dataManager, downloadManager: downloadManager)

        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanPath), "A file no episode references should be removed")
    }

    func testReconcileLeavesRecentFilesAlone() throws {
        let recentOrphanPath = (downloadManager.podcastsDirectory as NSString).appendingPathComponent("\(UUID().uuidString).mp3")
        try createFile(atPath: recentOrphanPath, ageInHours: 0)
        defer { try? FileManager.default.removeItem(atPath: recentOrphanPath) }

        EpisodeManager.reconcileDownloadedFiles(dataManager: dataManager, downloadManager: downloadManager)

        XCTAssertTrue(FileManager.default.fileExists(atPath: recentOrphanPath), "Recently written files should not be touched, they could be part of an in-flight download")
    }

    func testReconcileHealsFileWhoseExpectedNameDrifted() throws {
        // Given: an episode downloaded as an mp3, whose content type later changed to video/mp4
        // (eg. the server started reporting a different Content-Type and MetadataTask updated the episode)
        let testEpisode = makeDownloadedEpisode(contentType: "video/mp4")
        let oldPath = (downloadManager.podcastsDirectory as NSString).appendingPathComponent("\(testEpisode.uuid).mp3")
        let expectedPath = downloadManager.pathForEpisode(testEpisode)
        try createFile(atPath: oldPath)
        defer { try? FileManager.default.removeItem(atPath: expectedPath) }

        XCTAssertFalse(testEpisode.downloaded(pathFinder: downloadManager), "Sanity check: the app can't see the file under its old name")

        // When
        EpisodeManager.reconcileDownloadedFiles(dataManager: dataManager, downloadManager: downloadManager)

        // Then: the file should be renamed back to the path the app derives, making it visible again
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldPath), "The drifted file should be renamed")
        XCTAssertTrue(FileManager.default.fileExists(atPath: expectedPath), "The file should now live at the expected path")
        XCTAssertTrue(testEpisode.downloaded(pathFinder: downloadManager), "The episode should be seen as downloaded again")
    }

    func testReconcileRemovesStaleCopyWhenCurrentDownloadExists() throws {
        // Given: a downloaded episode with a healthy file, plus a stale copy under an old extension
        let testEpisode = makeDownloadedEpisode(contentType: "audio/mp3")
        let expectedPath = downloadManager.pathForEpisode(testEpisode)
        let stalePath = (downloadManager.podcastsDirectory as NSString).appendingPathComponent("\(testEpisode.uuid).mp4")
        try createFile(atPath: expectedPath)
        try createFile(atPath: stalePath)
        defer { try? FileManager.default.removeItem(atPath: expectedPath) }

        // When
        EpisodeManager.reconcileDownloadedFiles(dataManager: dataManager, downloadManager: downloadManager)

        // Then
        XCTAssertTrue(FileManager.default.fileExists(atPath: expectedPath), "The healthy file should be kept")
        XCTAssertFalse(FileManager.default.fileExists(atPath: stalePath), "The stale copy should be removed")
    }

    func testReconcileRemovesFileLeftBehindByFailedDownload() throws {
        let testEpisode = makeDownloadedEpisode(contentType: "audio/mp3", status: .downloadFailed)
        let filePath = downloadManager.pathForEpisode(testEpisode)
        try createFile(atPath: filePath)

        EpisodeManager.reconcileDownloadedFiles(dataManager: dataManager, downloadManager: downloadManager)

        XCTAssertFalse(FileManager.default.fileExists(atPath: filePath), "A file for an episode the database says isn't downloaded is invisible to the app and should be removed")
    }

    func testReconcileLeavesUserEpisodeFilesAlone() throws {
        // User files are imported keeping the extension of the original file, so their names can't be
        // validated against fileExtension()
        let userEpisode = UserEpisode()
        userEpisode.uuid = UUID().uuidString
        userEpisode.episodeStatus = DownloadStatus.downloaded.rawValue
        userEpisode.fileType = "audio/mp3"
        userEpisode.addedDate = Date()
        dataManager.save(episode: userEpisode)

        let filePath = (downloadManager.podcastsDirectory as NSString).appendingPathComponent("\(userEpisode.uuid).wav")
        try createFile(atPath: filePath)
        defer { try? FileManager.default.removeItem(atPath: filePath) }

        EpisodeManager.reconcileDownloadedFiles(dataManager: dataManager, downloadManager: downloadManager)

        XCTAssertTrue(FileManager.default.fileExists(atPath: filePath), "User episode files should never be touched")
    }

    func testReconcileSkipsEpisodesWithInFlightDownloads() throws {
        let testEpisode = makeDownloadedEpisode(contentType: "audio/mp3", status: .downloading)
        testEpisode.downloadTaskId = testEpisode.uuid
        dataManager.save(episode: testEpisode)

        let filePath = downloadManager.pathForEpisode(testEpisode)
        try createFile(atPath: filePath)
        defer { try? FileManager.default.removeItem(atPath: filePath) }

        EpisodeManager.reconcileDownloadedFiles(dataManager: dataManager, downloadManager: downloadManager)

        XCTAssertTrue(FileManager.default.fileExists(atPath: filePath), "Episodes with in-flight downloads should not be touched")
    }

    func testCleanUpStaleSystemDownloadFilesRemovesOldPartials() throws {
        let folder = NSTemporaryDirectory() + UUID().uuidString
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }

        let stalePartial = (folder as NSString).appendingPathComponent("CFNetworkDownload_abc123.tmp")
        let activePartial = (folder as NSString).appendingPathComponent("CFNetworkDownload_def456.tmp")
        let unrelatedFile = (folder as NSString).appendingPathComponent("something_else.tmp")
        FileManager.default.createFile(atPath: stalePartial, contents: Data("stale".utf8))
        FileManager.default.createFile(atPath: activePartial, contents: Data("active".utf8))
        FileManager.default.createFile(atPath: unrelatedFile, contents: Data("other".utf8))
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-8.days)], ofItemAtPath: stalePartial)
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-8.days)], ofItemAtPath: unrelatedFile)

        EpisodeManager.cleanUpStaleSystemDownloadFiles(extraFolders: [folder])

        XCTAssertFalse(FileManager.default.fileExists(atPath: stalePartial), "Week-old URLSession partials should be removed")
        XCTAssertTrue(FileManager.default.fileExists(atPath: activePartial), "Recent partials could still be downloading and should be kept")
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelatedFile), "Files that aren't URLSession partials should be left alone")
    }

    func testDeleteDownloadedFilesRemovesDriftedVariants() throws {
        // Given: a downloaded episode whose file exists under both its current and an older extension
        let testEpisode = makeDownloadedEpisode(contentType: "audio/mp3")
        let currentPath = downloadManager.pathForEpisode(testEpisode)
        let driftedPath = (downloadManager.podcastsDirectory as NSString).appendingPathComponent("\(testEpisode.uuid).mp4")
        try createFile(atPath: currentPath)
        try createFile(atPath: driftedPath)

        // When: the user deletes the download
        EpisodeManager.deleteDownloadedFiles(episode: testEpisode)

        // Then: both copies should be gone
        XCTAssertFalse(FileManager.default.fileExists(atPath: currentPath), "The current file should be removed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: driftedPath), "The drifted copy should be removed too")
    }

    // MARK: - HLS streaming

    override func tearDown() {
        FeatureFlagOverrideStore().resetOverrides()
        super.tearDown()
    }

    private func makeStreamingHLSEpisode() -> Episode {
        let episode = Episode()
        episode.uuid = "hls-episode"
        episode.episodeStatus = DownloadStatus.notDownloaded.rawValue
        episode.downloadUrl = "https://example.com/episode.mp3"
        episode.hlsUrl = "https://example.com/stream.m3u8"
        return episode
    }

    func testIsStreamingHLSWhenFlagEnabledAndHlsUrlPresent() throws {
        try FeatureFlagOverrideStore().override(FeatureFlag.hls, withValue: true)
        XCTAssertTrue(EpisodeManager.isStreamingHLS(makeStreamingHLSEpisode()))
    }

    func testIsNotStreamingHLSWhenFlagDisabled() throws {
        try FeatureFlagOverrideStore().override(FeatureFlag.hls, withValue: false)
        XCTAssertFalse(EpisodeManager.isStreamingHLS(makeStreamingHLSEpisode()))
    }

    func testIsNotStreamingHLSWhenHlsUrlMissingOrEmpty() throws {
        try FeatureFlagOverrideStore().override(FeatureFlag.hls, withValue: true)

        let noHls = makeStreamingHLSEpisode()
        noHls.hlsUrl = nil
        XCTAssertFalse(EpisodeManager.isStreamingHLS(noHls))

        let emptyHls = makeStreamingHLSEpisode()
        emptyHls.hlsUrl = ""
        XCTAssertFalse(EpisodeManager.isStreamingHLS(emptyHls))
    }

    func testIsNotStreamingHLSForUserEpisode() throws {
        try FeatureFlagOverrideStore().override(FeatureFlag.hls, withValue: true)
        XCTAssertFalse(EpisodeManager.isStreamingHLS(UserEpisode()))
    }

    func testUrlForEpisodeStreamsHLSWhenAvailableAndFlagEnabled() throws {
        try FeatureFlagOverrideStore().override(FeatureFlag.hls, withValue: true)

        let url = EpisodeManager.urlForEpisode(makeStreamingHLSEpisode())

        XCTAssertEqual(url?.absoluteString, "https://example.com/stream.m3u8", "Should stream the HLS url when available")
    }

    func testUrlForEpisodeStreamsHLSWhenStreamingOnly() throws {
        try FeatureFlagOverrideStore().override(FeatureFlag.hls, withValue: true)

        let url = EpisodeManager.urlForEpisode(makeStreamingHLSEpisode(), streamingOnly: true)

        XCTAssertEqual(url?.absoluteString, "https://example.com/stream.m3u8", "Should stream the HLS url when available")
    }

    func testUrlForEpisodeUsesProgressiveWhenHLSFlagDisabled() throws {
        try FeatureFlagOverrideStore().override(FeatureFlag.hls, withValue: false)

        let url = EpisodeManager.urlForEpisode(makeStreamingHLSEpisode())

        XCTAssertEqual(url?.absoluteString, "https://example.com/episode.mp3", "Should fall back to the progressive file when the flag is off")
    }

    func testUrlForEpisodeUsesProgressiveWhenNoHLS() throws {
        try FeatureFlagOverrideStore().override(FeatureFlag.hls, withValue: true)

        let episode = makeStreamingHLSEpisode()
        episode.hlsUrl = nil

        let url = EpisodeManager.urlForEpisode(episode)

        XCTAssertEqual(url?.absoluteString, "https://example.com/episode.mp3", "Should use the progressive file when there is no HLS url")
    }
}
