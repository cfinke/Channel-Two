' Follows the Mac app's web remote.
'
' Once a second, asks the Mac app for its status (GET http://…/current), which includes
' "epoch": a number that changes whenever the broadcast jumps somewhere else (next,
' previous, seek) and viewers should tune in afresh. Reports it to the scene through
' the "epoch" field, along with the "title" of what's playing and how far through it is.

sub init()
    m.top.functionName = "follow"
end sub

sub follow()
    port = CreateObject("roMessagePort")
    failures = 0

    while true
        url = m.top.url
        if url <> ""
            epoch = ""
            transfer = CreateObject("roUrlTransfer")
            transfer.setUrl(url)
            transfer.setMessagePort(port)
            if transfer.asyncGetToString()
                msg = wait(3000, port)
                if type(msg) = "roUrlEvent"
                    if msg.getResponseCode() = 200
                        reply = ParseJson(msg.getString())
                        if type(reply) = "roAssociativeArray" and reply.epoch <> invalid
                            epoch = reply.epoch.toStr()
                            if reply.video <> invalid then m.top.video = reply.video.toStr()
                            m.top.title = titleFrom(reply)
                            reportProgress(reply)
                        end if
                    end if
                else
                    transfer.asyncCancel()
                end if
            end if

            if epoch <> ""
                failures = 0
                m.top.epoch = epoch
            else
                ' Ride out a blip before reporting that the Mac app has gone away.
                failures = failures + 1
                if failures >= 5
                    m.top.epoch = ""
                    m.top.title = ""
                    m.top.remaining = ""
                    m.top.elapsed = ""
                end if
            end if
        end if
        sleep(1000)
    end while
end sub

' The title the Mac app reports, or (for a Mac app that only reports the file name)
' the file name without its extension.
function titleFrom(reply as object) as string
    if GetInterface(reply.title, "ifString") <> invalid and reply.title <> "" then return reply.title
    if GetInterface(reply.name, "ifString") = invalid then return ""

    name = reply.name
    lastDot = 0
    i = Instr(1, name, ".")
    while i > 0
        lastDot = i
        i = Instr(i + 1, name, ".")
    end while
    if lastDot > 1 then return Left(name, lastDot - 1)
    return name
end function

' Reports how far through the current file the broadcast is, from the position and
' duration (in seconds) the Mac app reports.
sub reportProgress(reply as object)
    if reply.position = invalid
        m.top.remaining = ""
        m.top.elapsed = ""
        return
    end if
    position = Int(reply.position)
    if position < 0 then position = 0

    duration = 0
    if reply.duration <> invalid then duration = Int(reply.duration)
    if duration > 0
        if position > duration then position = duration
        m.top.fraction = position / duration
        m.top.remaining = "-" + clock(duration - position)
    else
        m.top.fraction = 0
        m.top.remaining = ""
    end if
    m.top.elapsed = clock(position)
end sub

' 754 -> "12:34"; 3725 -> "1:02:05"
function clock(seconds as integer) as string
    hours = seconds \ 3600
    minutes = (seconds mod 3600) \ 60
    secs = seconds mod 60

    secsText = secs.toStr()
    if secs < 10 then secsText = "0" + secsText
    if hours = 0 then return minutes.toStr() + ":" + secsText

    minutesText = minutes.toStr()
    if minutes < 10 then minutesText = "0" + minutesText
    return hours.toStr() + ":" + minutesText + ":" + secsText
end function
