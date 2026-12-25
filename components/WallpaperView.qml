pragma ComponentBehavior: Bound

import QtQuick
import QtMultimedia

// Still-image wallpaper that falls back to video playback when the Image
// can't decode the source (e.g. an .mp4 synced by `astra-airlock --sync`).
Item {
    id: root

    property url source
    property bool playing: true

    readonly property bool videoMode: source.toString() !== "" && image.status === Image.Error

    function syncPlayback() {
        if (playing && player.source.toString() !== "")
            player.play();
        else
            player.pause();
    }

    onPlayingChanged: syncPlayback()
    onVideoModeChanged: syncPlayback()

    Image {
        id: image
        anchors.fill: parent
        source: root.source
        fillMode: Image.PreserveAspectCrop
        asynchronous: true
    }

    MediaPlayer {
        id: player
        source: root.videoMode ? root.source : ""
        videoOutput: videoOut
        loops: MediaPlayer.Infinite
        onSourceChanged: root.syncPlayback()
        onMediaStatusChanged: {
            if (mediaStatus === MediaPlayer.LoadedMedia || mediaStatus === MediaPlayer.BufferedMedia)
                root.syncPlayback();
        }
        onErrorOccurred: (error, errorString) => console.warn("WallpaperView media error: " + errorString)
    }

    VideoOutput {
        id: videoOut
        anchors.fill: parent
        fillMode: VideoOutput.PreserveAspectCrop
        visible: root.videoMode
    }
}
