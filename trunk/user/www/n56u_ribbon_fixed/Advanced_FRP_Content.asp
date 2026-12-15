<!DOCTYPE html>
<html><head><meta charset="utf-8"><meta http-equiv="Pragma" content="no-cache">
<title>FRP 内网穿透</title>
<link rel="stylesheet" href="/bootstrap/css/bootstrap.min.css"><link rel="stylesheet" href="/bootstrap/css/main.css">
<script src="/jquery.js"></script><script src="/state.js"></script><script src="/general.js"></script><script src="/popup.js"></script>
<script>
<% login_state_hook(); %>
function initial(){show_banner(1);show_menu(5,8,5);show_footer();if(!login_safe()){document.getElementById('submit').disabled=true;} }

function val(id){return document.getElementById(id).value.trim();}
function port(id){var v=Number(val(id));return Number.isInteger(v)&&v>=1&&v<=65535?v:0;}
function quote(v){return JSON.stringify(v);}
function makeServer(){if(!val("server")||!port("port")||!val("token")||!val("ca")){alert("请输入服务器、端口、Token、可信 CA 文件路径");return;}if(!confirm("替换当前 TOML？"))return;document.getElementById("frpc").value="serverAddr = "+quote(val("server"))+"\nserverPort = "+port("port")+"\nauth.method = \"token\"\nauth.token = "+quote(val("token"))+"\ntransport.tls.enable = true\ntransport.tls.trustedCaFile = "+quote(val("ca"))+"\ntransport.tls.serverName = "+quote(val("server"))+"\n";}
function appendProxy(){if(!val("pname")||!val("pip")||!port("plocal")||!port("premote")){alert("请输入完整代理配置");return;}var t=document.getElementById("frpc");t.value+="\n[[proxies]]\nname = "+quote(val("pname"))+"\ntype = "+quote(val("ptype"))+"\nlocalIP = "+quote(val("pip"))+"\nlocalPort = "+port("plocal")+"\nremotePort = "+port("premote")+"\n";}
function prepare(){return login_safe()&&confirm("应用后仅重启 FRPC，可能短暂中断远程访问。");}

</script></head><body onload="initial()"><div class="wrapper"><div class="container-fluid"><div class="row-fluid"><div class="span3"><div id="logo"></div></div><div class="span9" id="TopBanner"></div></div></div><div id="Loading" class="popup_bg"></div><iframe name="hidden_frame" id="hidden_frame" width="0" height="0" frameborder="0"></iframe><div class="container-fluid"><div class="row-fluid"><div class="span3"><div class="well sidebar-nav side_nav"><ul id="mainMenu"></ul><div id="subMenu" class="accordion"></div></div></div><div class="span9"><div class="box well grad_colour_dark_blue"><h2 class="box_head round_top">FRP 内网穿透</h2><div class="round_bottom"><div id="tabMenu" class="submenuBlock"></div>
<form method="post" action="/ynet_overlay.cgi" name="form" id="overlay" onsubmit="return prepare()">
<input type="hidden" name="page" value="frpc"><input type="hidden" name="csrf" value="<% ynet_overlay("csrf"); %>">
<table class="table"><tr><th>启用 FRPC</th><td><input type="checkbox" name="enabled" value="1" <% ynet_overlay("frpc_enabled"); %>></td></tr><tr><th>FRPC 看门狗</th><td><input type="checkbox" name="watchdog" value="1" <% ynet_overlay("frpc_watchdog"); %>> 每 30 秒检查进程</td></tr></table>
<h4>服务器配置助手</h4><p>填写后生成 TOML；生成会替换下方当前配置，请先保存必要的代理规则。Token 只存储在路由器，推荐通过 HTTPS 管理。</p><label>服务器 <input id="server" placeholder="frp.example.com"></label><label>端口 <input id="port" type="number" value="7000" min="1" max="65535"></label><label>Token <input id="token" type="password" autocomplete="off"></label><label>可信 CA 文件路径 <input id="ca" placeholder="/etc/storage/frp-ca.pem"></label><button type="button" class="btn" onclick="makeServer()">生成服务器配置</button>
<h4>代理配置助手</h4><label>名称 <input id="pname"></label><label>类型 <select id="ptype"><option>tcp</option><option>udp</option></select></label><label>内网 IP <input id="pip" placeholder="192.168.0.106"></label><label>内网端口 <input id="plocal" type="number" min="1" max="65535"></label><label>远程端口 <input id="premote" type="number" min="1" max="65535"></label><button type="button" class="btn" onclick="appendProxy()">添加代理到配置</button>
<h4>连接健康检测（可选）</h4><p>每行 server 或 proxy、主机、TCP 端口，最多八项。看门狗每轮探测；server 检测服务器端口，proxy 检测实际映射端口的 TCP 连通。失败仅报告，不因网络或后端服务故障重启。UDP 代理及应用层健康需外部探测；公网回环可能不支持。</p><textarea name="frp_health" rows="4" class="span12" maxlength="1024" placeholder="server frp.example.com 7000&#10;proxy frp.example.com 18123"><% ynet_overlay("frp_health"); %></textarea><h4>完整 FRPC TOML</h4><p>支持直接编辑多条代理及 FRP 原生高级配置。HTTP、HTTPS、STCP 等可在此配置。TLS 建议指定受信任的 CA 和服务器名称，不能将仅加密视为身份校验。</p><textarea name="frpc" id="frpc" class="span12" rows="18" maxlength="12000" spellcheck="false" autocomplete="off"><% ynet_overlay("frpc"); %></textarea>
<p><button type="submit" class="btn btn-primary" id="submit">保存并应用</button> <a class="btn" href="">刷新状态</a></p>
</form><h4>运行状态</h4><pre><% ynet_overlay("status"); %></pre><p><a href="/Main_LogStatus_Content.asp">系统日志</a></p>
</div></div></div></div></div><div id="footer"></div></div></body></html>