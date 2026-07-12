import Foundation
import PocketCastsDataModel
import PocketCastsServer
import PocketCastsUtils

class EpisodeManager: NSObject {
    static var analyticsHelper = AnalyticsEpisodeHelper.shared

    class func markAsPlayed(episode: BaseEpisode, fireNotification: Bool, userInitiated: Bool = true) {
        // request to remove it from the download queue, just in case it's in there
        DownloadManager.shared.removeFromQueue(episodeUuid: episode.uuid, fireNotification: fireNotification, userInitiated: true)

        // if the episode is currently playing then we should probably kill that
        // we always fire the episode removed notification here. It's a bit dodgy but the boolean applies to the episode meta data update
        PlaybackManager.shared.removeIfPlayingOrQueued(episode: episode, fireNotification: true)

        DataManager.sharedManager.saveEpisode(playingStatus: .completed, episode: episode, updateSyncFlag: SyncManager.isUserLoggedIn())

        #if !APPCLIP
        if shouldArchiveOnCompletion(episode: episode) {
            if let episode = episode as? Episode {
                archiveEpisode(episode: episode, fireNotification: false, userInitiated: false)
            } else if let episode = episode as? UserEpisode {
                if Settings.userEpisodeRemoveFileAfterPlaying() {
                    UserEpisodeManager.deleteFromDevice(userEpisode: episode)
                }
                if Settings.userEpisodeRemoveFromCloudAfterPlaying() {
                    UserEpisodeManager.deleteFromCloud(episode: episode)
                }
            }
        }
        #endif

        if fireNotification {
            NotificationCenter.postOnMainThread(notification: Constants.Notifications.episodePlayStatusChanged, object: episode.uuid)
        }

        if userInitiated {
            analyticsHelper.markAsPlayed(episode: episode)
        }
    }

    class func bulkMarkAsPlayed(episodes: [BaseEpisode], updateSyncFlag: Bool) {
        guard !episodes.isEmpty else { return }
        var episodesToArchive = [Episode]()
        var episodesToMarkAsPlayed = [Episode]()
        var userEpisodeToMarkAsPlayed = [UserEpisode]()

        var episodesMinusCurrent = episodes
        var currentEpisodeToMarkAsPlayed: BaseEpisode?

        if let currentEpisode = PlaybackManager.shared.currentEpisode(), let index = episodes.firstIndex(where: { $0.uuid == currentEpisode.uuid }) {
            episodesMinusCurrent.remove(at: index)
            currentEpisodeToMarkAsPlayed = currentEpisode
        }

        for baseEpisode in episodesMinusCurrent {
            DownloadManager.shared.removeFromQueue(episodeUuid: baseEpisode.uuid, fireNotification: false, userInitiated: true)

            if let userEpisode = baseEpisode as? UserEpisode {
                userEpisodeToMarkAsPlayed.append(userEpisode)
            } else if let episode = baseEpisode as? Episode {
                if shouldArchiveOnCompletion(episode: episode) {
                    episodesToArchive.append(episode)

                    deleteFilesForEpisode(episode)
                } else {
                    episodesToMarkAsPlayed.append(episode)
                }
            }
        }
        let uuids = episodesMinusCurrent.map(\.uuid)
        PlaybackManager.shared.bulkRemoveQueued(uuids: uuids)

        if !episodesToArchive.isEmpty {
            DataManager.sharedManager.bulkArchive(episodes: episodesToArchive, markAsNotDownloaded: true, markAsPlayed: true, updateSyncFlag: updateSyncFlag)
        }

        if !episodesToMarkAsPlayed.isEmpty {
            DataManager.sharedManager.bulkMarkAsPlayed(episodes: episodesToMarkAsPlayed, updateSyncFlag: updateSyncFlag)
        }

        if !userEpisodeToMarkAsPlayed.isEmpty {
            DataManager.sharedManager.bulkMarkAsPlayed(episodes: userEpisodeToMarkAsPlayed, updateSyncFlag: updateSyncFlag)

            #if !APPCLIP
            userEpisodeToMarkAsPlayed.forEach { userEpisode in
                // Do this last as it may delete the episode from the database
                if Settings.userEpisodeRemoveFileAfterPlaying() {
                    UserEpisodeManager.deleteFromDevice(userEpisode: userEpisode, removeFromPlaybackQueue: false)
                }
                if Settings.userEpisodeRemoveFromCloudAfterPlaying() {
                    UserEpisodeManager.deleteFromCloud(episode: userEpisode, removeFromPlaybackQueue: false)
                }
            }
            #endif
        }
        if let currentEpisode = currentEpisodeToMarkAsPlayed {
            markAsPlayed(episode: currentEpisode, fireNotification: true, userInitiated: false)
        }
        NotificationCenter.postOnMainThread(notification: Constants.Notifications.manyEpisodesChanged)

        analyticsHelper.bulkMarkAsPlayed(count: episodesMinusCurrent.count)
    }

    class func deleteDownloadedFiles(episode: BaseEpisode, userInitated: Bool = false) {
        deleteFilesForEpisode(episode)

        if episode.episodeStatus != DownloadStatus.notDownloaded.rawValue {
            episode.episodeStatus = DownloadStatus.notDownloaded.rawValue
            episode.autoDownloadStatus = AutoDownloadStatus.userDeletedFile.rawValue
            episode.cachedFrameCount = 0
            DataManager.sharedManager.save(episode: episode)
        }

        if userInitated {
            analyticsHelper.downloadDeleted(episode: episode)
        }
    }

    class func markEpisodeAsPlayedExternal(_ episode: Episode) {
        // request to remove it from the download queue, just in case it's in there
        DownloadManager.shared.removeFromQueue(episodeUuid: episode.uuid, fireNotification: false, userInitiated: true)

        // if the episode is currently playing then we should probably kill that
        // we always fire the episode removed notification here. It's a bit dodgy but the boolean applies to the episode meta data update
        PlaybackManager.shared.removeIfPlayingOrQueued(episode: episode, fireNotification: true, saveCurrentEpisode: false)
        DataManager.sharedManager.saveEpisode(playingStatus: .completed, episode: episode, updateSyncFlag: false)

        if episode.shouldArchiveOnCompletion(), !episode.archived {
            archiveEpisode(episode: episode, fireNotification: false, removeFromPlayer: false)
        }
    }

    class func markAsUnplayed(episode: BaseEpisode, fireNotification: Bool, userInitiated: Bool = true) {
        let updateSyncFlag = SyncManager.isUserLoggedIn()

        DataManager.sharedManager.saveEpisode(playingStatus: .notPlayed, episode: episode, updateSyncFlag: updateSyncFlag)
        DataManager.sharedManager.saveEpisode(playedUpTo: 0, episode: episode, updateSyncFlag: updateSyncFlag)
        if let episode = episode as? Episode {
            DataManager.sharedManager.saveEpisode(archived: false, episode: episode, updateSyncFlag: updateSyncFlag)
        }

        if fireNotification {
            NotificationCenter.postOnMainThread(notification: Constants.Notifications.episodePlayStatusChanged, object: episode.uuid)
        }

        if userInitiated {
            analyticsHelper.markAsUnplayed(episode: episode)
        }
    }

    class func bulkMarkAsUnPlayed(_ baseEpisodes: [BaseEpisode]) {
        DataManager.sharedManager.bulkMarkAsUnPlayed(baseEpisodes: baseEpisodes, updateSyncFlag: SyncManager.isUserLoggedIn())
        NotificationCenter.postOnMainThread(notification: Constants.Notifications.manyEpisodesChanged)

        analyticsHelper.bulkMarkAsUnplayed(count: baseEpisodes.count)
    }

    class func archiveEpisode(episode: Episode, fireNotification: Bool, removeFromPlayer: Bool = true, userInitiated: Bool = true) {
        FileLog.shared.addMessage("Archive episode \(episode.displayableTitle()), fireNotification? \(fireNotification), removeFromPlayer? \(removeFromPlayer) userInitiated? \(userInitiated)")
        // request to remove it from the download queue, just in case it's in there
        DownloadManager.shared.removeFromQueue(episodeUuid: episode.uuid, fireNotification: fireNotification, userInitiated: true)

        if removeFromPlayer {
            // we always fire the episode removed notification here. It's a bit dodgy but the boolean applies to the episode meta data update
            PlaybackManager.shared.removeIfPlayingOrQueued(episode: episode, fireNotification: true)
        }

        DataManager.sharedManager.saveEpisode(archived: true, episode: episode, updateSyncFlag: SyncManager.isUserLoggedIn())

        if let latestEpisode = DataManager.sharedManager.findEpisode(uuid: episode.uuid) {
            deleteDownloadedFiles(episode: latestEpisode, userInitated: false)
        }

        if fireNotification {
            NotificationCenter.postOnMainThread(notification: Constants.Notifications.episodeArchiveStatusChanged, object: episode.uuid)
        }

        if userInitiated {
            analyticsHelper.archiveEpisode(episode)
        }
    }

    class func archiveEpisodeExternal(_ episode: Episode) {
        DownloadManager.shared.removeFromQueue(episodeUuid: episode.uuid, fireNotification: false, userInitiated: false)
        PlaybackManager.shared.removeIfPlayingOrQueued(episode: episode, fireNotification: true, saveCurrentEpisode: false)

        DataManager.sharedManager.saveEpisode(archived: true, episode: episode, updateSyncFlag: false)
        if let latestEpisode = DataManager.sharedManager.findEpisode(uuid: episode.uuid) {
            deleteDownloadedFiles(episode: latestEpisode, userInitated: false)
        }
    }

    class func bulkArchive(episodes: [Episode], removeFromPlayer: Bool = true, updateSyncFlag: Bool) {
        for episode in episodes {
            // request to remove it from the download queue, just in case it's in there
            DownloadManager.shared.removeFromQueue(episodeUuid: episode.uuid, fireNotification: false, userInitiated: true)

            deleteFilesForEpisode(episode)
        }
        DataManager.sharedManager.bulkArchive(episodes: episodes, markAsNotDownloaded: true, markAsPlayed: false, updateSyncFlag: updateSyncFlag)

        if removeFromPlayer {
            let uuids = episodes.map(\.uuid)
            PlaybackManager.shared.bulkRemoveQueued(uuids: uuids)
        }
        NotificationCenter.postOnMainThread(notification: Constants.Notifications.manyEpisodesChanged)

        analyticsHelper.bulkArchiveEpisodes(count: episodes.count)
    }

    class func unarchiveEpisode(episode: Episode, fireNotification: Bool, userInitiated: Bool = true) {
        DataManager.sharedManager.saveEpisode(archived: false, episode: episode, updateSyncFlag: SyncManager.isUserLoggedIn())

        // if this podcast has an episode limit, flag this episode as being manually excluded from that limit
        if let parentPodcast = episode.parentPodcast() {
            if parentPodcast.autoArchivePlayedAfterTime > 0 {
                DataManager.sharedManager.saveEpisode(excludeFromEpisodeLimit: true, episode: episode)
            }
        }

        if fireNotification {
            NotificationCenter.postOnMainThread(notification: Constants.Notifications.episodeArchiveStatusChanged, object: episode.uuid)
        }

        if userInitiated {
            analyticsHelper.unarchiveEpisode(episode)
        }
    }

    class func bulkUnarchive(episodes: [Episode], trackEvent: Bool = true) {
        DataManager.sharedManager.bulkUnarchive(episodes: episodes, updateSyncFlag: SyncManager.isUserLoggedIn())

        NotificationCenter.postOnMainThread(notification: Constants.Notifications.manyEpisodesChanged)

        if trackEvent {
            analyticsHelper.bulkUnarchiveEpisodes(count: episodes.count)
        }
    }

    class func removeListeningHistory(episodes: [BaseEpisode]) {
        for episode in episodes {
            DataManager.sharedManager.clearEpisodePlaybackInteractionDate(episodeUuid: episode.uuid)
        }
        NotificationCenter.postOnMainThread(notification: Constants.Notifications.listeningHistoryChanged)
        analyticsHelper.bulkRemoveFromListeningHistory(count: episodes.count)
    }

    class func deleteAllEpisodesInPodcast(id: Int64) {
        let episodes = DataManager.sharedManager.allEpisodesForPodcast(id: id)
        if episodes.count < 1 { return }

        // make sure all the episodes are removed from the playback and download queues, as well as have their files deleted
        for episode in episodes {
            PlaybackManager.shared.removeIfPlayingOrQueued(episode: episode, fireNotification: false)

            DownloadManager.shared.removeFromQueue(episode: episode, fireNotification: false, userInitiated: false)
            deleteFilesForEpisode(episode)
        }

        // then bulk delete all the episodes
        DataManager.sharedManager.deleteAllEpisodesInPodcast(podcastId: id)
    }

    @objc class func setStarred(_ starred: Bool, episode: Episode, updateSyncStatus: Bool) {
        if starred == episode.keepEpisode { return } // we've already set this, no need to reset it again

        DataManager.sharedManager.saveEpisode(starred: starred, episode: episode, updateSyncFlag: updateSyncStatus)

        // special case if the starred status of the now playing episode is changed, tell the player to update it
        // we do this before sending notifications so that other parts of the app that grab the now playing episode get the one with the right star status
        if PlaybackManager.shared.isNowPlayingEpisode(episodeUuid: episode.uuid) {
            PlaybackManager.shared.nowPlayingStarredChanged()
        }

        if updateSyncStatus {
            ApiServerHandler.shared.saveStarred(episode: episode)
        }

        NotificationCenter.postOnMainThread(notification: Constants.Notifications.episodeStarredChanged, object: episode.uuid)

        if starred {
            analyticsHelper.star(episode: episode)
        } else {
            analyticsHelper.unstar(episode: episode)
        }
    }

    class func bulkSetStarred(_ starred: Bool, episodes: [Episode], updateSyncStatus: Bool) {
        DataManager.sharedManager.bulkSetStarred(starred: starred, episodes: episodes, updateSyncStatus: updateSyncStatus)
        if let currentEpisode = PlaybackManager.shared.currentEpisode() as? Episode, episodes.contains(currentEpisode) {
            PlaybackManager.shared.nowPlayingStarredChanged()
        }
        if updateSyncStatus {
            RefreshManager.shared.refreshPodcasts(forceEvenIfRefreshedRecently: true)
        }
        NotificationCenter.postOnMainThread(notification: Constants.Notifications.manyEpisodesChanged)

        if starred {
            analyticsHelper.bulkStar(count: episodes.count)
        } else {
            analyticsHelper.bulkUnstar(count: episodes.count)
        }
    }

    class func deleteAllDownloadedFiles(unplayed: Bool, inProgress: Bool, played: Bool, includeStarred: Bool) {
        if unplayed {
            let episodes = allDownloadEpisodesWithStatus(.notPlayed, includeStarred: includeStarred)
            deleteFilesForEpisodes(episodes)
        }
        if inProgress {
            let episodes = allDownloadEpisodesWithStatus(.inProgress, includeStarred: includeStarred)
            deleteFilesForEpisodes(episodes)
        }
        if played {
            let episodes = allDownloadEpisodesWithStatus(.completed, includeStarred: includeStarred)
            deleteFilesForEpisodes(episodes)
        }

        NotificationCenter.postOnMainThread(notification: Constants.Notifications.manyEpisodesChanged)
    }

    class func downloadSizeOfAllEpisodes() -> UInt64 {
        let episodes = allDownloadedEpisodes()

        return fileSizeForEpisodes(episodes)
    }

    class func downloadSizeOfAllBufferEpisodes() -> UInt64 {
        let episodes = allBufferedEpisodes()

        return fileSizeForEpisodes(episodes)
    }

    class func downloadSizeOfUnplayedEpisodes(includeStarred: Bool) -> UInt64 {
        let episodes = allDownloadEpisodesWithStatus(.notPlayed, includeStarred: includeStarred)

        return fileSizeForEpisodes(episodes)
    }

    class func downloadSizeOfInProgressEpisodes(includeStarred: Bool) -> UInt64 {
        let episodes = allDownloadEpisodesWithStatus(.inProgress, includeStarred: includeStarred)

        return fileSizeForEpisodes(episodes)
    }

    class func downloadSizeOfPlayedEpisodes(includeStarred: Bool) -> UInt64 {
        let episodes = allDownloadEpisodesWithStatus(.completed, includeStarred: includeStarred)

        return fileSizeForEpisodes(episodes)
    }

    class func cleanupUnusedBuffers(episode: BaseEpisode) {
        guard episode.episodeStatus == DownloadStatus.downloadedForStreaming.rawValue else { return }

        deleteDownloadedFiles(episode: episode)
    }

    class func cleanupAllUnusedEpisodeBuffers() {
        let episodes = allBufferedEpisodes()
        for (index, episode) in episodes.enumerated() {
            guard let lastPlaybackDate = episode.lastPlaybackInteractionDate else {
                deleteDownloadedFiles(episode: episode)

                continue
            }

            // we don't want a huge number of these so if we're over 5, blow the oldest ones away
            if index >= 5, !PlaybackManager.shared.isNowPlayingEpisode(episodeUuid: episode.uuid) {
                deleteDownloadedFiles(episode: episode)

                continue
            }

            // delete episodes older than a week that we're not currently playing
            if fabs(lastPlaybackDate.timeIntervalSinceNow) > 1.week, !PlaybackManager.shared.isNowPlayingEpisode(episodeUuid: episode.uuid) {
                deleteDownloadedFiles(episode: episode)
            }
        }
    }

    private class func enumerateTmpFolder(folderPath: String, _ body: (String, [FileAttributeKey: Any]) -> Void) {
        let fileManager = FileManager.default
        guard let folderEnum = fileManager.enumerator(atPath: folderPath) else { return }
        while let tmpFile = folderEnum.nextObject() as? String {
            let fullFilePath = (folderPath as NSString).appendingPathComponent(tmpFile)
            guard let attributes = try? fileManager.attributesOfItem(atPath: fullFilePath) else { continue }
            body(tmpFile, attributes)
        }
    }

    class func cleanUpTmpFolder(folderPath: String = DownloadManager.shared.tempDownloadFolder) {
        FileLog.shared.addMessage("Episode Manager: Starting removing the temporary orphan files")
        var totalFilesSize: UInt64 = 0
        enumerateTmpFolder(folderPath: folderPath) { tmpFile, attributes in
            guard let date = attributes[.modificationDate] as? Date,
                  Date.now.timeIntervalSince(date) > 1.week //A file that has been in the tmp folder for more than a week should no longer be actively used
            else {
                return
            }
            let fileSize = attributes[.size] as? UInt64 ?? 0
            let fullFilePath = (folderPath as NSString).appendingPathComponent(tmpFile)
            FileLog.shared.addMessage("Episode Manager: Removing the following orphan file \(tmpFile)")
            if StorageManager.removeItem(at: URL(fileURLWithPath: fullFilePath)) {
                totalFilesSize += fileSize
            } else {
                FileLog.shared.addMessage("Episode Manager: Failed to remove the following orphan file \(tmpFile)")
            }
        }
        let formatFileSizes = SizeFormatter.shared.noDecimalFormat(bytes: Int64(totalFilesSize))
        FileLog.shared.addMessage("Episode Manager: Ending removing the temporary orphan files. Removed \(formatFileSizes)")
    }

    class func tmpFolderSize(folderPath: String = DownloadManager.shared.tempDownloadFolder) -> UInt64 {
        var totalFilesSize: UInt64 = 0
        enumerateTmpFolder(folderPath: folderPath) { _, attributes in
            totalFilesSize += attributes[.size] as? UInt64 ?? 0
        }
        return totalFilesSize
    }

    // MARK: - Downloaded files reconciliation

    /// Downloaded files are named after the episode's current content type (see `BaseEpisode.fileExtension()`),
    /// which can change after the file has been written: a feed or server can start reporting a different
    /// Content-Type and `MetadataTask` will happily update the episode. When that happens the file on disk no
    /// longer matches the path the app derives, so it is never counted, played, or deleted again — but it still
    /// counts against the app in iOS Settings. Files can also be left behind when episode rows are removed from
    /// the database without a file cleanup (ghost/orphaned episode cleanups, restores from backup, etc).
    ///
    /// This pass heals the first case by renaming the file back to the path the app expects, and reclaims the
    /// space in every other case by deleting files that no episode references anymore. It also clears the temp
    /// download folder and any stale URLSession partial downloads that iOS left behind after failed transfers.

    /// Runs the reconciliation at most once a day, off the calling thread.
    class func reconcileDownloadedFilesIfNeeded() {
        guard FeatureFlag.reconcileDownloadedFiles.enabled else { return }

        let defaults = UserDefaults.standard
        if let lastRun = defaults.object(forKey: Constants.UserDefaults.lastDownloadFilesReconcileDate) as? Date, Date.now.timeIntervalSince(lastRun) < 1.day {
            return
        }
        defaults.set(Date.now, forKey: Constants.UserDefaults.lastDownloadFilesReconcileDate)

        DispatchQueue.global(qos: .background).async {
            reconcileDownloadedFiles()
        }
    }

    class func reconcileDownloadedFiles(downloadFolderPath: String = DownloadManager.shared.podcastsDirectory,
                                        bufferFolderPath: String = DownloadManager.shared.streamingBufferFolder(),
                                        dataManager: DataManager = DataManager.sharedManager,
                                        downloadManager: DownloadManager = DownloadManager.shared) {
        FileLog.shared.addMessage("Episode Manager: Starting downloaded files reconciliation")

        reconcileFolder(downloadFolderPath, keepStatus: .downloaded, dataManager: dataManager, downloadManager: downloadManager, expectedPath: { downloadManager.pathForEpisode($0) })
        reconcileFolder(bufferFolderPath, keepStatus: .downloadedForStreaming, dataManager: dataManager, downloadManager: downloadManager, expectedPath: { downloadManager.streamingBufferPathForEpisode($0) })
        cleanUpTmpFolder()
        cleanUpStaleSystemDownloadFiles()

        FileLog.shared.addMessage("Episode Manager: Finished downloaded files reconciliation")
    }

    private class func reconcileFolder(_ folderPath: String, keepStatus: DownloadStatus, dataManager: DataManager, downloadManager: DownloadManager, expectedPath: (BaseEpisode) -> String) {
        let fileManager = FileManager.default
        guard let files = try? fileManager.contentsOfDirectory(atPath: folderPath) else { return }

        var bytesReclaimed: UInt64 = 0
        for file in files {
            let fullFilePath = (folderPath as NSString).appendingPathComponent(file)
            guard let attributes = try? fileManager.attributesOfItem(atPath: fullFilePath), attributes[.type] as? FileAttributeType != .typeDirectory else { continue }

            // leave anything written recently alone, it could be part of a move that hasn't hit the database yet
            if let modified = attributes[.modificationDate] as? Date, Date.now.timeIntervalSince(modified) < 1.hour { continue }

            let uuid = (file as NSString).deletingPathExtension
            let fileSize = attributes[.size] as? UInt64 ?? 0

            guard let episode = dataManager.findBaseEpisode(uuid: uuid) else {
                // no episode references this file anymore, so nothing will ever count it or delete it
                FileLog.shared.addMessage("Episode Manager: Removing file with no matching episode: \(file)")
                if StorageManager.removeItem(at: URL(fileURLWithPath: fullFilePath)) {
                    bytesReclaimed += fileSize
                }
                continue
            }

            // user files are imported keeping the extension of the original file, which doesn't have to match
            // fileExtension(), so their names can't be validated against it
            if episode is UserEpisode { continue }

            // don't touch episodes with an in-flight or imminent download, or that are currently playing
            if episode.downloading() || episode.queued() || episode.waitingForWifi() || episode.downloadTaskId != nil || downloadManager.isEpisodeDownloading(episode) { continue }
            if PlaybackManager.shared.isNowPlayingEpisode(episodeUuid: episode.uuid) { continue }

            let expected = expectedPath(episode)
            if fullFilePath == expected {
                if episode.episodeStatus == keepStatus.rawValue { continue }

                // the episode isn't in the state this folder is for (eg. a failed download that left a file
                // behind), so the file is invisible to the app's own accounting
                FileLog.shared.addMessage("Episode Manager: Removing file for episode \(uuid) with status \(episode.episodeStatus): \(file)")
                if StorageManager.removeItem(at: URL(fileURLWithPath: fullFilePath)) {
                    bytesReclaimed += fileSize
                }
            } else if episode.episodeStatus == keepStatus.rawValue, !fileManager.fileExists(atPath: expected) {
                // the episode's content type changed after the file was written, so the app is looking for it
                // under a different name — rename it back so it's counted, playable and deletable again
                FileLog.shared.addMessage("Episode Manager: Renaming drifted file \(file) to \((expected as NSString).lastPathComponent)")
                try? StorageManager.moveItem(at: URL(fileURLWithPath: fullFilePath), to: URL(fileURLWithPath: expected))
            } else {
                // a stale copy under an old name: the episode was either re-downloaded under its new name or
                // isn't downloaded at all anymore
                FileLog.shared.addMessage("Episode Manager: Removing stale copy \(file) for episode \(uuid)")
                if StorageManager.removeItem(at: URL(fileURLWithPath: fullFilePath)) {
                    bytesReclaimed += fileSize
                }
            }
        }

        if bytesReclaimed > 0 {
            let formattedSize = SizeFormatter.shared.noDecimalFormat(bytes: Int64(bytesReclaimed))
            FileLog.shared.addMessage("Episode Manager: Reconciliation reclaimed \(formattedSize) from \((folderPath as NSString).lastPathComponent)")
        }
    }

    /// URLSession writes in-progress downloads to `CFNetworkDownload_*.tmp` files. When a download fails and its
    /// resume data is discarded, the partial file is left behind, and iOS only purges it under storage pressure —
    /// so multi-gigabyte partials from interrupted downloads can sit there for months, counting against the app
    /// in iOS Settings. Anything still downloading is being actively written to, so files untouched for over a
    /// week are safe to remove.
    class func cleanUpStaleSystemDownloadFiles(extraFolders: [String] = []) {
        var foldersToScan = [NSTemporaryDirectory()]
        if let cachesPath = NSSearchPathForDirectoriesInDomains(.cachesDirectory, .userDomainMask, true).first {
            foldersToScan.append((cachesPath as NSString).appendingPathComponent("com.apple.nsurlsessiond/Downloads"))
        }
        foldersToScan += extraFolders

        for folder in foldersToScan {
            enumerateTmpFolder(folderPath: folder) { file, attributes in
                guard (file as NSString).lastPathComponent.hasPrefix("CFNetworkDownload"),
                      let date = attributes[.modificationDate] as? Date,
                      Date.now.timeIntervalSince(date) > 1.week
                else {
                    return
                }
                let fullFilePath = (folder as NSString).appendingPathComponent(file)
                FileLog.shared.addMessage("Episode Manager: Removing stale partial download \(file)")
                StorageManager.removeItem(at: URL(fileURLWithPath: fullFilePath))
            }
        }
    }

    /// Whether the episode should be streamed via its HLS alternate enclosure.
    /// When a valid HLS stream is available we default to it; HLS is streamed directly and never cached.
    /// Requires a parseable url so this stays consistent with `urlForEpisode`, which falls back to the
    /// progressive url when the HLS string can't be turned into a `URL`.
    class func isStreamingHLS(_ episode: BaseEpisode) -> Bool {
        guard FeatureFlag.hls.enabled, let episode = episode as? Episode, let hlsUrl = episode.hlsUrl, !hlsUrl.isEmpty else {
            return false
        }
        return URL(string: hlsUrl) != nil
    }

    class func urlForEpisode(_ episode: BaseEpisode, streamingOnly: Bool = false) -> URL? {
        if !streamingOnly {
            // For local playback, prefer downloaded files
            if episode.downloaded(pathFinder: DownloadManager.shared) {
                return URL(fileURLWithPath: episode.pathToDownloadedFile(pathFinder: DownloadManager.shared))
            } else if let episode = episode as? Episode, episode.streamDownloaded(pathFinder: DownloadManager.shared) {
                return URL(fileURLWithPath: episode.pathToDownloadedFile(pathFinder: DownloadManager.shared))
            }
        }

        // For streaming or when no local files, return remote URL
        if let episode = episode as? Episode {
            // When available, default to the HLS stream over the progressive file.
            // If the HLS url is malformed, fall through to the progressive url rather than failing.
            if isStreamingHLS(episode), let hlsUrl = episode.hlsUrl, let url = URL(string: hlsUrl) {
                return url
            }
            if let url = episode.downloadUrl {
                return URL(string: url)
            }
        } else if let episode = episode as? UserEpisode {
            if let token = ServerSettings.syncingV2Token, episode.uploadStatus != UploadStatus.missing.rawValue {
                return URL(string: "\(ServerConstants.Urls.api())files/url/\(episode.uuid)?token=\(token)")
            }
        }

        return nil
    }

    class func shouldArchiveOnCompletion(episode: BaseEpisode) -> Bool {
        #if !APPCLIP
        if let episode = episode as? Episode {
            if let podcast = episode.parentPodcast(), podcast.isAutoArchiveOverridden {
                return podcast.autoArchivePlayedAfterTime == 0 && (Settings.archiveStarredEpisodes() || !episode.keepEpisode)
            }

            return Settings.autoArchivePlayedAfter() == 0 && (Settings.archiveStarredEpisodes() || !episode.keepEpisode)
        } else if let _ = episode as? UserEpisode {
            return Settings.userEpisodeRemoveFileAfterPlaying() || Settings.userEpisodeRemoveFromCloudAfterPlaying()
        }
        #endif

        return false
    }

    private class func fileSizeForEpisodes(_ episodes: [Episode]) -> UInt64 {
        var fileSize = 0 as UInt64

        let fileManager = FileManager.default
        for episode in episodes {
            do {
                let fileDict = try fileManager.attributesOfItem(atPath: episode.pathToDownloadedFile(pathFinder: DownloadManager.shared))
                fileSize += fileDict[.size] as? UInt64 ?? 0
            } catch {}
        }

        return fileSize
    }

    private class func deleteFilesForEpisodes(_ episodes: [Episode]) {
        for episode in episodes {
            deleteDownloadedFiles(episode: episode)
        }
    }

    class func hasDownloadedEpisodes() -> Bool {
        let query = "episodeStatus == \(DownloadStatus.downloaded.rawValue) LIMIT 1"
        let list = DataManager.sharedManager.findEpisodesWhere(customWhere: query, arguments: nil)
        return !list.isEmpty
    }

    private class func allDownloadedEpisodes() -> [Episode] {
        let query = "episodeStatus == \(DownloadStatus.downloaded.rawValue)"

        return DataManager.sharedManager.findEpisodesWhere(customWhere: query, arguments: nil)
    }

    private class func allDownloadEpisodesWithStatus(_ playbackStatus: PlayingStatus, includeStarred: Bool) -> [Episode] {
        var query = "episodeStatus == \(DownloadStatus.downloaded.rawValue) AND playingStatus == \(playbackStatus.rawValue)"
        if !includeStarred {
            query += " AND keepEpisode == 0"
        }

        return DataManager.sharedManager.findEpisodesWhere(customWhere: query, arguments: nil)
    }

    private class func allBufferedEpisodes() -> [Episode] {
        let query = "episodeStatus == \(DownloadStatus.downloadedForStreaming.rawValue) ORDER BY lastPlaybackInteractionDate DESC"

        return DataManager.sharedManager.findEpisodesWhere(customWhere: query, arguments: nil)
    }

    private class func deleteFilesForEpisode(_ episode: BaseEpisode) {
        let downloadManager = DownloadManager.shared
        let fileManager = FileManager.default

        // remove the download file
        do {
            try fileManager.removeItem(atPath: downloadManager.pathForEpisode(episode))
        } catch {}

        // remove any cached bufferring file
        do {
            try fileManager.removeItem(atPath: downloadManager.streamingBufferPathForEpisode(episode))
        } catch {}

        // and any temporary file in case that exists too
        do {
            try fileManager.removeItem(atPath: downloadManager.tempPathForEpisode(episode))
        } catch {}

        // the paths above are derived from the episode's current content type, which can change after a file
        // was written (renaming its expected path with it), so also remove any file still named after this
        // episode under an older extension
        if FeatureFlag.reconcileDownloadedFiles.enabled {
            removeFileVariants(for: episode.uuid, from: [downloadManager.podcastsDirectory, downloadManager.streamingBufferFolder(), downloadManager.tempDownloadFolder])
        }
    }

    private class func removeFileVariants(for uuid: String, from folders: [String]) {
        guard !uuid.isEmpty else { return }

        let fileManager = FileManager.default
        for folder in folders {
            guard let files = try? fileManager.contentsOfDirectory(atPath: folder) else { continue }
            for file in files where (file as NSString).deletingPathExtension == uuid {
                try? fileManager.removeItem(atPath: (folder as NSString).appendingPathComponent(file))
            }
        }
    }

    class func removeDownloadForEpisodes(_ episodes: [BaseEpisode]) {
        var episodesToRemoveFromQueue = episodes
        if let currentEpisode = PlaybackManager.shared.currentEpisode(), let index = episodes.firstIndex(where: { $0.uuid == currentEpisode.uuid }) {
            PlaybackManager.shared.removeIfPlayingOrQueued(episode: currentEpisode, fireNotification: true, saveCurrentEpisode: true)
            episodesToRemoveFromQueue.remove(at: index)
        }
        let uuids = episodesToRemoveFromQueue.map(\.uuid)
        PlaybackManager.shared.bulkRemoveQueued(uuids: uuids)
        var userEpisodeUuidsToDelete = [String]()
        var episodesToMarkAsNotDownloaded = [BaseEpisode]()
        for episode in episodes {
            deleteFilesForEpisode(episode)
            if let userEpisode = episode as? UserEpisode, !userEpisode.uploaded() {
                userEpisodeUuidsToDelete.append(userEpisode.uuid)
            } else {
                episodesToMarkAsNotDownloaded.append(episode)
            }
        }

        // If user episodes are only downloaded on this device delete them
        DataManager.sharedManager.deleteUserEpisodes(userEpisodeUuids: userEpisodeUuidsToDelete)
        DataManager.sharedManager.bulkUserFileDelete(baseEpisodes: episodesToMarkAsNotDownloaded)
        NotificationCenter.postOnMainThread(notification: Constants.Notifications.manyEpisodesChanged)

        analyticsHelper.bulkDeleteDownloadedEpisodes(count: episodesToRemoveFromQueue.count)
    }
}
