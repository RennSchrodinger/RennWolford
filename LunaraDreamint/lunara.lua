-- LUNARA DREAMINT Android agent. Standard Lua 5.2 / LuaJ, NOT a Roblox script.
-- Host on GitHub as LunaraDreamint/lunara.lua. Keep lnrsession.lua in the executor.
local M = {api_version=1,version="0.5.0-dev",controller={},policy={},split={}}
local C,S=M.controller,M.split
local prepared,freeform={},false
local function host(op,input) return android.call(op,input or {}) end
local function fail(message,kind) return host("fail",{message=message,kind=kind}) end
local function has(s,n) return s~=nil and s:find(n,1,true)~=nil end
local function ends(s,n) return s:sub(-#n)==n end
local function q(s) return "'"..tostring(s):gsub("'","'\\''").."'" end
local function copy(a,b)
    local r={};for k,v in pairs(a)do r[k]=v end
    for k,v in pairs(b or {})do r[k]=v end;return r
end
local function check(c,pkg) return host("check",{pkg=pkg or c.pkg}) end
local function now() return host("now") end
local function elapsed() return host("elapsed") end
local function pause(ms) return host("sleep",{ms=ms}) end
local function run(c,cmd,timeout,pkg)
    check(c,pkg);return host("exec",{pkg=pkg or c.pkg,command=cmd,timeout=timeout or 12})
end
local function match(text,pattern) return host("match",{text=text or "",pattern=pattern}) end
local function quoted(s) return "\\Q"..s.."\\E" end
local function diagnostic(c,stage) host("diagnostic",{pkg=c.pkg,stage=stage}) end
local function response(c,stage,r) host("response",{pkg=c.pkg,stage=stage,code=r.code,text=r.text}) end
local function running(c,pkg) return host("running",{pkg=pkg or c.pkg}) end
local function process(c) return host("process",{pkg=c.pkg}) end
local function snapshot(c,pkg) return host("snapshot",{pkg=pkg or c.pkg}) end
local function reporter() return host("reporter") end
local function command(c,action) host("session_command",{pkg=c.pkg,action=action}) end
local function accepted(r)
    return r.code==0 and #match(r.text,[=[(?im)(?:^|\s)(?:Error\s+type\s+\d+\b|Error\s*:|[\w.$]*Exception\b|Permission Denial\b|Status:\s*(?:error|timeout)|unable to resolve Intent\b)]=])==0
end
local function frontOnly(r) return has((r.text or ""):lower(),"current task has been brought to the front") end
local function delivered(r)
    if not accepted(r) or frontOnly(r)then return false end
    local t=(r.text or ""):lower()
    return has(t,"intent has been delivered")or has(t,"starting: intent")or has(t,"status: ok")
end
local function rejected(r) return r.failure=="NONE" and(r.text or "")~=""and(frontOnly(r)or not accepted(r)) end
local function activityPattern(pkg,complete)
    return [=[(?m)^([^\r\n]*?)ActivityRecord\{[^\r\n]*?\bu0\s+]=]..quoted(pkg)
        ..[=[/([A-Za-z0-9_.$]+)[^\r\n]*?\bt(\d+)(?=[\s}])]=]..(complete and[=[[^\r\n]*]=]or"")
end
local function native(s)return ends(s,".ActivityNativeMain")or s=="ActivityNativeMain"end
local function resettable(s)
    return ends(s,".ActivityMain")or ends(s,".MainActivity")or ends(s,".ActivitySplash")or ends(s,".ActivityProtocolLaunch")
end
local function records(dump,pkg)
    local order,byId={},{}
    for _,r in ipairs(match(dump,activityPattern(pkg,true)))do
        local label,component,id=r[2],r[3],tonumber(r[4])
        if not has(label,"Paused")and not has(r[1],"finishing=true")then
            local rank=has(label,"topResumedActivity")and 100 or has(label,"mResumedActivity")and 90 or-1
            local history=match(label,[=[Hist #(\d+):]=])
            if rank<0 and#history>0 then rank=math.max(1,60-tonumber(history[1][2]))end
            if rank>=0 and id then
                local previous=byId[id];if not previous then order[#order+1]=id end
                if not previous or rank>previous.rank then byId[id]={id=id,rank=rank,component=component}
                elseif rank==previous.rank and component~=previous.component then byId[id]={id=id,rank=rank,component="AMBIGUOUS"}end
            end
        end
    end
    local result={};for _,id in ipairs(order)do result[#result+1]=byId[id]end;return result
end
local function selectNative(tasks)
    local selected,rank,tie=-1,-1,false
    for _,task in ipairs(tasks)do if native(task.component)then
        if task.rank>rank then selected,rank,tie=task.id,task.rank,false elseif task.rank==rank then tie=true end
    end end
    return tie and-1 or selected
end
local function readyTask(stacks,dump,pkg)
    local tasks=records(dump,pkg);if#tasks>0 then return selectNative(tasks)end
    if has(dump,"ACTIVITY MANAGER ACTIVITIES")then return-1 end
    local fallback={}
    for line in(stacks.."\n"):gmatch("([^\r\n]*)\r?\n")do
        if#match(line,[=[\buserId=0\b]=])>0 then
            local r=match(line,[=[\btaskId=(\d+):\s*]=]..quoted(pkg)..[=[/([A-Za-z0-9_.$]+)]=])
            if#r>0 then
                local component,valid=r[1][3],true
                if has(line,"topActivity=")then
                    local top=match(line,"topActivity=ComponentInfo\\{"..quoted(pkg)..[=[/([A-Za-z0-9_.$]+)\}]=])
                    if#top==0 then valid=false else component=top[1][2]end
                end
                if valid then fallback[#fallback+1]={id=tonumber(r[1][2]),rank=1,component=component}end
            end
        end
    end
    return selectNative(fallback)
end
local function rankActivity(label,component)
    if has(label,"mLastPausedActivity")or ends(component,"ActivitySplash")or ends(component,"ActivityProtocolLaunch")then return-1 end
    return(has(label,"topResumedActivity")and 40 or has(label,"mResumedActivity")and 30 or has(label,"Hist #")and 10 or 0)+(ends(component,"ActivityNativeMain")and 5 or 0)
end
local function layoutTask(dump,pkg,wanted)
    local best,id,component=-1,-1,""
    for _,r in ipairs(match(dump,activityPattern(pkg,false)))do
        local rank,task=rankActivity(r[2],r[3]),tonumber(r[4])
        if rank>best and(not wanted or task==wanted)then best,id,component=rank,task,pkg.."/"..r[3]end
    end
    return id,component
end
local function isFreeform(dump,id)
    return#match(dump,[=[(?m)^\s*(?:\*\s*)?Task\{[^\n]*#]=]..id..[=[\b[^\n]*\bmode=freeform\b]=])>0
end
function S.slots(a)
    local count,f,density=a.count,a.frame,a.density;local result={}
    if count<=1 then return result end
    local landscape,columns=f.right-f.left>f.bottom-f.top,1
    if count==2 or count==3 then columns=landscape and count or 1
    elseif landscape then columns=count==4 and 2 or count<=6 and 3 or count<=8 and 4 or math.ceil(math.sqrt(count*1.6))
    else columns=count<=6 and 2 or math.ceil(math.sqrt(count/1.6))end
    local rows=math.ceil(count/columns);local edge=math.max(4,math.floor(6*density+.5));local gap=math.max(8,edge*2)
    local left,top,right,bottom=f.left+edge,f.top+edge,f.right-edge,f.bottom-edge;local cell=0
    for row=0,rows-1 do
        local items=math.min(columns,count-cell)
        local rowTop=top+math.floor(row*(bottom-top)/rows);local rowBottom=top+math.floor((row+1)*(bottom-top)/rows)
        for col=0,items-1 do
            local colLeft=left+math.floor(col*(right-left)/items);local colRight=left+math.floor((col+1)*(right-left)/items)
            local b={colLeft+(col==0 and 0 or math.floor(gap/2)),rowTop+(row==0 and 0 or math.floor(gap/2)),
                colRight-(col==items-1 and 0 or math.floor((gap+1)/2)),rowBottom-(row==rows-1 and 0 or math.floor((gap+1)/2))}
            if b[3]<=b[1]or b[4]<=b[2]then return fail("Too many app windows for this display.")end
            result[#result+1]=b;cell=cell+1
        end
    end
    return result
end
S.ready_task=function(a)return readyTask(a.stacks or"",a.dump or"",a.pkg)end
S.task_records=function(a)return records(a.dump or"",a.pkg)end
S.layout_task=function(a)return(layoutTask(a.dump or"",a.pkg))end
S.accepted=accepted;S.delivered=delivered
local function mode(count)return count>1 and 5 or 1 end
local function launcher(pkg,count)
    return"am start --user 0 --windowingMode "..mode(count).." -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -p "..q(pkg).." -f 0x10200000"
end
local function psCommand(pkg,url,id,count,direct,protocol)
    local base="am start --user 0 --task "..id
    if not direct then base=base.." --windowingMode "..mode(count).." -W"end
    if protocol then base=base.." -n "..q(pkg.."/com.roblox.client.ActivityProtocolLaunch")elseif direct then base=base.." -p "..q(pkg)end
    base=base.." -a android.intent.action.VIEW -c android.intent.category.BROWSABLE"
    if protocol or direct then base=base.." -c android.intent.category.DEFAULT"end
    base=base.." -d "..q(url);if not protocol and not direct then base=base.." -p "..q(pkg)end
    return base.." -f 0x10000000"
end
local function a10Command(pkg,url,fallback)
    return"am start --user 0 -n "..q(pkg.."/com.roblox.client.ActivityProtocolLaunch").." -a android.intent.action.VIEW"
        ..(fallback and""or" -c android.intent.category.BROWSABLE -c android.intent.category.DEFAULT").." -d "..q(url).." -f 0x10000000"
end
S.launcher=function(a)return launcher(a.pkg,a.count)end
S.ps_command=function(a)return psCommand(a.pkg,a.url,a.task,a.count,a.direct,a.protocol)end
local function normal(c)
    local r=run(c,c.profile=="A12+"and launcher(c.pkg,1)or"monkey -p "..q(c.pkg).." -c android.intent.category.LAUNCHER 1",15)
    if r.code~=0 or has(r.text,c.profile=="A12+"and"Error:"or"No activities found")then fail("Could not open app. [E103]")end
end
function C.close(c)
    check(c);host("forget",{pkg=c.pkg});local r=run(c,"am force-stop "..q(c.pkg),12)
    if r.code~=0 then return fail("Could not close app. [E102]")end
    host("stopped",{pkg=c.pkg});return true
end
local function readTasks(c)
    local r=run(c,"pids=$(pidof "..q(c.pkg).." 2>/dev/null); code=$?; printf '__LNR_A12_PROCESS__%s:%s\\n' \"$code\" \"$pids\"; am stack list; printf '\\n__LNR_A12_ACTIVITIES__\\n'; dumpsys activity activities && printf '\\n__LNR_A12_END__\\n'",12)
    local text=r.text or"";local split=text:find("__LNR_A12_ACTIVITIES__",1,true)
    if r.code~=0 or not split or not ends(text,"__LNR_A12_END__")then return fail("A12 task read incomplete. [E110]")end
    local proc="UNKNOWN";local pid=match(text,[=[(?m)^__LNR_A12_PROCESS__(\d+):([^\r\n]*)$]=])
    if#pid>0 then
        local code=tonumber(pid[1][2]);local valid=#match(pid[1][3],[=[^\s*\d+(?:\s+\d+)*\s*$]=])>0
        if code==0 and valid then proc="RUNNING"elseif code==1 and pid[1][3]:match("^%s*$")then proc="STOPPED"end
    end
    return text:sub(1,split-1),text:sub(split+#"__LNR_A12_ACTIVITIES__"),proc
end
local function participants(c)
    local result,seen={},{};local function add(pkg)if pkg and not seen[pkg]then seen[pkg]=true;result[#result+1]=pkg end end
    for _,pkg in ipairs(c.planned or{})do add(pkg)end
    local dump=run(c,"dumpsys activity activities",12).text
    for _,pkg in ipairs(host("packages"))do if running(c,pkg)and layoutTask(dump,pkg)>=0 then add(pkg)end end
    add(c.pkg);return result
end
local function taskId(c,pkg)
    local dump=run(c,"dumpsys activity activities",12,pkg).text
    if prepared[pkg]then local id,component=layoutTask(dump,pkg,prepared[pkg]);if id>=0 and component~=""then return id end end
    return(layoutTask(dump,pkg))
end
local function enable(c)
    if freeform then return end
    local r=run(c,"settings put global enable_freeform_support 1; settings put global force_resizable_activities 1",8)
    if not accepted(r)then return fail("Could not enable app windows. [E104]")end;freeform=true
end
local function promote(c,members)
    enable(c);local dump=run(c,"dumpsys activity activities",12).text
    for _,pkg in ipairs(members)do if running(c,pkg)and not prepared[pkg]then
        local id,component=layoutTask(dump,pkg)
        if id>=0 and not isFreeform(dump,id)then
            local nativeTop=false;for _,task in ipairs(records(dump,pkg))do if task.id==id and native(task.component)then nativeTop=true end end
            if not nativeTop then return fail("Grid waiting for current game activity.")end
            run(c,"am task resizeable "..id.." 2",8,pkg)
            local r=run(c,"am start --user 0 --task "..id.." --windowingMode 5 --activity-single-top --activity-reorder-to-front -n "..q(component),10,pkg)
            if not accepted(r)then return fail("Could not arrange app windows. [E104]")end
        end
    end end
end
function C.resize_now(c)
    local members=c.members;if#members<=1 then return true end;enable(c)
    if c.promote then promote(c,members);if c.promote_only then return true end;if c.settle~=false then pause(400)end end
    local frame=host("frame");local slots=S.slots({count=#members,frame=frame,density=c.density})
    for i,pkg in ipairs(members)do if running(c,pkg)then
        local id=taskId(c,pkg);if id>=0 then
            local b=slots[i];local coordinate=id.." "..b[1].." "..b[2].." "..b[3].." "..b[4]
            run(c,"am task resizeable "..id.." 2",8,pkg)
            local r=run(c,"am task resize "..coordinate,10,pkg)
            if not accepted(r)then r=run(c,"cmd activity task resize "..coordinate,10,pkg)end
            if not accepted(r)then return fail("Could not arrange app windows. [E104]")end
        end
    end end;return true
end
local function resize(c,members,promoteWindows,settle)
    members=host("included",{packages=members})
    return host("grid",copy(c,{members=members,action="resize_now",promote=promoteWindows,settle=settle}))
end
local function awaitA12(c)
    local deadline=now()+40000
    repeat
        check(c)
        if running(c)then
            local id=readyTask(run(c,"am stack list",8).text,"",c.pkg)
            if id<0 then id=readyTask("",run(c,"dumpsys activity activities",8).text,c.pkg)end
            if id>=0 then return id end
        end
        pause(1000)
    until now()>=deadline
    return fail("App startup is not ready. Open Roblox and retry. [E107]")
end
local function prepare(c,targets,members,restart)
    targets=host("included",{packages=targets});if#targets==0 then return end
    freeform=false;enable(c)
    local ok,err=pcall(function()
        for _,pkg in ipairs(targets)do check(c,pkg);prepared[pkg]=nil;if restart then C.close(copy(c,{pkg=pkg}))end end
        local ready={};local first=true
        for _,pkg in ipairs(targets)do
            check(c,pkg);if first then pause(1000);first=false end
            local r=run(c,"am start --user 0 -n "..q(pkg.."/com.roblox.client.startup.ActivitySplash"),15,pkg)
            if r.code~=0 or has(r.text,"Error:")then fail("Could not open app. [E103]")end
            ready[pkg]=awaitA12(copy(c,{pkg=pkg}))
        end
        -- All targets finish normal startup before the first freeform promotion.
        for _,pkg in ipairs(targets)do
            check(c,pkg);run(c,"am task resizeable "..ready[pkg].." 2",8,pkg)
            local r=run(c,"am start --user 0 --windowingMode 5 --activity-reorder-to-front -n "..q(pkg.."/com.roblox.client.startup.ActivitySplash"),10,pkg)
            if r.code~=0 or has(r.text,"Error:")then fail("Could not arrange app windows. [E104]")end
            pause(1000)
        end
        check(c);pause(2000);for pkg,id in pairs(ready)do prepared[pkg]=id end;resize(c,members,true,true)
    end)
    if not ok then for _,pkg in ipairs(targets)do prepared[pkg]=nil end;error(err,0)end
end
function C.prepare(c)
    reporter();for _,pkg in ipairs(c.targets or{})do host("authorize",{pkg=pkg})end
    if c.profile~="A12+"then return true end
    local members=participants(c);if#members>1 then prepare(c,c.targets,members,true)end;return true
end
function C.open(c)
    check(c);reporter();command(c,"OPEN")
    if c.profile=="A12+"then
        local members=participants(c)
        if#members<=1 then normal(c)else
            local ok,err=pcall(prepare,c,{c.pkg},members,false);prepared[c.pkg]=nil;if not ok then error(err,0)end
        end
    else normal(c)end;return true
end
function C.restore_fullscreen(c)
    local dump,pkg=c.dump,c.members[1];local id,component=layoutTask(dump,pkg)
    if isFreeform(dump,id)then
        local nativeTop=false;for _,task in ipairs(records(dump,pkg))do if task.id==id and native(task.component)then nativeTop=true end end
        if not nativeTop then return fail("Window update waiting for current game activity.")end
        if component~=""then
            local r=run(c,"am start --user 0 --task "..id.." --windowingMode 1 --activity-single-top --activity-reorder-to-front -n "..q(component),10,pkg)
            if not accepted(r)then return fail("Could not restore normal app window. [E104]")end
        end
    end;return true
end
function C.reflow(c)
    if c.profile~="A12+"then return true end
    local active={};local dump=run(c,"dumpsys activity activities",12).text
    for _,pkg in ipairs(host("packages"))do if running(c,pkg)and layoutTask(dump,pkg)>=0 then active[#active+1]=pkg end end
    if#active==1 then return host("grid",copy(c,{members=active,action="restore_fullscreen",dump=dump}))end
    return resize(c,active,true,true)
end
local function remove(c,id,keep,wasRejected)
    check(c);if keep<0 and snapshot(c).ingame then return fail("Healthy game preserved. Task reset cancelled.")end
    local removed=host("remove_task",{pkg=c.pkg,task=id,keep=keep,rejected=wasRejected})
    diagnostic(c,"TASK "..id..(removed and" REMOVED"or" PRESERVED · REMOVAL NOT VERIFIED"))
    if removed then prepared[c.pkg]=nil end;return removed
end
local function deliver(c,id,count,direct)
    local function current()local stacks,dump,p=readTasks(c);return p=="RUNNING"and readyTask(stacks,dump,c.pkg)==id end
    check(c);if not current()then return"CANCELLED"end
    local r=run(c,psCommand(c.pkg,c.url,id,count,direct,false),12);response(c,direct and"DIRECT INJECT"or"A12 ORIGINAL",r)
    if delivered(r)then return"SENT"end
    if not rejected(r)then return"UNKNOWN"end
    check(c);if not current()then return"CANCELLED"end
    local nativeUrl=host("native_url",{url=c.url});if nativeUrl==""then nativeUrl=c.url end
    r=run(c,psCommand(c.pkg,nativeUrl,id,count,direct,true),12);response(c,direct and"DIRECT PROTOCOL"or"A12 PROTOCOL",r)
    if delivered(r)then return"SENT"end
    return rejected(r)and"REJECTED"or"UNKNOWN"
end
local function deliverChecked(c,id,count)
    local result=deliver(c,id,count,false)
    if result=="CANCELLED"then return fail("A12 task changed. PS request cancelled. [E110]")end
    if result=="UNKNOWN"then diagnostic(c,"DELIVERY UNKNOWN · VERIFY SESSION BEFORE RETRY");return fail("PS delivery pending.","pending")end
    return result=="SENT",result=="REJECTED"
end
local function a10(c)
    diagnostic(c,"CHECKING APP")
    if not running(c)then diagnostic(c,"OPENING NORMAL");C.close(c);normal(c)end
    local deadline=now()+16000
    while now()<deadline and not running(c)do check(c);pause(500)end
    if not running(c)then return fail("App did not start. [E110]")end
    diagnostic(c,"STARTUP DELAY 1500MS");pause(1500);check(c)
    local nativeUrl=host("native_url",{url=c.url});local r={code=1,text="",failure="NONE"}
    if nativeUrl~=""then diagnostic(c,"SENDING NATIVE PS");r=run(c,a10Command(c.pkg,nativeUrl,false),12);response(c,"NATIVE",r)end
    if not accepted(r)or frontOnly(r)then
        check(c);diagnostic(c,"SENDING ORIGINAL PS");r=run(c,a10Command(c.pkg,c.url,true),12);response(c,"ORIGINAL",r)
    end
    if not accepted(r)or frontOnly(r)then return fail("PS delivery was not confirmed. [E105]")end
    diagnostic(c,"REQUEST SENT · GAME ENTRY NOT YET CONFIRMED");return true
end
local function rejoinA12(c)
    local rebuilt,opened,leftover,leftoverSince=false,false,-1,0
    local p=process(c);if p~="RUNNING"and p~="STOPPED"then return fail("Could not confirm A12 app process. [E110]")end
    if p=="STOPPED"then check(c);opened=true;normal(c)end
    local deadline,repaired=elapsed()+40000,false
    while true do
        repeat
            check(c);local stacks,dump,proc=readTasks(c);local id=readyTask(stacks,dump,c.pkg)
            if id>=0 and proc=="RUNNING"then
                check(c);local s,d,current=readTasks(c)
                if current~="RUNNING"or readyTask(s,d,c.pkg)~=id then return fail("A12 task changed before PS delivery. [E110]")end
                local removed=0
                for _,duplicate in ipairs(records(d,c.pkg))do
                    if duplicate.id~=id and not native(duplicate.component)and resettable(duplicate.component)and removed<3 and snapshot(c).ingame then
                        check(c);if remove(c,duplicate.id,id,false)then removed=removed+1 end
                    end
                end
                local members=participants(c);local gridReady=true
                if#members>1 then gridReady=host("grid",copy(c,{members=members,action="resize_now",promote=true,promote_only=true,settle=false}))end
                local count=gridReady and#members or 1;local sent,wasRejected=deliverChecked(c,id,count)
                if not sent then
                    check(c)
                    if not wasRejected or rebuilt or snapshot(c).ingame then return fail("PS delivery was not confirmed. Existing game preserved. [E106]")end
                    rebuilt=true;remove(c,id,-1,true);check(c);normal(c)
                    local replacement=awaitA12(c)
                    if not deliverChecked(c,replacement,count)then return fail("PS delivery was not confirmed after task reset. [E106]")end
                end
                if gridReady and#members>1 then resize(c,members,false,false)end
                diagnostic(c,"REQUEST SENT · GAME ENTRY NOT YET CONFIRMED");return true
            end
            local report=snapshot(c);local tasks=records(dump,c.pkg)
            local loading=report.fresh and(report.state=="LOADING"or report.state=="TELEPORTING")
            if id<0 and not opened and not rebuilt and#tasks==1 and not loading and not report.ingame then
                local task=tasks[1]
                if ends(task.component,".ActivityMain")or ends(task.component,".MainActivity")then
                    if leftover~=task.id then leftover,leftoverSince=task.id,elapsed()
                    elseif elapsed()-leftoverSince>=2000 then
                        check(c);rebuilt=true;remove(c,task.id,-1,false);check(c);normal(c);leftover=-1;deadline=elapsed()+40000
                    end
                else leftover=-1 end
            else leftover=-1 end
            if elapsed()>=deadline then break end
            pause(200)
        until elapsed()>=deadline
        check(c)
        local report=snapshot(c);local stacks,dump,proc=readTasks(c);local tasks=records(dump,c.pkg)
        local loading=report.fresh and(report.state=="LOADING"or report.state=="TELEPORTING")
        if not repaired and not rebuilt and not report.ingame and not loading and proc=="RUNNING"and#tasks==1
            and(ends(tasks[1].component,".ActivityMain")or ends(tasks[1].component,".MainActivity"))then
            repaired,rebuilt=true,true;remove(c,tasks[1].id,-1,false);check(c);normal(c);deadline=elapsed()+40000
        else return fail("A12 activity is not ready for Rejoin. Existing app kept running. [E110]")end
    end
end
local function validJoin(c)
    check(c);if not host("valid_url",{url=c.url})then return fail("Invalid server link.")end
    if c.profile~="A10"and c.profile~="A12+"then return fail("Android 11 is not supported.")end
end
function C.join(c)
    validJoin(c);host("diagnostic_begin",{pkg=c.pkg,url=c.url});diagnostic(c,"PREPARING SESSION REPORTER");reporter();command(c,"JOIN")
    if c.profile=="A10"then return a10(c)end
    local ok,result=pcall(rejoinA12,c);prepared[c.pkg]=nil;if not ok then error(result,0)end;return result
end
function C.join_running(c)
    validJoin(c);if not running(c)then return fail("App stopped before the server link was sent. [E110]")end
    command(c,"JOIN");if c.profile=="A12+"then return rejoinA12(c)end
    local nativeUrl=host("native_url",{url=c.url});local primary=nativeUrl~=""and nativeUrl or c.url
    local r=run(c,a10Command(c.pkg,primary,false),12)
    if not accepted(r)and primary~=c.url then r=run(c,a10Command(c.pkg,c.url,true),12)end
    if not accepted(r)then return fail("Server link could not be sent. [E105]")end;return true
end
function C.await_ready(c)
    local deadline,stableSince,previous,observations=now()+40000,0,-1,0
    while now()<deadline do
        check(c);local stacks=c.profile=="A12+"and run(c,"am stack list",8).text or""
        local dump=run(c,"dumpsys activity activities",8).text;local id=-1
        if c.profile=="A12+"then id=readyTask(stacks,dump,c.pkg)else
            local best=-1
            for _,r in ipairs(match(dump,activityPattern(c.pkg,false)))do
                local component,label=r[3],r[2]
                if not ends(component,"ActivitySplash")and not ends(component,"ActivityProtocolLaunch")then
                    local score=has(label,"topResumedActivity")and 3 or has(label,"mResumedActivity")and 2 or has(label,"Hist #")and 1 or-1
                    if score>best then id,best=tonumber(r[4]),score end
                end
            end
        end
        if id>=0 and running(c)then
            if previous~=id then previous,stableSince,observations=id,now(),0 end
            observations=observations+1;if observations>=2 and now()-stableSince>=2000 then return id end
        else previous,stableSince,observations=-1,0,0 end
        pause(750)
    end
    return fail("App opened but is not ready for the server link. [E110]")
end
function C.inject(c)
    validJoin(c);host("diagnostic_begin",{pkg=c.pkg,url=c.url});diagnostic(c,"DIRECT INJECT · VERIFYING EXISTING TASK")
    if not running(c)then return fail("Open the target app before Inject PS.")end
    local id=-1
    if c.profile=="A12+"then local stacks,dump=readTasks(c);id=readyTask(stacks,dump,c.pkg)else
        local dump=run(c,"dumpsys activity activities",12).text;local best=-1
        for _,r in ipairs(match(dump,activityPattern(c.pkg,false)))do
            local label=r[2];local score=has(label,"topResumedActivity")and 3 or has(label,"mResumedActivity")and 2 or has(label,"Hist #")and 1 or-1
            if score>best then id,best=tonumber(r[4]),score end
        end
    end
    if id<0 then return fail("No active app task. Open the target app first. [E108]")end
    reporter();command(c,"INJECT");check(c)
    if not running(c)then return fail("Target app stopped. Open it before Inject PS. [E108]")end
    if c.profile=="A12+"then
        local result=deliver(c,id,1,true)
        if result=="CANCELLED"then return fail("A12 task changed. Inject cancelled. [E110]")end
        if result=="UNKNOWN"then return fail("PS delivery pending.","pending")end
        if result~="SENT"then return fail("PS request could not be confirmed. [E109]")end
    else
        local nativeUrl=host("native_url",{url=c.url});if nativeUrl==""then nativeUrl=c.url end
        local r=run(c,psCommand(c.pkg,nativeUrl,id,1,true,true),12);response(c,"DIRECT INJECT",r)
        if not delivered(r)then return fail("PS request could not be sent. [E109]")end
    end;return true
end
function C.join_key(c)
    validJoin(c);if c.profile~="A12+"then return C.join(c)end
    reporter();host("authorize",{pkg=c.pkg})
    local ok,result=pcall(function()
        C.close(c);normal(c);local deadline=now()+40000
        while now()<deadline and not running(c)do check(c);pause(500)end
        if not running(c)then return fail("App did not start.")end
        local id=C.await_ready(c);if not deliverChecked(c,id,1)then return fail("PS delivery was not confirmed. [E106]")end
        return true
    end)
    prepared[c.pkg]=nil;if not ok then error(result,0)end;return result
end
-- Per-instance policy state stays in the downloaded Lua, never in an APK fallback.
local policyInstances={}
local function fresh(s,t)return s and s.updated>0 and s.updated>=t-20000 and s.updated<=t+5000 end
local function ingame(s,t)return fresh(s,t)and s.state=="IN GAME"and s.user>0 and s.place>0 and s.job~=""end
local function sameSession(a,b)return a and b and a.user==b.user and a.place==b.place and a.job==b.job end
local function sameTarget(a,b)return a and b and a.user==b.user and a.place==b.place and(a.privateServer==""or a.privateServer==b.privateServer)end
local function retain(entries,packages)
    local keep={};for _,pkg in ipairs(packages or{})do keep[pkg]=true end
    for pkg in pairs(entries)do if pkg~="__sequence"and not keep[pkg]then entries[pkg]=nil end end
end
local function newEntry(defaults)local e={};for k,v in pairs(defaults)do e[k]=v end;return e end
local Session={}
local function clearCandidate(e)e.candidate=nil;e.stableSince=0;e.samples=0;e.lastCandidateUpdate=0 end
local function clearLock(e)e.phase="";e.indicator="OFF";e.deadline=0;clearCandidate(e)end
local function stable(e,s,t)
    if not sameSession(s,e.candidate)or s.state~=e.candidate.state or s.privateServer~=e.candidate.privateServer
        or s.started~=e.candidate.started or t<e.stableSince or s.updated<e.lastCandidateUpdate then
        clearCandidate(e);e.candidate=s;e.stableSince=t
    end
    if s.updated>e.lastCandidateUpdate then e.samples=e.samples+1;e.lastCandidateUpdate=s.updated end
    return e.samples>=2 and t-e.stableSince>=5000
end
local function sessionEntry(entries,pkg)
    if not entries[pkg]then entries[pkg]={revision=-1,authorization=0,completedAuthorization=0,deadline=0,sentAt=0,
        phase="",indicator="OFF",stableSince=0,lastCandidateUpdate=0,samples=0}end;return entries[pkg]
end
local function sessionResult(e,action,baseline)return{action=action or"",indicator=e.indicator,baseline=baseline}end
function Session.indicator(entries,a)local e=entries[a.pkg];if not e or a.revision~=nil and e.revision~=a.revision then return"WAITING"end;return e.indicator end
function Session.clear(entries,a)entries[a.pkg]=nil end
function Session.retain(entries,a)retain(entries,a.packages)end
function Session.ownsRecovery(entries,a)local e=entries[a.pkg];return e~=nil and e.phase~=""end
function Session.evaluate(entries,a)
    local c,s,t,auth=a.config,a.session,a.now,a.authorization
    local e=sessionEntry(entries,a.pkg)
    if e.revision~=c.revision then clearLock(e);e.revision=c.revision end
    if not c.lock then clearLock(e)end
    if auth~=e.authorization then e.authorization=auth;e.phase="";clearCandidate(e)end
    if a.suspended then
        clearCandidate(e)
        if not c.lock then e.indicator="OFF"
        elseif e.phase~=""then e.indicator=e.phase=="FAILED"and"FAILED"or"RECOVERING"
        else e.indicator=c.baseline and ingame(s,t)and sameSession(c.baseline,s)and sameTarget(c.baseline,s)and"LOCKED"or"WAITING"end
        return sessionResult(e)
    end
    if c.lock and c.baseline and fresh(s,t)and s.user>0 and s.user~=c.baseline.user then clearLock(e);return{action="ACCOUNT_CHANGED",indicator="OFF"}end
    if e.phase~=""then
        local confirmed=ingame(s,t)and s.updated>e.sentAt and(not c.baseline or sameTarget(c.baseline,s))
        if confirmed and stable(e,s,t)then
            e.completedAuthorization=auth;e.phase="";e.indicator=c.lock and"LOCKED"or"OFF"
            return sessionResult(e,"",c.lock and s or nil)
        end
        if confirmed then e.indicator="RECOVERING";return sessionResult(e)end
        if e.phase=="FAILED"then e.indicator=c.lock and"FAILED"or"OFF";return sessionResult(e)end
        if t>=e.deadline then
            local wrong=ingame(s,t)and s.updated>e.sentAt and c.baseline and not sameTarget(c.baseline,s)
            if e.phase=="INJECT"and c.lock and c.hasPs and wrong and stable(e,s,t)then return{action="REJOIN",indicator="RECOVERING"}end
            if e.phase=="INJECT"and wrong then e.indicator="RECOVERING";return sessionResult(e)end
            clearCandidate(e);e.phase="FAILED";e.indicator=c.lock and"FAILED"or"OFF"
        else clearCandidate(e);e.indicator=c.lock and"RECOVERING"or"OFF"end
        return sessionResult(e)
    end
    if auth>0 and e.completedAuthorization~=auth and t-auth<90000 then
        local acceptable=ingame(s,t)and s.updated>auth and(not c.baseline or sameTarget(c.baseline,s))
        if acceptable and stable(e,s,t)then
            e.completedAuthorization=auth;e.indicator=c.lock and"LOCKED"or"OFF"
            return sessionResult(e,"",c.lock and s or nil)
        end
        if not acceptable then clearCandidate(e)end
        e.indicator=c.lock and"WAITING"or"OFF";return sessionResult(e)
    end
    if c.lock then
        if not c.hasPs then e.indicator="WAITING";return sessionResult(e)end
        if not c.baseline then
            e.indicator="WAITING"
            if ingame(s,t)and stable(e,s,t)then e.indicator="LOCKED";return sessionResult(e,"",s)end
            if not ingame(s,t)then clearCandidate(e)end
        elseif ingame(s,t)and sameSession(c.baseline,s)and sameTarget(c.baseline,s)then e.indicator="LOCKED";clearCandidate(e)
        elseif fresh(s,t)and s.user==c.baseline.user and s.place>0 and s.job~=""and s.state=="TELEPORTING"then
            e.indicator="WAITING";if stable(e,s,t)then return{action="INJECT",indicator="RECOVERING"}end
        elseif ingame(s,t)then
            e.indicator="WAITING";if stable(e,s,t)then return{action="INJECT",indicator="RECOVERING"}end
        else e.indicator="WAITING";clearCandidate(e)end
    else e.indicator="OFF"end
    return sessionResult(e)
end
function Session.sent(entries,a)
    local e=sessionEntry(entries,a.pkg);e.phase=a.action=="INJECT"and"INJECT"or"REJOIN";e.sentAt=a.now
    e.deadline=a.now+(a.action=="INJECT"and 25000 or 90000);e.authorization=a.authorization
    clearCandidate(e);e.indicator="RECOVERING"
end
function Session.failed(entries,a)
    local e=entries[a.pkg];if not e then return end
    if a.authorization~=nil then e.authorization=a.authorization;clearCandidate(e)end
    e.phase="FAILED";e.indicator="FAILED"
end
local PolicyKinds={session=Session}
function M.policy.call(a)
    local key=a.kind..":"..a.id
    if not policyInstances[key]then policyInstances[key]={}end
    local module=PolicyKinds[a.kind]
    if not module or not module[a.method]then return fail("Agent policy method is unavailable. [E601]")end
    return module[a.method](policyInstances[key],a.args or{})
end
local Startup={}
local function clearEvidence(e)e.firstFailure=0;e.failureSamples=0;e.firstStopped=0;e.stoppedSamples=0;e.lastEvidence=0 end
local function startupEntry(revision)
    return{revision=revision,observedCommand=0,due=0,deadline=0,firstFailure=0,firstStopped=0,lastEvidence=0,
        failureSamples=0,stoppedSamples=0,attempts=0,initialDone=false,awaiting=false,inFlight=false,psDelivered=false,state="WAITING"}
end
function Startup.status(entries,a)local e=entries[a.pkg];return e and e.state or""end
function Startup.operation(entries,a)
    local e=entries[a.pkg];if not e then return""end
    if e.state=="LOADING"then return e.psDelivered and"PS SENT · WAITING GAME"or"WAITING SESSION"end
    if e.state=="REQUEST SENT"then return"PS SENT · WAITING GAME"end
    if e.state=="WAITING"then return"REJOIN PENDING"end
    if e.state=="HEALTHY"or e.state=="SESSION UNKNOWN"or e.state=="PROCESS UNKNOWN"then return""end
    return e.state
end
function Startup.clear(entries,a)entries[a.pkg]=nil end
function Startup.retain(entries,a)retain(entries,a.packages)end
function Startup.evaluate(entries,a)
    if not a.enabled then entries[a.pkg]=nil;return""end
    local e=entries[a.pkg];local cmd,s,r,t=a.command,a.session,a.runtime,a.now
    if not e or e.revision~=a.revision then
        e=startupEntry(a.revision);e.due=t+math.max(2000,a.scanSeconds*1000)+a.delaySeconds*1000;e.observedCommand=cmd.at
        if cmd.at>0 and t-cmd.at<90000 then e.deadline=cmd.at+90000 end
        if cmd.isLaunch and t-cmd.at<90000 then e.initialDone=true;e.awaiting=true;e.attempts=1;e.deadline=cmd.at+90000;e.state="LOADING"
        elseif cmd.kind=="CLOSE"then e.initialDone=true end
        entries[a.pkg]=e
    end
    if e.inFlight then e.observedCommand=cmd.at;clearEvidence(e);return""end
    if cmd.at~=e.observedCommand then
        e.observedCommand=cmd.at;clearEvidence(e)
        if cmd.isLaunch then e.psDelivered=false;e.initialDone=true;e.awaiting=true;e.attempts=1;e.deadline=cmd.at+90000;e.state="LOADING"
        elseif cmd.at>0 then
            if cmd.kind=="CLOSE"then e.attempts=0;e.initialDone=true;e.awaiting=false end
            e.deadline=cmd.at+90000;e.state="WAITING"
        end
    end
    if e.state=="PS SEND FAILED"then return""end
    if ingame(s,t)and r.process=="RUNNING"then e.initialDone=true;e.awaiting=false;e.attempts=0;e.state="HEALTHY";clearEvidence(e);return""end
    if a.suspended then clearEvidence(e);return""end
    if r.process=="UNKNOWN"then e.state="PROCESS UNKNOWN";clearEvidence(e);return""end
    if e.state=="FAILED"then return""end
    local confirmation=math.max(2000,a.scanSeconds*1000)
    if r.process=="STOPPED"then
        if e.attempts>=2 then e.state="FAILED";return""end
        if e.firstStopped==0 or e.lastEvidence>0 and t-e.lastEvidence>confirmation+10000 then e.firstStopped=t;e.stoppedSamples=0 end
        if r.observedAt~=e.lastEvidence then e.stoppedSamples=e.stoppedSamples+1 end
        e.lastEvidence=r.observedAt;e.state="REJOIN PENDING"
        return e.stoppedSamples>=2 and t-e.firstStopped>=confirmation+a.delaySeconds*1000 and"START"or""
    end
    e.firstStopped=0;e.stoppedSamples=0
    if t<e.deadline then e.state="LOADING";return""end
    local transition=fresh(s,t)and(s.state=="LOADING"or s.state=="TELEPORTING")
    if not e.initialDone then
        if transition and e.deadline==0 then e.deadline=t+90000;e.state="LOADING";return""end
        if t<e.due then return""end
        return"START"
    end
    if not e.awaiting then e.state="SESSION UNKNOWN";clearEvidence(e);return""end
    if e.attempts>=2 then e.state="FAILED";return""end
    local disconnected=fresh(s,t)and s.state=="DISCONNECTED"
    local absent=r.taskKnown and not r.hasTask and r.visibility=="HIDDEN"
    local hidden=r.taskKnown and r.hasTask and r.visibility=="HIDDEN"
    if absent or disconnected or hidden then
        if e.firstFailure==0 or e.lastEvidence>0 and t-e.lastEvidence>confirmation+10000 then e.firstFailure=t;e.failureSamples=0 end
        if r.observedAt~=e.lastEvidence then e.failureSamples=e.failureSamples+1 end
        e.lastEvidence=r.observedAt;e.state=(absent or disconnected)and"START FAILED"or"BACKGROUND"
        if e.failureSamples>=2 and t-e.firstFailure>=confirmation then return(absent or disconnected)and"RESTART"or"RESTORE"end
    else clearEvidence(e);e.state="SESSION UNKNOWN"end
    return""
end
function Startup.sent(entries,a)
    local e=entries[a.pkg];if not e then return end
    if not e.inFlight then e.attempts=e.attempts+1 end
    e.inFlight=false;e.psDelivered=true;e.initialDone=true;e.awaiting=true;e.observedCommand=a.commandAt
    e.deadline=a.now+90000;e.state="LOADING";clearEvidence(e)
end
function Startup.failed(entries,a)local e=entries[a.pkg];if e then e.state="FAILED"end end
function Startup.begin(entries,a)
    local e=entries[a.pkg];if not e then return end
    e.attempts=e.attempts+1;e.psDelivered=false;e.initialDone=true;e.awaiting=true;e.inFlight=true;e.observedCommand=a.commandAt;e.state="OPENING";clearEvidence(e)
end
function Startup.stage(entries,a)local e=entries[a.pkg];if e then e.state=a.value end end
function Startup.sendFailed(entries,a)
    local e=entries[a.pkg];if not e then return end
    e.inFlight=false;e.psDelivered=false;e.observedCommand=a.commandAt;e.state="PS SEND FAILED";clearEvidence(e)
end
function Startup.openOnly(entries,a)
    local e=entries[a.pkg];if not e then return end
    e.inFlight=false;e.psDelivered=false;e.observedCommand=a.commandAt;e.initialDone=true;e.awaiting=false;e.state="PS NOT SET"
end
PolicyKinds.startup=Startup
local Disconnect={}
local function disconnectPolicy(error)
    local text=(error.message or""):lower()
    if#match(text,[=[(?i)\b(banned|ban|suspended|suspension|unauthorized|dibanned|diblokir)\b|not (?:authorized|permitted)|access denied|no permission|tidak (?:diizinkan|memiliki izin)|akses ditolak]=])>0 or error.code==264 then return 3 end
    for _,word in ipairs({"connection lost","lost connection","koneksi terputus","network","jaringan","server shutdown","server restart","server ditutup","server dimatikan"})do if has(text,word)then return 2 end end
    return 1
end
function Disconnect.policy(entries,a)return disconnectPolicy(a.error)end
function Disconnect.clear(entries,a)
    if a.pkg then entries[a.pkg]=nil else for k in pairs(entries)do if k~="__sequence"then entries[k]=nil end end end
end
function Disconnect.retain(entries,a)retain(entries,a.packages)end
function Disconnect.owns(entries,a)local e=entries[a.pkg];return e~=nil and e.fault~=nil end
function Disconnect.token(entries,a)local e=entries[a.pkg];return e and e.fault and e.token or 0 end
function Disconnect.current(entries,a)local e=entries[a.pkg];return a.token~=0 and e~=nil and e.token==a.token and e.fault~=nil and e.kind~=3 end
function Disconnect.user(entries,a)local e=entries[a.pkg];return Disconnect.current(entries,a)and e.fault.user or 0 end
function Disconnect.arriving(entries,a)
    local e=entries[a.pkg];return Disconnect.current(entries,a)and ingame(a.report,a.wall)and sameTarget(e.target,a.report)
        and a.report.updated>math.max(e.fault.updated,e.sentWall)
end
local function disconnectEntry(a)
    return{auto=a.auto,executor=a.executor,command=a.command.at,token=0,first=0,lastSample=0,due=0,sentWall=0,deadline=0,
        healthySince=0,candidateSince=0,lastUpdate=0,lastAttempt=0,ps=a.ps,fingerprint="",kind=0,attempts=0,samples=0,
        healthySamples=0,flight=false,verifying=false}
end
function Disconnect.observe(entries,a)
    local pkg,s,cmd,wall,t=a.pkg,a.session,a.command,a.wall,a.elapsed
    if not a.enabled then entries[pkg]=nil;return end
    local e=entries[pkg]
    if not e or e.auto~=a.auto or e.executor~=a.executor or e.ps~=a.ps then e=disconnectEntry(a);entries[pkg]=e end
    if e.command~=cmd.at then
        if not e.flight then e=disconnectEntry(a);entries[pkg]=e end
        e.command=cmd.at
    end
    if fresh(s,wall)and s.user>0 and e.fault and s.user~=e.fault.user then entries[pkg]=nil;return end
    if ingame(s,wall)then
        if not e.fault then
            if e.healthySince==0 then e.healthySince=t end
            if e.kind==2 and t-e.healthySince>=60000 then e.attempts=0 end
            return
        end
        local target=sameTarget(e.target,s)and s.updated>math.max(e.fault.updated,e.sentWall)
        if not target or e.flight then e.candidate=nil;e.healthySamples=0;return end
        if not sameSession(s,e.candidate)then e.candidate=s;e.candidateSince=t;e.lastUpdate=0;e.healthySamples=0 end
        if s.updated~=e.lastUpdate then e.healthySamples=e.healthySamples+1 end
        e.lastUpdate=s.updated
        if e.healthySamples>=2 and t-e.candidateSince>=5000 then e.fault=nil;e.flight=false;e.verifying=false;e.healthySince=t end
        return
    end
    e.healthySince=0;e.candidate=nil;e.healthySamples=0
    if not fresh(s,wall)or s.state~="DISCONNECTED"or s.user<=0 or s.place<=0 or s.job==""then return end
    local event=s.error.present and s.error.at or s.updated
    if math.floor(event/1000)<math.floor(cmd.at/1000)or s.updated<=cmd.at then return end
    if not e.fault then
        local next=disconnectPolicy(s.error);local fingerprint=s.user..":"..next..":"..s.error.code
        local repeatKick=next==1 and fingerprint==e.fingerprint and e.lastAttempt>0 and t-e.lastAttempt<600000
        if fingerprint~=e.fingerprint or t-e.lastAttempt>=600000 then e.attempts=0 end
        if repeatKick then e.attempts=math.max(1,e.attempts)end
        e.fingerprint=fingerprint;e.kind=next;e.fault=s;e.target=s;e.first=t;e.samples=1;e.lastSample=t;e.sentWall=0;e.due=t
        entries.__sequence=(entries.__sequence or 0)+1;e.token=entries.__sequence
    elseif event>(e.fault.error.present and e.fault.error.at or e.fault.updated)then
        e.fault=s;local next=disconnectPolicy(s.error);if next==3 or next==1 then e.kind=next end
    end
    if disconnectPolicy(s.error)==3 then e.kind=3;e.flight=false;e.verifying=false end
    if t-e.lastSample>=1000 then e.samples=e.samples+1;e.lastSample=t end
end
function Disconnect.failed(entries,a)
    if not Disconnect.current(entries,a)then return end
    local e=entries[a.pkg];e.flight=false;e.verifying=false;e.command=a.commandAt;e.due=a.elapsed+(e.attempts<=1 and 10000 or 30000)
end
function Disconnect.due(entries,a)
    local e=entries[a.pkg];if not e or not e.fault or e.flight or e.kind==3 then return false end
    if e.verifying then
        if a.elapsed<e.deadline then return false end
        Disconnect.failed(entries,{pkg=a.pkg,token=e.token,commandAt=e.command,elapsed=a.elapsed})
    end
    local r=a.runtime
    return a.networkReady and r~=nil and(r.process=="RUNNING"or r.process=="STOPPED")and e.samples>=2
        and a.elapsed-e.first>=2000 and a.elapsed>=e.due and e.attempts<(e.kind==1 and 1 or 3)
end
function Disconnect.begin(entries,a)
    if not Disconnect.current(entries,a)or not Disconnect.due(entries,a)then return false end
    local e=entries[a.pkg];e.flight=true;e.verifying=false;e.attempts=e.attempts+1;e.lastAttempt=a.elapsed;e.sentWall=a.wall;return true
end
function Disconnect.sent(entries,a)
    if not Disconnect.current(entries,a)then return end
    local e=entries[a.pkg];e.flight=false;e.verifying=true;e.command=a.commandAt;e.deadline=a.elapsed+90000
end
PolicyKinds.disconnect=Disconnect
-- ADDITIONAL_POLICY_MODULES
-- The APK supplies clocks/evidence and executes effects. Timing and command
-- sequence choices stay here, so GitHub updates do not require APK rebuilding.
local Monitor={}
function Monitor.due(entries,a)
    if not a.enabled then return false end
    local previous=entries[a.task] or a.previous or 0
    return a.now-previous>=math.max(0,a.interval or 0)
end
function Monitor.completed(entries,a)entries[a.task]=a.now end
function Monitor.startup_steps(entries,a)
    local steps={"check"}
    if a.controlled and a.hasPs then
        return {"check","stage:SENDING PS","check","send","stage:REQUEST SENT"}
    end
    if a.openFirst or a.controlled then
        steps[#steps+1]="stage:OPENING";steps[#steps+1]="check";steps[#steps+1]="open"
    end
    if not a.hasPs then steps[#steps+1]="stage:PS NOT SET";return steps end
    for _,step in ipairs({"stage:WAITING READY","check","ready","stage:SENDING PS","check","send","stage:REQUEST SENT"})do steps[#steps+1]=step end
    return steps
end
PolicyKinds.monitor=Monitor
-- Get Key workflow: Android supplies OCR, task/root and HTTP primitives.
M.key={}
local function keyStatus(text)host("status",{text=text})end
local function keyCloseApps()
    for _,pkg in ipairs(host("packages"))do host("check");if host("running",{pkg=pkg})then host("close",{pkg=pkg})end end
end
local function keyCapture(helper)
    keyStatus("Getting Link")
    local deadline=elapsed()+180000;local nextOcr,nextUi,taps,tapped=0,0,0,false
    while elapsed()<deadline do
        host("check",{pkg=helper})
        local link=host("current_link");if link~=""then return link end
        link=host("observed_link",{tapped=tapped});if link~=""then return link end
        local t=elapsed()
        if tapped and t>=nextUi then link=host("visible_link");if link~=""then return link end;nextUi=elapsed()+10000 end
        if t>=nextOcr and taps<8 then
            local points=host("ocr");local point=points.receive or points.fallback
            if point then
                local result=host("tap",{x=point[1],y=point[2],tapped=tapped})
                if result.link~=""then return result.link end
                if result.tapped then taps=taps+1;if points.receive then tapped=true;nextUi=elapsed()+5000 end end
            end
            nextOcr=elapsed()+(tapped and 12000 or 4000)
        end
        pause(500)
    end
    return fail(tapped and"Key link was not captured. Enter it manually."or"Receive Key button was not found within 180 seconds.")
end
local function keyReturn()
    keyStatus("Getting Key");keyCloseApps()
    local listed="\n"..host("exec",{command="pm list packages",timeout=20}).text:gsub("\r","").."\n"
    for _,pkg in ipairs({"com.android.chrome","com.chrome.beta","com.chrome.dev","com.chrome.canary","org.chromium.chrome","org.chromium.chrome.stable"})do
        if has(listed,"\npackage:"..pkg.."\n")then host("exec",{command="am force-stop "..q(pkg),timeout=10})end
    end
    if not host("exec",{command="am start -f 0x34000000 -n "..q(host("app_package").."/.MainActivity"),timeout=12}).ok then return fail("Could not return to LUNARA. [E201]")end
end
function M.key.run(a)
    host("key_setup")
    local targets,installed=host("included",{packages=a.targets}),host("packages")
    if#targets==0 then return fail("Select apps first.")end
    local contains={};for _,pkg in ipairs(installed)do contains[pkg]=true end
    if not contains[a.helper]then return fail("Selected app is no longer available.")end
    for _,pkg in ipairs(targets)do if not contains[pkg]then return fail("Selected app is no longer available.")end end
    local auth=a.authLink or"";local manual=auth~="";local ps=""
    if manual then
        if not host("valid_auth",{url=auth})then return fail("Incomplete key link. Paste a fresh auth link.")end
    else
        ps=host("ps",{pkg=a.helper})
        if not host("valid_url",{url=ps})then return fail("Choose a server for the selected app.")end
        keyStatus("Getting Link");keyCloseApps()
    end
    local authorization
    for attempt=1,(manual and 1 or 2)do
        host("check")
        if not manual then
            if attempt>1 and host("running",{pkg=a.helper})then host("close",{pkg=a.helper})end
            host("capture_start")
            local ok,result=pcall(function()host("join_key",{pkg=a.helper,url=ps});return keyCapture(a.helper)end)
            host("capture_end")
            if not ok then error(result)end
            auth=result;keyReturn()
        end
        host("check");keyStatus("Getting Key")
        local result=host("resolve",{url=auth})
        if result.ok then authorization=result;break end
        if manual then return fail(result.message.." Paste a fresh auth link.")end
        if attempt==2 then return fail(result.message.." Try Get Key again.")end
        keyStatus("Getting Fresh Link")
    end
    if not authorization then return fail("No key response received.")end
    targets=host("included",{packages=targets})
    if#targets==0 then return fail("Selected apps were hidden. Get Key stopped.")end
    if not authorization.hwid then keyStatus("Injecting Token");host("inject_token",{token=authorization.token,packages=targets})end
    host("authorized",{packages=targets,hwid=authorization.hwid})
    keyStatus(authorization.hwid and"HWID Authorized"or"Token Injected");pause(1300)
    local rejoin={}
    for _,pkg in ipairs(targets)do if host("auto_rejoin",{pkg=pkg})and host("valid_url",{url=host("ps",{pkg=pkg})})then rejoin[#rejoin+1]=pkg end end
    local profile=host("profile")
    if profile=="A12+"then host("planned",{packages=rejoin})end
    local count=0
    local ok,result=pcall(function()
        if profile=="A12+"then keyStatus("Preparing app windows");host("prepare",{packages=rejoin})end
        for _,pkg in ipairs(rejoin)do
            host("check")
            if host("matches",{pkg=pkg})then
                if profile=="A10"then
                    local untilTime=now()+host("delay")*1000
                    while now()<untilTime do host("check");pause(math.min(250,untilTime-now()))end
                end
                keyStatus("Rejoining "..(count+1).."/"..#rejoin)
                host("join",{pkg=pkg,url=host("ps",{pkg=pkg})});count=count+1
            end
        end
    end)
    host("planned",{clear=true})
    if not ok then error(result)end
    return authorization.hwid and("HWID authorized · Rejoined "..count)or("Token injected · "..#targets.." apps · Rejoined "..count)
end
return M
