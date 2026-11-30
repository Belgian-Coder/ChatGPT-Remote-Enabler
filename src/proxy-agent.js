;globalThis.__cgptRemoteProxyAgent = globalThis.__cgptRemoteProxyAgent || function (target) {
  // ChatGPT Proxy Fix: routes the remote-control WebSocket through HTTPS_PROXY.
  // The stock app opens that socket without an agent, so it always goes direct.
  try {
    var load = typeof process.getBuiltinModule === "function" ? process.getBuiltinModule : require;
    var https = load("https"), tls = load("tls"), net = load("net");
    var url = new URL(String(target));
    if (url.protocol !== "wss:" && url.protocol !== "https:") return undefined;
    var env = process.env;
    var proxyText = env.HTTPS_PROXY || env.https_proxy || env.ALL_PROXY || env.all_proxy || "";
    if (!proxyText) return undefined;
    var host = url.hostname.replace(/^\[|\]$/g, "").toLowerCase();
    var noProxy = String(env.NO_PROXY || env.no_proxy || "").split(",");
    for (var i = 0; i < noProxy.length; i++) {
      var rule = noProxy[i].trim().toLowerCase().replace(/^\*/, "");
      if (!rule) continue;
      if (rule === "*") return undefined;
      var bare = rule.replace(/^\./, "");
      if (host === bare || host.slice(-(bare.length + 1)) === "." + bare) return undefined;
    }
    var proxy = new URL(proxyText.indexOf("://") >= 0 ? proxyText : "http://" + proxyText);
    if (proxy.protocol !== "http:" && proxy.protocol !== "https:") return undefined;
    var proxyPort = Number(proxy.port || (proxy.protocol === "https:" ? 443 : 80));
    var ca;
    try {
      if (typeof tls.getCACertificates === "function") {
        ca = tls.getCACertificates("default").concat(tls.getCACertificates("system"));
      }
    } catch (e) { ca = undefined; }
    var auth = proxy.username
      ? "Proxy-Authorization: Basic " + Buffer.from(decodeURIComponent(proxy.username) + ":" + decodeURIComponent(proxy.password)).toString("base64") + "\r\n"
      : "";
    var agent = new https.Agent({ keepAlive: false });
    agent.createConnection = function (options, callback) {
      var done = false;
      var finish = function (error, socket) {
        if (done) return;
        done = true;
        clearTimeout(timer);
        callback(error, socket);
      };
      var targetHost = String(options.servername || options.hostname || options.host || host).replace(/^\[|\]$/g, "");
      var targetPort = Number(options.port || 443);
      var authority = (net.isIP(targetHost) === 6 ? "[" + targetHost + "]" : targetHost) + ":" + targetPort;
      var raw = proxy.protocol === "https:"
        ? tls.connect({ host: proxy.hostname, port: proxyPort, servername: proxy.hostname, ca: ca })
        : net.connect({ host: proxy.hostname, port: proxyPort });
      var timer = setTimeout(function () { raw.destroy(); finish(new Error("Proxy tunnel timed out.")); }, 15000);
      raw.once("error", function (error) { finish(error); });
      raw.once(proxy.protocol === "https:" ? "secureConnect" : "connect", function () {
        raw.write("CONNECT " + authority + " HTTP/1.1\r\nHost: " + authority + "\r\n" + auth + "Proxy-Connection: Keep-Alive\r\n\r\n");
      });
      var buffered = Buffer.alloc(0);
      var onData = function (chunk) {
        buffered = Buffer.concat([buffered, chunk]);
        var end = buffered.indexOf("\r\n\r\n");
        if (end < 0) {
          if (buffered.length > 16384) { raw.destroy(); finish(new Error("Proxy response too large.")); }
          return;
        }
        raw.removeListener("data", onData);
        var status = /^HTTP\/1\.[01] (\d{3})/.exec(buffered.subarray(0, end).toString("latin1"));
        if (!status || status[1] !== "200") {
          raw.destroy();
          finish(new Error("Proxy refused CONNECT (" + (status ? status[1] : "no status") + ")."));
          return;
        }
        var rest = buffered.subarray(end + 4);
        if (rest.length) raw.unshift(rest);
        var secure = tls.connect({
          socket: raw,
          servername: net.isIP(targetHost) ? undefined : targetHost,
          ca: options.ca || ca,
          ALPNProtocols: ["http/1.1"],
        });
        secure.once("secureConnect", function () { finish(null, secure); });
        secure.once("error", function (error) { finish(error); });
      };
      raw.on("data", onData);
      return undefined;
    };
    return agent;
  } catch (e) {
    return undefined;
  }
};
