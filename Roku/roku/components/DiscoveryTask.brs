' Finds the Channel Two Mac app on the local network.
'
' Sends "CHANNELTWO-DISCOVER" over UDP to port 48765 (as a LAN broadcast and to a
' multicast group). A broadcasting Mac replies with JSON: {"url": "http://…/stream.m3u8", …}

sub init()
    m.top.functionName = "discover"
end sub

sub discover()
    DISCOVERY_PORT = 48765
    destinations = ["255.255.255.255", "239.255.76.67"]

    registry = CreateObject("roRegistrySection", "ChannelTwo")
    cachedUrl = ""
    if registry.exists("lastUrl") then cachedUrl = registry.read("lastUrl")

    port = CreateObject("roMessagePort")
    socket = CreateObject("roDatagramSocket")
    socket.setMessagePort(port)
    socket.setBroadcast(true)
    socket.notifyReadable(true)

    found = ""
    for attempt = 1 to 3
        for each host in destinations
            address = CreateObject("roSocketAddress")
            address.setHostName(host)
            address.setPort(DISCOVERY_PORT)
            socket.setSendToAddress(address)
            socket.sendStr("CHANNELTWO-DISCOVER")
        end for

        ' Wait up to ~700ms for an answer before asking again.
        clock = CreateObject("roTimespan")
        while found = "" and clock.totalMilliseconds() < 700
            msg = wait(100, port)
            if type(msg) = "roSocketEvent" and socket.isReadable()
                reply = ParseJson(socket.receiveStr(2048))
                if type(reply) = "roAssociativeArray" and reply.url <> invalid and reply.url <> ""
                    found = reply.url
                end if
            end if
        end while

        if found <> "" then exit for
    end for
    socket.close()

    if found <> "" and found <> cachedUrl
        registry.write("lastUrl", found)
        registry.flush()
    end if

    m.top.cachedUrl = cachedUrl
    m.top.url = found
    m.top.done = true
end sub
