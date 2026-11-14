' Channel Two: tunes in to the live stream broadcast by the Channel Two Mac app.
'
' The stream is found in one of two ways:
'   1. The Mac app launches this app with a "streamUrl" parameter
'      (POST http://<roku>:8060/launch/dev?streamUrl=...).
'   2. Otherwise the app searches the local network for the Mac app (see DiscoveryTask).

sub Main(args as dynamic)
    screen = CreateObject("roSGScreen")
    port = CreateObject("roMessagePort")
    screen.setMessagePort(port)

    ' Delivers "streamUrl" when the Mac app tunes us in while we're already running.
    input = CreateObject("roInput")
    input.setMessagePort(port)

    scene = screen.CreateScene("MainScene")
    screen.show()

    ' Setting this field (even to "") tells the scene to start.
    scene.launchUrl = streamUrlFrom(args)

    while true
        msg = wait(0, port)
        msgType = type(msg)
        if msgType = "roSGScreenEvent"
            if msg.isScreenClosed() then return
        else if msgType = "roInputEvent"
            if msg.isInput()
                url = streamUrlFrom(msg.getInfo())
                if url <> "" then scene.launchUrl = url
            end if
        end if
    end while
end sub

function streamUrlFrom(params as dynamic) as string
    if type(params) <> "roAssociativeArray" then return ""
    url = params.streamUrl
    if url = invalid then return ""
    url = url.toStr()
    if url <> ""
        ' Remember it as a fallback for the next launch.
        registry = CreateObject("roRegistrySection", "ChannelTwo")
        registry.write("lastUrl", url)
        registry.flush()
    end if
    return url
end function
