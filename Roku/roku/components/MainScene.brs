sub init()
    m.video = m.top.findNode("video")
    m.overlay = m.top.findNode("overlay")
    m.status = m.top.findNode("status")
    m.retryTimer = m.top.findNode("retryTimer")
    m.titleBar = m.top.findNode("titleBar")
    m.titleLabel = m.top.findNode("titleLabel")
    m.elapsedLabel = m.top.findNode("elapsedLabel")
    m.remainingLabel = m.top.findNode("remainingLabel")
    m.progress = m.top.findNode("progress")
    m.progressFill = m.top.findNode("progressFill")
    m.scrubber = m.top.findNode("scrubber")
    m.titleTimer = m.top.findNode("titleTimer")
    m.titleTimer.observeField("fire", "hideTitle")

    m.video.observeField("state", "onVideoState")
    m.retryTimer.observeField("fire", "findBroadcast")

    m.task = invalid

    ' The choice of audio tracks: see showAudioMenu.
    m.audioSwitcher = m.top.findNode("audioSwitcher")
    m.audioMenu = m.top.findNode("audioMenu")
    m.audioMenuRows = m.top.findNode("audioMenuRows")
    m.audioMenuHighlight = m.top.findNode("audioMenuHighlight")
    m.audioMenuTimer = m.top.findNode("audioMenuTimer")
    m.audioMenuTimer.observeField("fire", "hideAudioMenu")
    m.audioTracks = []       ' what the stream offers: [{ id, name }, …]
    m.audioNames = ""        ' those names, joined, to tell one set of tracks from another
    m.audioChoice = ""       ' the name of the track the viewer picked, or "" for the default
    m.audioChoiceVideo = ""  ' which video that pick was made for
    m.audioMenuIndex = 0
    m.video.observeField("availableAudioTracks", "onAudioTracks")

    ' Notices when the picture has stopped moving: see onWatchdog.
    m.tuned = false
    m.lastPosition = -1
    m.stalledFor = 0
    m.watchdog = m.top.findNode("watchdog")
    m.watchdog.observeField("fire", "onWatchdog")
    m.watchdog.control = "start"

    ' Follows the Mac app's remote: see RemoteTask.
    m.streamUrl = ""
    m.epoch = ""
    m.remote = CreateObject("roSGNode", "RemoteTask")
    m.remote.observeField("epoch", "onRemoteEpoch")
    m.remote.observeField("title", "onRemoteTitle")
    m.remote.observeField("elapsed", "onRemoteProgress")
    m.remote.control = "RUN"
    m.searches = 0
    m.triedCachedUrl = false

    m.top.setFocus(true)
end sub

sub onLaunchUrl()
    url = m.top.launchUrl
    if url <> invalid and url <> ""
        tuneTo(url)
    else
        findBroadcast()
    end if
end sub

' Asks the local network where the broadcast is.
sub findBroadcast()
    m.retryTimer.control = "stop"
    m.tuned = false
    if m.task <> invalid then m.task.unobserveField("done")

    if m.searches = 0 then showStatus("Looking for a broadcast…")
    m.searches = m.searches + 1

    m.task = CreateObject("roSGNode", "DiscoveryTask")
    m.task.observeField("done", "onDiscoveryDone")
    m.task.control = "RUN"
end sub

sub onDiscoveryDone()
    url = m.task.url
    cachedUrl = m.task.cachedUrl

    if url <> ""
        m.triedCachedUrl = false
        tuneTo(url)
    else if cachedUrl <> "" and not m.triedCachedUrl
        ' Nobody answered; try the last stream we watched before giving up.
        m.triedCachedUrl = true
        tuneTo(cachedUrl)
    else
        m.triedCachedUrl = false
        showStatus("No broadcast found." + chr(10) + "Start broadcasting from Channel Two on your Mac.")
        m.retryTimer.control = "start"
    end if
end sub

sub tuneTo(url as string)
    m.retryTimer.control = "stop"
    if m.task <> invalid then m.task.unobserveField("done")
    m.video.control = "stop"
    hideAudioMenu()

    if url <> m.streamUrl
        m.streamUrl = url
        m.epoch = ""
        m.remote.url = statusUrlFor(url)
    end if

    content = CreateObject("roSGNode", "ContentNode")
    content.url = url
    content.streamFormat = "hls"
    content.live = true
    content.title = "Channel Two"

    print "[ChannelTwo] tuning in to "; url
    showStatus("Tuning in…")
    m.video.content = content
    m.video.control = "play"
    m.tuned = true
    m.lastPosition = -1
    m.stalledFor = 0
end sub

sub onVideoState()
    state = m.video.state
    print "[ChannelTwo] video "; state; " "; m.video.errorMsg
    if state = "playing"
        m.overlay.visible = false
        m.searches = 0
    else if state = "error" or state = "finished"
        ' The broadcast stopped or isn't up yet: keep looking until it is.
        m.video.control = "stop"
        m.tuned = false
        showStatus("The broadcast isn't available right now. Retrying…")
        m.retryTimer.control = "start"
    end if
end sub

' The Mac app's status lives next to the stream: http://host:port/stream.m3u8 -> http://host:port/current
function statusUrlFor(url as string) as string
    lastSlash = 0
    i = Instr(1, url, "/")
    while i > 0
        lastSlash = i
        i = Instr(i + 1, url, "/")
    end while
    return Left(url, lastSlash) + "current"
end function

' The Mac app's remote moved the broadcast (next, previous, seek): the stream starts afresh
' from there, so tune in again rather than play out what's left of the old one.
sub onRemoteEpoch()
    epoch = m.remote.epoch
    moved = epoch <> "" and m.epoch <> "" and epoch <> m.epoch
    m.epoch = epoch
    if moved and m.streamUrl <> ""
        print "[ChannelTwo] the broadcast moved (epoch "; epoch; ")"
        tuneTo(m.streamUrl)
    end if
end sub

' Once a second while tuned in: if the picture hasn't moved for a while (the player can get
' stuck without reporting an error, for instance when the stream changes under it), tune in again.
sub onWatchdog()
    if not m.tuned then return

    position = m.video.position
    if m.video.state = "playing" and position <> m.lastPosition
        m.lastPosition = position
        m.stalledFor = 0
        return
    end if

    m.stalledFor = m.stalledFor + 1
    if m.stalledFor >= 10
        print "[ChannelTwo] no progress for 10s (video "; m.video.state; "): tuning in again"
        tuneTo(m.streamUrl)
    end if
end sub

' A button was pressed while watching: say what's playing, and how far through it is, for a few seconds.
sub showTitle()
    title = m.remote.title
    if title = "" then title = "Channel Two"
    m.titleLabel.text = title
    showAudioSwitcher()
    showProgress()
    m.titleBar.visible = true
    m.titleTimer.control = "stop"
    m.titleTimer.control = "start"
end sub

sub hideTitle()
    m.titleBar.visible = false
end sub

' Keep the title current if the broadcast moves on while it's showing.
sub onRemoteTitle()
    if m.titleBar.visible and m.remote.title <> "" then m.titleLabel.text = m.remote.title
end sub

' Keep the progress bar moving while it's showing.
sub onRemoteProgress()
    if m.titleBar.visible then showProgress()
end sub

sub showProgress()
    TRACK_WIDTH = 1420

    m.elapsedLabel.text = m.remote.elapsed
    m.remainingLabel.text = m.remote.remaining

    ' Without a known length there's nothing to draw a bar against.
    m.progress.visible = (m.remote.remaining <> "")
    played = TRACK_WIDTH * m.remote.fraction
    m.progressFill.width = played
    m.scrubber.translation = [played - 12, -12]
end sub

' The stream says which audio tracks it has (more than one for, say, a film with a commentary).
sub onAudioTracks()
    tracks = []
    names = ""
    available = m.video.availableAudioTracks
    if available <> invalid
        for i = 0 to available.count() - 1
            track = available[i]
            name = ""
            if track.Name <> invalid then name = track.Name
            if name = "" and track.Language <> invalid then name = track.Language
            number = i + 1
            if name = "" then name = "Track " + number.toStr()
            tracks.push({ id: track.Track, name: name })
            names = names + name + chr(10)
        end for
    end if
    m.audioTracks = tracks
    print "[ChannelTwo] audio tracks: "; names

    if names <> m.audioNames or m.remote.video <> m.audioChoiceVideo
        ' A different video: back to its default track. (The player starts there on its own.)
        m.audioNames = names
        m.audioChoice = ""
        hideAudioMenu()
    else if m.audioChoice <> ""
        ' The same video again (tuned in afresh after a skip within it): keep the viewer's pick.
        for each track in tracks
            if track.name = m.audioChoice then m.video.audioTrack = track.id
        end for
    end if
    if m.titleBar.visible then showAudioSwitcher()
end sub

' Which of m.audioTracks is playing: the viewer's pick, or else the one the player says it's on.
function audioIndex() as integer
    current = m.video.currentAudioTrack
    for i = 0 to m.audioTracks.count() - 1
        track = m.audioTracks[i]
        if m.audioChoice <> "" and track.name = m.audioChoice then return i
        if m.audioChoice = "" and current <> invalid and track.id = current then return i
    end for
    return 0
end function

' The switcher in the bar that OK brings up: "Audio:  <  English  >".
sub showAudioSwitcher()
    if m.audioTracks.count() < 2
        m.audioSwitcher.visible = false
        return
    end if
    m.audioSwitcher.text = "Audio:  <  " + m.audioTracks[audioIndex()].name + "  >"
    m.audioSwitcher.visible = true
end sub

' Left or right while the bar is up: on to the next (or previous) audio track.
sub switchAudio(by as integer)
    count = m.audioTracks.count()
    track = m.audioTracks[(audioIndex() + by + count) mod count]
    print "[ChannelTwo] audio: "; track.name
    m.audioChoice = track.name
    m.audioChoiceVideo = m.remote.video
    m.video.audioTrack = track.id
end sub

' * was pressed while watching: offer the audio tracks, if there's a choice.
sub showAudioMenu()
    ROW_HEIGHT = 64
    if m.audioTracks.count() < 2
        showTitle()
        return
    end if

    ' Start on the track that's playing.
    m.audioMenuIndex = audioIndex()

    m.audioMenuRows.removeChildrenIndex(m.audioMenuRows.getChildCount(), 0)
    for i = 0 to m.audioTracks.count() - 1
        row = m.audioMenuRows.createChild("Label")
        row.text = m.audioTracks[i].name
        row.font = "font:MediumSystemFont"
        row.width = 640
        row.height = ROW_HEIGHT
        row.vertAlign = "center"
        row.translation = [0, i * ROW_HEIGHT]
    end for
    m.audioMenu.height = 100 + m.audioTracks.count() * ROW_HEIGHT + 24
    moveAudioMenu(0)

    hideTitle()
    m.audioMenu.visible = true
end sub

sub moveAudioMenu(by as integer)
    count = m.audioTracks.count()
    if count = 0 then return
    m.audioMenuIndex = (m.audioMenuIndex + by + count) mod count
    m.audioMenuHighlight.translation = [20, 100 + m.audioMenuIndex * 64]
    m.audioMenuTimer.control = "stop"
    m.audioMenuTimer.control = "start"
end sub

sub chooseAudio()
    track = m.audioTracks[m.audioMenuIndex]
    if track <> invalid
        print "[ChannelTwo] audio: "; track.name
        m.audioChoice = track.name
        m.audioChoiceVideo = m.remote.video
        m.video.audioTrack = track.id
    end if
    hideAudioMenu()
end sub

sub hideAudioMenu()
    m.audioMenuTimer.control = "stop"
    m.audioMenu.visible = false
end sub

sub showStatus(text as string)
    m.status.text = text
    m.overlay.visible = true
end sub

function onKeyEvent(key as string, press as boolean) as boolean
    ' OK / Play retries immediately while waiting.
    if press and (key = "OK" or key = "play") and m.overlay.visible
        findBroadcast()
        return true
    end if
    if not press then return false

    ' The audio menu, while it's up: up/down to move, OK to choose, anything else puts it away.
    if m.audioMenu.visible
        if key = "up"
            moveAudioMenu(-1)
        else if key = "down"
            moveAudioMenu(1)
        else if key = "OK"
            chooseAudio()
        else
            hideAudioMenu()
        end if
        return true
    end if

    ' * offers the choice of audio tracks, when what's playing has more than one.
    if key = "options"
        showAudioMenu()
        return true
    end if

    ' OK while watching shows the title and progress of what's playing (and hides them again).
    if key = "OK"
        if m.titleBar.visible
            m.titleTimer.control = "stop"
            hideTitle()
        else
            showTitle()
        end if
        return true
    end if

    ' So do the arrows and the playback buttons, which also keep it up while it's showing.
    ' (Back isn't included: it leaves the app.)
    ' While the bar is up, left and right also switch audio track, when there's a choice of them.
    if m.titleBar.visible and m.audioTracks.count() > 1
        if key = "left" then switchAudio(-1)
        if key = "right" then switchAudio(1)
    end if
    showsTitle = { up: true, down: true, left: true, right: true, play: true, fastforward: true, rewind: true }
    if showsTitle.doesExist(key)
        showTitle()
        return true
    end if
    return false
end function
