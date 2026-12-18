-- Run with Lua 5.1+; no server, network, desktop or filesystem writes are used.
local template = assert(arg[1], "adapter template path required")
local epoch = 1700000000000
local key = string.rep("a",64)
local function fixture(desktop, options)
    options = options or {}
    local f = {time=epoch, calls={}, packets={}, writes=0, fail=false, desktop=desktop}
    f.stamp=epoch; f.width=1920; f.height=1080; f.key=key
    libs={
        data={timestamp=function() return options.seconds and f.time/1000 or f.time end},
        fs={
            combine=function(a,b) return a .. "/" .. b end,
            read=function()
                if f.bad then return f.bad end
                return string.format("%.0f OK session=1 console=1 desktop=%s image=%dx%d bytes=20 cursor=12,34 key=%s",
                    f.stamp, f.desktop, f.width, f.height, f.key)
            end,
            exists=function() return not f.missing end,
            write=function() f.writes=f.writes+1 end
        },
        screen={
            capture=function(x,y,w,h,update,monitor)
                f.calls[#f.calls+1]={x,y,w,h,update,monitor}
                if f.fail then error("native unavailable") end
                return {x=0,y=0,w=1920,h=1080,image="stock-image"}
            end,
            monitors=function() if f.monitorFail then error("no monitor") end; return 2 end
        },
        mouse={position=function() return 7,8 end},
        server={update=function(...) f.packets[#f.packets+1]={...} end}
    }
    events={}; actions={}
    assert(loadfile(template))()
    f.focus=events.focus
    f.update=actions.update
    function f:last() return self.packets[#self.packets][1] end
    function f:request(update) self.update(1,2,300,200,update,0) end
    return f
end
local count=0
local function test(name, run)
    run(); count=count+1; print("PASS: " .. name)
end
test("normal desktop uses native capture and preserves later delta arguments",function()
    local f=fixture("Default"); f:request(true)
    assert(f:last().image=="stock-image" and f.calls[1][5]==false)
    f:request(true); assert(f.calls[2][1]==1 and f.calls[2][5]==true and f.calls[2][6]==0)
end)
test("Winlogon uses SYSTEM JPEG and cursor without invoking native capture",function()
    local f=fixture("Winlogon"); f:request(true)
    assert(#f.calls==0 and f:last().w==1920 and f:last().image:match("frame%-native.jpg$"))
    assert(f.packets[1][2].x==12 and f.packets[1][2].y==34 and f.writes==1)
end)
test("unchanged JPEG omits image bytes; changed JPEG is sent",function()
    local f=fixture("Winlogon"); f:request(true); f:request(true)
    assert(f:last().image==nil)
    f.key=string.rep("b",64); f:request(true); assert(f:last().image)
end)
test("unlock attempts a full native frame then resumes delta updates",function()
    local f=fixture("Winlogon"); f:request(true)
    f.desktop="Default"; f:request(true)
    assert(f:last().image=="stock-image" and f.calls[1][5]==false)
    f:request(true); assert(f.calls[2][5]==true)
end)
test("refocusing resets JPEG state and forces a complete frame",function()
    local f=fixture("Winlogon"); f:request(true); f:request(true)
    assert(f:last().image==nil); f.focus(); f:request(true); assert(f:last().image)
end)
test("seconds and milliseconds timestamps are both accepted",function()
    for _,seconds in ipairs({true,false}) do
        local f=fixture("Winlogon",{seconds=seconds}); f:request(false)
        assert(#f.calls==0 and f:last().image)
    end
end)
test("stale and far-future metadata cannot supply a fallback image",function()
    for _,offset in ipairs({-6000,6000}) do
        local f=fixture("Winlogon"); f.stamp=f.time+offset; f.fail=true; f:request(true)
        assert(f:last().w==0 and f:last().image==nil)
    end
end)
test("malformed metadata is rejected",function()
    local f=fixture("Winlogon"); f.bad="not a descriptor"; f.fail=true; f:request(true)
    assert(f:last().w==0 and f:last().image==nil)
end)
test("oversized metadata is rejected",function()
    local f=fixture("Winlogon"); f.width=32768; f.height=32768; f.fail=true; f:request(true)
    assert(f:last().w==0 and f:last().image==nil)
end)
test("missing image is rejected",function()
    local f=fixture("Winlogon"); f.missing=true; f.fail=true; f:request(true)
    assert(f:last().w==0 and f:last().image==nil)
end)
test("native failure on Default can use a fresh SYSTEM fallback",function()
    local f=fixture("Default"); f.fail=true; f:request(false)
    assert(#f.calls==1 and f:last().image:match("frame%-native.jpg$"))
end)
test("missing native monitor enumeration still advertises a console monitor",function()
    local f=fixture("Winlogon"); f.monitorFail=true; f.focus()
    assert(f:last().id=="monitors" and f:last().index==1)
end)
print("PASS: " .. count .. " Lua routing tests; synthetic descriptors/images only")
