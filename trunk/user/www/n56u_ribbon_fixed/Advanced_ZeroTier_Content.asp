<!DOCTYPE html>
<html>
<head>
<title><#Web_Title#> - ZeroTier</title>
<meta http-equiv="Content-Type" content="text/html; charset=utf-8">
<meta http-equiv="Pragma" content="no-cache">
<meta http-equiv="Expires" content="-1">
<link rel="shortcut icon" href="images/favicon.ico">
<link rel="icon" href="images/favicon.png">
<link rel="stylesheet" type="text/css" href="/bootstrap/css/bootstrap.min.css">
<link rel="stylesheet" type="text/css" href="/bootstrap/css/main.css">
<link rel="stylesheet" type="text/css" href="/bootstrap/css/engage.itoggle.css">
<script src="/jquery.js"></script>
<script src="/bootstrap/js/bootstrap.min.js"></script>
<script src="/bootstrap/js/engage.itoggle.min.js"></script>
<script src="/state.js"></script>
<script src="/general.js"></script>
<script src="/itoggle.js"></script>
<script src="/popup.js"></script>
<style>
.zt-section th {background-color:#E3E3E3;}
.zt-options {table-layout:fixed;}
.zt-options > tbody > tr > th {width:36%;}
.zt-routes {table-layout:fixed;width:100%;min-width:660px;}
.zt-routes th {width:auto;white-space:nowrap;vertical-align:middle;}
.zt-routes th:last-child {width:34px;}
.zt-routes th:nth-child(2), .zt-routes th:nth-child(4) {width:22%;}
.zt-routes th:nth-child(5) {width:19%;}
.zt-options > tbody > tr.zt-section > th {width:auto;}
.zt-routes input, .zt-routes select {width:98%;margin-bottom:0;box-sizing:border-box;height:28px;}
.zt-routes td {vertical-align:middle;}
.zt-status {max-height:180px;overflow:auto;white-space:pre-wrap;word-wrap:break-word;margin:0;}
</style>
<script>
<% login_state_hook(); %>
var $j=jQuery.noConflict(), routeComments=[], routeInvalid=false, applying=false, blocked=false, filePending=false, fileSeq=0;
function el(id){return document.getElementById(id);}
function message(kind, text){
    el("zt_result").className="alert alert-"+kind;
    $j("#zt_result").text(text).show();
}
function clearMessage(){$j("#zt_result").hide();}
function updateApply(){el("submit").disabled=!login_safe()||applying||blocked||filePending;}
function initial(){
    show_banner(1); show_menu(5,8,4); show_footer();
    el("profile").value=el("savedProfile").value.trim()||"auto";
    el("web_access").value=el("savedWebAccess").value==="0"?"0":"1";
    if(!el("zt_enable_1").checked) el("zt_enable_0").checked=true;
    init_itoggle("zt_enable", function(){el("zt_enable_1").checked=el("zt_enable_fake").getAttribute("value")==="1";el("zt_enable_0").checked=!el("zt_enable_1").checked;});
    loadRoutes();
    var status=$j("#zt_status").text();
    if(status.indexOf("ZT_STATUS\n")===0)$j("#zt_status").text(status.substring(10));
    var planet=$j("#planet_current").text();
    $j("#planet_current").text(planet==="custom"?"自定义":planet==="official"?"官方":planet);
    planetChanged();
    if(!login_safe()){
        message("warning","当前连接不允许修改设置，请使用本地网络或 HTTPS 登录。");
    }
    updateApply();
}
function planetChanged(){
    var replacing=el("planet").value==="replace";
    $j("#planet_upload").toggle(replacing);
    if(!replacing){fileSeq++;filePending=false;el("planetdata").value="";el("planetfile").value="";}
    updateApply();
}
function readPlanet(input){
    var seq=++fileSeq;
    el("planetdata").value="";
    filePending=false;
    if(!input.files.length){updateApply();return;}
    var f=input.files[0];
    if(!f.size||f.size>4096){message("error","Planet 文件大小必须为 1–4096 字节。");input.value="";updateApply();return;}
    var reader=new FileReader();
    filePending=true;updateApply();
    reader.onload=function(){
        if(seq!==fileSeq)return;
        el("planetdata").value=String(reader.result).split(",")[1]||"";
        filePending=false;updateApply();
    };
    reader.onerror=function(){if(seq!==fileSeq)return;filePending=false;input.value="";updateApply();message("error","无法读取 Planet 文件。");};
    reader.readAsDataURL(f);
}
function addRoute(v){
    var tr=el("routeRows").insertRow(-1);
    var hints=["zt… / br0","192.168.6.0/24","br0 / zt…","192.168.31.0/24"];
    for(var i=0;i<4;i++){
        var x=document.createElement("input");x.type="text";x.value=v[i]||"";x.placeholder=hints[i];x.maxLength=i%2?18:15;
        tr.insertCell(-1).appendChild(x);
    }
    var s=document.createElement("select"), modes=[["route","双向路由"],["nat","入站 NAT"],["homekit","HomeKit"],["miot","MIoT"],["ssdp","SSDP/TCP"]];
    for(var j=0;j<modes.length;j++)s.options.add(new Option(modes[j][1],modes[j][0]));
    s.value=v[4]||"route";tr.insertCell(-1).appendChild(s);
    var b=document.createElement("button");b.type="button";b.className="btn btn-mini";b.title="删除";
    b.innerHTML='<i class="icon-remove"></i>';b.onclick=function(){tr.parentNode.removeChild(tr);};tr.insertCell(-1).appendChild(b);
}
function loadRoutes(){
    el("routes").value.split(/\r?\n/).forEach(function(line){
        var l=line.trim();if(!l)return;
        if(l.charAt(0)==="#"){routeComments.push(line);return;}
        var v=l.split(/\s+/);
        if(v.length===5&&/^(route|nat|homekit|miot|ssdp)$/.test(v[4]))addRoute(v);
        else routeInvalid=true;
    });
    if(routeInvalid){blocked=true;message("error","存在无法识别的历史路由规则，请通过本地 SSH 检查 routes.conf。");}
}
function validateForm(){
    if(!login_safe()||applying||blocked||filePending)return false;
    var form=el("overlay"), lines=routeComments.slice(), rows=el("routeRows").rows;
    for(var i=0;i<rows.length;i++){
        var inputs=rows[i].getElementsByTagName("input"), v=[];
        for(var j=0;j<4;j++){
            var x=inputs[j].value.trim();
            if(!x||/\s/.test(x)){message("error","请填写完整的接口和 CIDR 网段。");inputs[j].focus();return false;}
            v.push(x);
        }
        v.push(rows[i].getElementsByTagName("select")[0].value);lines.push(v.join(" "));
    }
    el("routes").value=lines.length?lines.join("\n")+"\n":"";
    if(el("routes").value.length>8192){message("error","路由规则过长。");return false;}
    var nets=form.networks.value.trim().toLowerCase().split(/\s+/).filter(Boolean);
    if(nets.length>16||nets.some(function(x){return !/^[0-9a-f]{16}$/.test(x);})){
        message("error","请输入有效的 16 位 Network ID（最多 16 个）。");form.networks.focus();return false;
    }
    form.networks.value=nets.length?nets.join("\n")+"\n":"";
    var rules=function(value){return value.split(/\r?\n/).some(function(x){return x.trim()&&!/^\s*#/.test(x);});};
    if(el("profile").value==="client"&&(rows.length||form.mdns4.checked||form.mdns6.checked||form.miot_enable.checked||rules(form.routes6.value)||rules(form.custom_firewall.value))){
        message("error","仅本机客户端模式不支持转发、发现中继或自定义防火墙。");return false;
    }
    if(el("planet").value==="replace"&&!el("planetdata").value){message("error","请选择 Planet 文件。");return false;}
    return true;
}
function decodeStatus(text){
    var entities={"&amp;":"&","&lt;":"<","&gt;":">","&quot;":'"',"&#39;":"'"};
    return text.replace(/&(?:amp|lt|gt|quot|#39);/g,function(x){return entities[x];});
}
function refreshStatus(){
    if(applying||!login_safe())return;
    el("refresh_status").disabled=true;
    $j("#status_error").hide();
    $j.ajax({url:"/ynet_zt_status.cgi",dataType:"text",cache:true,timeout:20000})
      .done(function(text){if(text&&text.indexOf("ZT_STATUS\n")===0)$j("#zt_status").text(decodeStatus(text.substring(10)));else $j("#status_error").text("无法读取运行状态，请检查登录或连接。").show();})
      .fail(function(){$j("#status_error").text("无法读取运行状态，请检查连接。").show();})
      .always(function(){el("refresh_status").disabled=false;});
}
function applyRule(){
    if(!validateForm())return false;
    clearMessage();applying=true;updateApply();el("refresh_status").disabled=true;
    var planet=el("planet").value, root=document.documentElement, overflow=root.style.overflow;
    var scrollX=window.pageXOffset||0, scrollY=window.pageYOffset||0;
    showLoading();
    $j.ajax({url:"/ynet_overlay.cgi",type:"POST",data:$j("#overlay").serialize(),dataType:"json",timeout:180000})
      .done(function(data){
        if(!data||typeof data.result!=="number"){blocked=true;message("warning","未能确认应用结果，请检查运行状态。");return;}
        switch(data.result){
        case 0:
            if(planet!=="keep")$j("#planet_current").text(planet==="replace"?"自定义":"官方");
            el("planet").value="keep";planetChanged();
            message("success","配置已保存并应用。");break;
        case 1:message("error","应用失败，已恢复旧配置。请查看系统日志。");break;
        case 2:message("error","配置无效或未应用，原配置未修改。");break;
        case 3:blocked=true;message("error","应用或恢复未完成，请勿重复保存；请使用本地 SSH 检查。");break;
        case 4:message("error","请求被拒绝，请检查登录权限。");break;
        default:blocked=true;message("warning","未能确认应用结果，请检查运行状态后手动重新打开本页。");
        }
        if(data.result===0||data.result===1)setTimeout(refreshStatus,0);
      })
      .fail(function(){blocked=true;message("warning","连接中断或未收到应用结果。请恢复连接并检查运行状态，不要重复提交。");})
      .always(function(){
        applying=false;hideLoading();root.style.overflow=overflow;
        window.scrollTo(scrollX,scrollY);el("refresh_status").disabled=false;updateApply();
      });
    return false;
}
</script>
</head>
<body onload="initial();" onunload="return unload_body();">
<div class="wrapper">
    <div class="container-fluid" style="padding-right:0">
        <div class="row-fluid">
            <div class="span3"><center><div id="logo"></div></center></div>
            <div class="span9"><div id="TopBanner"></div></div>
        </div>
    </div>
    <div id="Loading" class="popup_bg"></div>
    <iframe name="hidden_frame" id="hidden_frame" width="0" height="0" frameborder="0"></iframe>
    <div class="container-fluid">
        <div class="row-fluid">
            <div class="span3">
                <div class="well sidebar-nav side_nav" style="padding:0">
                    <ul id="mainMenu" class="clearfix"></ul>
                    <ul class="clearfix"><li><div id="subMenu" class="accordion"></div></li></ul>
                </div>
            </div>
            <div class="span9">
                <div class="row-fluid"><div class="span12">
                <div class="box well grad_colour_dark_blue">
                    <h2 class="box_head round_top">ZeroTier - 异地组网</h2>
                    <div class="round_bottom"><div class="row-fluid">
                        <div id="tabMenu" class="submenuBlock"></div>
                        <form method="post" name="form" id="overlay" action="/ynet_overlay.cgi" onsubmit="return applyRule();">
                            <input type="hidden" name="page" value="zt">
                            <input type="hidden" name="csrf" value="<% ynet_overlay("csrf"); %>">
                            <input type="hidden" id="savedProfile" value="<% ynet_overlay("profile"); %>">
                            <input type="hidden" id="savedWebAccess" value="<% ynet_overlay("web_access"); %>">
                            <table class="table zt-options" width="100%" cellpadding="4" cellspacing="0">
                                <tr class="zt-section"><th colspan="2">基本设置</th></tr>
                                <tr><th>启用 ZeroTier</th><td>
                                    <div class="main_itoggle"><div id="zt_enable_on_of">
                                        <input type="checkbox" id="zt_enable_fake" value="1" <% ynet_overlay("zt_enabled"); %>>
                                    </div></div>
                                    <div style="position:absolute;margin-left:-10000px">
                                        <input type="radio" name="enabled" id="zt_enable_1" value="1" <% ynet_overlay("zt_enabled"); %>><#checkbox_Yes#>
                                        <input type="radio" name="enabled" id="zt_enable_0" value="0"><#checkbox_No#>
                                    </div>
                                </td></tr>
                                <tr><th>Network ID</th><td><textarea name="networks" rows="3" class="span12" maxlength="2048" spellcheck="false" placeholder="每行一个 Network ID"><% ynet_overlay("networks"); %></textarea></td></tr>
                                <tr><th>运行模式</th><td>
                                    <select name="profile" id="profile" class="input">
                                        <option value="auto">自动识别</option><option value="router">主路由</option>
                                        <option value="side">旁路由</option><option value="bridge">AP / 桥接中继</option>
                                        <option value="wisp">WISP 路由中继</option><option value="client">仅本机客户端</option>
                                    </select>
                                </td></tr>
                                <tr><th>允许 Web 管理</th><td>
                                    <select name="web_access" id="web_access" class="input">
                                        <option value="1"><#checkbox_Yes#></option><option value="0"><#checkbox_No#></option>
                                    </select>
                                    <span class="help-block">仅允许可信 ZT 网络访问 Web 和 Ping；仍需登录认证。</span>
                                </td></tr>
                                <tr><th>Planet</th><td>
                                    <span id="planet_current"><% ynet_overlay("planet"); %></span>
                                    <select name="planet_action" id="planet" class="input-medium" onchange="planetChanged();">
                                        <option value="keep">保留当前</option><option value="official">恢复官方</option><option value="replace">上传自定义</option>
                                    </select>
                                    <div id="planet_upload" style="display:none"><input type="file" id="planetfile" onchange="readPlanet(this);"></div>
                                    <input type="hidden" name="planet_data" id="planetdata">
                                </td></tr>
                                <tr class="zt-section"><th colspan="2">网段互访</th></tr>
                                <tr><td colspan="2">
                                    <div style="max-width:100%;overflow-x:auto">
                                    <table class="table table-bordered table-condensed zt-routes">
                                        <thead><tr><th>接口 A</th><th>网段 A</th><th>接口 B</th><th>网段 B</th><th>模式</th><th></th></tr></thead>
                                        <tbody id="routeRows"></tbody>
                                    </table></div>
                                    <button type="button" class="btn" onclick="addRoute([]);"><i class="icon-plus"></i> 添加</button>
                                    <span class="help-block">双向路由需配置返回路由；入站 NAT 仅允许远端发起连接。</span>
                                    <textarea name="routes" id="routes" style="display:none" maxlength="8192"><% ynet_overlay("routes"); %></textarea>
                                </td></tr>
                                <tr class="zt-section"><th colspan="2">设备发现</th></tr>
                                <tr><th>mDNS 反射</th><td>
                                    <label class="checkbox inline"><input type="checkbox" name="mdns4" value="1" <% ynet_overlay("mdns4_enabled"); %>> IPv4</label>
                                    <label class="checkbox inline"><input type="checkbox" name="mdns6" value="1" <% ynet_overlay("mdns6_enabled"); %>> IPv6</label>
                                </td></tr>
                                <tr><th>mDNS 接口</th><td><input name="mdns" class="span12" maxlength="128" value="<% ynet_overlay("mdns"); %>" placeholder="br0 ztabcdef123"></td></tr>
                                <tr><th>MIoT 发现</th><td><label class="checkbox"><input type="checkbox" name="miot_enable" value="1" <% ynet_overlay("miot_enabled"); %>> 启用 UDP 54321 发现转发</label>
                                    <textarea name="miot" class="span12" rows="3" maxlength="2048" spellcheck="false" placeholder="ztabcdef123 192.168.6.0/24 br0 192.168.31.0/24"><% ynet_overlay("miot"); %></textarea>
                                </td></tr>
                                <tr class="zt-section"><th colspan="2">高级设置</th></tr>
                                <tr><th>IPv6 / Matter 路由</th><td>
                                    <textarea name="routes6" class="span12" rows="3" maxlength="4096" spellcheck="false" placeholder="br0 fd12:3456:1::/64 ztabcdef123 fd12:3456:2::/64 matter"><% ynet_overlay("routes6"); %></textarea>
                                    <span class="help-block">接口 A、前缀 A、接口 B、前缀 B、route / matter / homekit。</span>
                                </td></tr>
                                <tr><th>自定义防火墙</th><td>
                                    <textarea name="custom_firewall" class="span12" rows="5" maxlength="4096" spellcheck="false" placeholder="iptables -A INPUT -i zt+ -s 192.168.6.2/32 -p tcp --dport 22 -j ACCEPT"><% ynet_overlay("custom_firewall"); %></textarea>
                                    <span class="help-block">每行一条受限 iptables/ip6tables 规则，优先于内置规则；不执行 Shell。</span>
                                </td></tr>
                                <tr><td colspan="2" style="border:0 none;text-align:center">
                                    <div id="zt_result" class="alert" style="display:none;margin:0 0 10px;text-align:left" role="status"></div>
                                    <button type="submit" class="btn btn-primary" style="width:219px" id="submit"><#CTL_apply#></button>
                                    <span class="help-block">应用可能短暂中断 ZeroTier 连接。</span>
                                </td></tr>
                                <tr class="zt-section"><th colspan="2">运行状态</th></tr>
                                <tr><td colspan="2">
                                    <div id="status_error" class="alert alert-warning" style="display:none" role="status"></div>
                                    <pre id="zt_status" class="zt-status"><% ynet_overlay("zt_status"); %></pre>
                                    <button type="button" class="btn" id="refresh_status" onclick="refreshStatus();" style="margin-top:8px"><i class="icon-refresh"></i> 刷新状态</button>
                                </td></tr>
                            </table>
                        </form>
                    </div></div>
                </div></div></div>
            </div>
        </div>
    </div>
    <div id="footer"></div>
</div>
</body>
</html>
