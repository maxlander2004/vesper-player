(() => {
  // vega-providers/providers/tracking.ts
  function parseStrictInt(value) {
    if (typeof value === "number") {
      return Number.isSafeInteger(value) ? value : void 0;
    }
    if (typeof value === "string") {
      const trimmed = value.trim();
      if (!/^\d+$/.test(trimmed)) return void 0;
      const parsed = Number(trimmed);
      return Number.isSafeInteger(parsed) ? parsed : void 0;
    }
    return void 0;
  }
  function toValidSeason(value) {
    const n = parseStrictInt(value);
    return n !== void 0 && n >= 0 && n <= 999 ? n : void 0;
  }
  function toValidEpisode(value) {
    const n = parseStrictInt(value);
    return n !== void 0 && n >= 1 && n <= 9999 ? n : void 0;
  }

  // vega-providers/providers/netMirrorCommon.ts
  var DEFAULT_NETMIRROR_BASE_URL = "https://net89.cc";
  var NETMIRROR_DISCOVERY_DOMAINS = [
    "https://mobiledetects.com",
    "https://mobiledetect.app",
    "https://mobidetect.art",
    "https://mobidetect.cc",
    "https://mobidetect.shop",
    "https://mobidetects.top"
  ];
  var BASE_URL_CACHE_KEY = "netmirror_base_url";
  var BASE_URL_CACHE_TTL_MS = 36e5;
  var CF_SESSION_TTL_MS = 432e5;
  var NETMIRROR_APP_UA = "Mozilla/5.0 (Linux; Android 13; Pixel 5 Build/TQ3A.230901.001; wv) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/144.0.7559.132 Safari/537.36 /OS.Gatu v3.0";
  var decodeBase64Utf8 = (value) => {
    const normalized = String(value || "").trim().replace(/-/g, "+").replace(/_/g, "/");
    if (!normalized) return "";
    const padded = normalized.padEnd(Math.ceil(normalized.length / 4) * 4, "=");
    if (typeof atob === "function") {
      const binary = atob(padded);
      if (typeof TextDecoder === "function") {
        const bytes = new Uint8Array(binary.length);
        for (let i = 0; i < binary.length; i++) {
          bytes[i] = binary.charCodeAt(i);
        }
        return new TextDecoder().decode(bytes);
      }
      return binary;
    }
    if (typeof Buffer !== "undefined") {
      return Buffer.from(padded, "base64").toString("utf-8");
    }
    return "";
  };
  var extractOrigin = (rawUrl) => {
    if (typeof rawUrl !== "string") return void 0;
    const trimmed = rawUrl.trim();
    if (!/^https?:\/\//i.test(trimmed)) return void 0;
    try {
      const parsed = new URL(trimmed);
      if (parsed.protocol !== "http:" && parsed.protocol !== "https:") {
        return void 0;
      }
      return parsed.origin;
    } catch {
      return void 0;
    }
  };
  var parseJsonBody = (data) => {
    if (data && typeof data === "object") {
      return data;
    }
    if (typeof data === "string") {
      const trimmed = data.trim();
      if (!trimmed || trimmed.startsWith("<")) return null;
      try {
        const parsed = JSON.parse(trimmed);
        return parsed && typeof parsed === "object" ? parsed : null;
      } catch {
        return null;
      }
    }
    return null;
  };
  var resolvedBaseUrlCache = null;
  var inFlightBaseUrl = null;
  var getBaseUrlOverride = async (providerContext) => {
    try {
      if (providerContext?.kvStore) {
        const override = await providerContext.kvStore.get("baseUrlOverride");
        if (override && override.trim().startsWith("http")) {
          return override.trim().replace(/\/+$/, "");
        }
      }
    } catch {
    }
    return void 0;
  };
  var cacheResolvedBaseUrl = async (providerContext, origin) => {
    const cleanOrigin = extractOrigin(origin);
    if (!cleanOrigin) return;
    resolvedBaseUrlCache = { baseUrl: cleanOrigin, ts: Date.now() };
    try {
      if (providerContext?.kvStore) {
        await providerContext.kvStore.set(BASE_URL_CACHE_KEY, resolvedBaseUrlCache);
      }
    } catch {
    }
  };
  var getNetMirrorBaseUrl = async (providerContext, options) => {
    const override = await getBaseUrlOverride(providerContext);
    if (override) {
      return override;
    }
    const now = Date.now();
    if (!options?.forceRefresh) {
      if (resolvedBaseUrlCache && now - resolvedBaseUrlCache.ts < BASE_URL_CACHE_TTL_MS) {
        return resolvedBaseUrlCache.baseUrl;
      }
      try {
        if (providerContext?.kvStore) {
          const cached = await providerContext.kvStore.get(BASE_URL_CACHE_KEY);
          const cachedOrigin = extractOrigin(cached?.baseUrl);
          if (cachedOrigin && typeof cached?.ts === "number" && now - cached.ts < BASE_URL_CACHE_TTL_MS) {
            resolvedBaseUrlCache = { baseUrl: cachedOrigin, ts: cached.ts };
            return cachedOrigin;
          }
        }
      } catch {
      }
    }
    if (typeof providerContext?.axios?.get === "function") {
      if (!inFlightBaseUrl) {
        inFlightBaseUrl = (async () => {
          for (const domain of NETMIRROR_DISCOVERY_DOMAINS) {
            try {
              const res = await providerContext.axios.get(`${domain}/check.php`, {
                headers: {
                  "User-Agent": NETMIRROR_APP_UA,
                  "X-Requested-With": "com.netmirror.app",
                  Accept: "application/json, text/plain, */*"
                },
                validateStatus: () => true,
                timeout: 3500
              });
              const body = parseJsonBody(res?.data);
              if (body?.token_hash) {
                const decodedUrl = decodeBase64Utf8(body.token_hash);
                const origin = extractOrigin(decodedUrl);
                if (origin) {
                  await cacheResolvedBaseUrl(providerContext, origin);
                  return origin;
                }
              }
            } catch {
            }
          }
          return DEFAULT_NETMIRROR_BASE_URL;
        })().finally(() => {
          inFlightBaseUrl = null;
        });
      }
      return inFlightBaseUrl;
    }
    return DEFAULT_NETMIRROR_BASE_URL;
  };
  var getNetMirrorMobileHeaders = (baseUrl, cookieStr, userAgent) => {
    const normalizedBase = baseUrl.replace(/\/+$/, "");
    const headers = {
      "User-Agent": userAgent || NETMIRROR_APP_UA,
      Referer: `${normalizedBase}/home`,
      Origin: normalizedBase,
      Accept: "application/json, text/plain, */*"
    };
    if (cookieStr) {
      headers["Cookie"] = cookieStr;
    }
    return headers;
  };
  var mergeCookieHeaders = (...parts) => {
    const cookies = /* @__PURE__ */ new Map();
    for (const part of parts) {
      if (!part || typeof part !== "string") continue;
      for (const segment of part.split(";")) {
        const trimmed = segment.trim();
        if (!trimmed) continue;
        const eq = trimmed.indexOf("=");
        if (eq <= 0) continue;
        const name = trimmed.slice(0, eq).trim();
        const value = trimmed.slice(eq + 1).trim();
        if (!name) continue;
        cookies.set(name, value);
      }
    }
    return Array.from(cookies.entries()).map(([name, value]) => `${name}=${value}`).join("; ");
  };
  var MANAGED_COOKIE_NAMES = /* @__PURE__ */ new Set([
    "ott",
    "hd",
    "addhash",
    "ext_name",
    "t_hash_t"
  ]);
  var stripNetMirrorManagedCookies = (cookieStr) => {
    if (!cookieStr || typeof cookieStr !== "string") return "";
    const kept = [];
    for (const segment of cookieStr.split(";")) {
      const trimmed = segment.trim();
      if (!trimmed) continue;
      const eq = trimmed.indexOf("=");
      if (eq <= 0) continue;
      const name = trimmed.slice(0, eq).trim().toLowerCase();
      if (!MANAGED_COOKIE_NAMES.has(name)) {
        kept.push(trimmed);
      }
    }
    return kept.join("; ");
  };
  var extractCookiesFromWebViewResult = (wafResult) => {
    if (typeof wafResult?.cookies === "string" && wafResult.cookies.trim()) {
      return wafResult.cookies.trim();
    }
    const map = wafResult?.cookieMap;
    if (map && typeof map === "object") {
      return Object.entries(map).filter(([k, v]) => Boolean(k) && v !== void 0 && v !== null).map(([k, v]) => `${k}=${String(v)}`).join("; ");
    }
    return "";
  };
  var sharesRegistrableDomain = (originA, originB) => {
    try {
      const hostA = new URL(originA).hostname.toLowerCase();
      const hostB = new URL(originB).hostname.toLowerCase();
      if (hostA === hostB) return true;
      if (hostA.endsWith(`.${hostB}`) || hostB.endsWith(`.${hostA}`)) return true;
      const partsA = hostA.split(".");
      const partsB = hostB.split(".");
      if (partsA.length >= 2 && partsB.length >= 2) {
        return partsA.slice(-2).join(".") === partsB.slice(-2).join(".");
      }
    } catch {
    }
    return false;
  };
  var getHeaderValue = (headers, targetName) => {
    if (!headers || typeof headers !== "object") return "";
    if (typeof headers.get === "function") {
      return String(headers.get(targetName) || "");
    }
    const needle = targetName.toLowerCase();
    for (const [key, value] of Object.entries(headers)) {
      if (key.toLowerCase() === needle && value !== void 0 && value !== null) {
        return Array.isArray(value) ? value.join(", ") : String(value);
      }
    }
    return "";
  };
  var getSetCookieList = (headers) => {
    if (!headers || typeof headers !== "object") return [];
    const raw = headers["set-cookie"] || headers["Set-Cookie"] || headers["x-set-cookie"] || headers["X-Set-Cookie"] || (typeof headers.get === "function" ? headers.get("set-cookie") || headers.get("x-set-cookie") : void 0);
    if (!raw) return [];
    return Array.isArray(raw) ? raw.map(String) : [String(raw)];
  };
  var isCloudflareChallenge = (response) => {
    if (!response) return false;
    const cfMitigated = getHeaderValue(response.headers, "cf-mitigated");
    if (cfMitigated.toLowerCase() === "challenge") {
      return true;
    }
    const data = typeof response.data === "string" ? response.data : "";
    if (/<title>\s*(?:Just a moment|Attention Required)[^<]*<\/title>|<form[^>]+id=["']challenge-form["']|id=["']cf-challenge-running["']|challenges\.cloudflare\.com\/turnstile|\/cdn-cgi\/challenge-platform/i.test(
      data
    )) {
      return true;
    }
    const server = getHeaderValue(response.headers, "server");
    return response.status === 403 && server.toLowerCase().includes("cloudflare");
  };
  var extractNetMirrorVerifyConfig = (html, baseUrl, addhash, rand = Math.random()) => {
    const normalizedBase = baseUrl.replace(/\/+$/, "");
    const hostDomain = normalizedBase.replace(/^https?:\/\//, "").replace(/\/.*$/, "");
    const activeHtml = String(html || "").replace(/\/\*[\s\S]*?\*\//g, "").replace(/^[ \t]*\/\/.*$/gm, "");
    const vsiteMatch = activeHtml.match(/\b(?:var|let|const)\s+Vsite2?\s*=\s*["']([^"']+)["']/);
    const vsite = vsiteMatch ? vsiteMatch[1] : "userver";
    const quryMatch = activeHtml.match(/\b(?:var|let|const)\s+Qury\s*=\s*["']([^"']+)["']/);
    const qury = quryMatch ? quryMatch[1] : "ffr455";
    const msiteDynMatch = activeHtml.match(
      /\b(?:var|let|const)\s+Msite\s*=\s*["'](https?:\/\/)["']\s*\+\s*Vsite2?\s*\+\s*["']([^"']+)["']/
    );
    const msiteLitMatch = activeHtml.match(
      /\b(?:var|let|const)\s+Msite\s*=\s*["'](https?:\/\/[^"']+)["']/
    );
    const msite = msiteDynMatch ? `${msiteDynMatch[1]}${vsite}${msiteDynMatch[2]}` : msiteLitMatch ? msiteLitMatch[1] : `https://${vsite}.${hostDomain}/`;
    let userverUrl = "";
    const caseAMatch = activeHtml.match(
      /window\.open\(\s*Msite\s*\+\s*["']([^"']*?)["']\s*\+\s*Qury\s*\+\s*["']([^"']*?)["']\s*\+\s*\w+(?:\s*\+\s*["']([^"']*?)["'])?/
    );
    if (caseAMatch) {
      const sep1 = caseAMatch[1] || "";
      const sep2 = caseAMatch[2] || "";
      const suffix = caseAMatch[3] || "";
      userverUrl = `${msite}${sep1}${qury}${sep2}${addhash}${suffix}${suffix.endsWith("=") ? String(rand) : ""}`;
    } else {
      const caseBMatch = activeHtml.match(
        /(?:window\.open\(\s*|window\.location(?:\.href)?\s*=\s*)["'](https?:\/\/[^"']+|\/[^"']+)["']\s*\+\s*addhash\w*(?:\s*\+\s*["']([^"']*)["'])?/
      );
      if (caseBMatch) {
        const rawPrefix = caseBMatch[1];
        const prefixUrl = rawPrefix.startsWith("/") ? `${normalizedBase}${rawPrefix}` : rawPrefix;
        const suffix = caseBMatch[2] || "";
        userverUrl = `${prefixUrl}${addhash}${suffix}${suffix.endsWith("=") ? String(rand) : ""}`;
      } else {
        userverUrl = `${msite.replace(/\/?$/, "/")}?${qury}=${addhash}&a=y&t=${rand}`;
      }
    }
    const ajaxMatch = activeHtml.match(
      /\$\.ajax\(\s*\{[\s\S]*?url\s*:\s*["']([^"']*verify[^"']*)["'][\s\S]*?data\s*:\s*\{\s*([a-zA-Z0-9_]+)\s*:/
    );
    let verifyUrl = `${normalizedBase}/mobile/verify2.php`;
    let verifyField = "verify";
    if (ajaxMatch) {
      const verifyPath = ajaxMatch[1];
      verifyUrl = verifyPath.startsWith("http") ? verifyPath : verifyPath.startsWith("/") ? `${normalizedBase}${verifyPath}` : `${normalizedBase}/${verifyPath}`;
      verifyField = ajaxMatch[2] || "verify";
    }
    return { userverUrl, verifyUrl, verifyField };
  };
  var extractHeaderSessionToken = (headers) => {
    for (const cookie of getSetCookieList(headers)) {
      const token = usableSessionToken(cookie.match(/t_hash_t=([^;]+)/)?.[1]);
      if (token) return token;
    }
    return void 0;
  };
  var buildPollCookie = (addhash, initialCookie) => mergeCookieHeaders(
    "ext_name=ojplmecpdpgccookcobabopnaifgidhf",
    initialCookie,
    `addhash=${encodeURIComponent(addhash)}`
  );
  var readJarSessionToken = async (providerContext, baseUrl) => {
    try {
      if (!providerContext.getCookies) return void 0;
      const siteCookies = await providerContext.getCookies(baseUrl);
      return usableSessionToken(siteCookies?.t_hash_t);
    } catch {
      return void 0;
    }
  };
  var persistSessionToken = async (kvStore, token) => {
    if (!kvStore) return;
    try {
      await kvStore.set("t_hash_t", token);
      await kvStore.set("t_hash_t_data", { token, ts: Date.now() });
    } catch {
    }
  };
  var siteCfCache = /* @__PURE__ */ new Map();
  var cfChallengePromises = /* @__PURE__ */ new Map();
  var readSiteCfSession = async (providerContext, origin) => {
    const normalizedOrigin = extractOrigin(origin) || origin.replace(/\/+$/, "");
    const now = Date.now();
    const mem = siteCfCache.get(normalizedOrigin);
    if (mem) {
      if (now - mem.ts < CF_SESSION_TTL_MS && /cf_clearance=/i.test(mem.cookies)) {
        return mem;
      }
      siteCfCache.delete(normalizedOrigin);
    }
    const cfCacheKey = `netmirror_cf:${normalizedOrigin}`;
    try {
      if (providerContext.kvStore) {
        const cached = await providerContext.kvStore.get(cfCacheKey);
        if (cached && typeof cached.cookies === "string" && typeof cached.ts === "number" && now - cached.ts < CF_SESSION_TTL_MS) {
          const cleanedCookies = stripNetMirrorManagedCookies(cached.cookies);
          if (/cf_clearance=/i.test(cleanedCookies)) {
            const session = {
              cookies: cleanedCookies,
              userAgent: cached.userAgent || NETMIRROR_APP_UA,
              ts: cached.ts
            };
            siteCfCache.set(normalizedOrigin, session);
            return session;
          }
        }
      }
    } catch {
    }
    return void 0;
  };
  var clearSiteCfSession = async (providerContext, origin) => {
    const normalizedOrigin = extractOrigin(origin) || origin.replace(/\/+$/, "");
    siteCfCache.delete(normalizedOrigin);
    try {
      if (providerContext.kvStore) {
        await providerContext.kvStore.delete(`netmirror_cf:${normalizedOrigin}`);
      }
    } catch {
    }
  };
  var solveSiteCloudflare = (providerContext, origin, challengeUrl, signal) => {
    const normalizedOrigin = extractOrigin(origin) || origin.replace(/\/+$/, "");
    const existing = cfChallengePromises.get(normalizedOrigin);
    if (existing) {
      return existing;
    }
    const promise = (async () => {
      await clearSiteCfSession(providerContext, normalizedOrigin);
      if (signal?.aborted || typeof providerContext.openWebView !== "function") {
        console.log(
          "NetMirror requires Cloudflare WebView verification or manual t_hash_t in Provider Settings."
        );
        return null;
      }
      try {
        const wafResult = await providerContext.openWebView(challengeUrl, {
          title: "Verify NetMirror",
          description: "Complete the Cloudflare security check to continue.",
          headers: {
            "User-Agent": NETMIRROR_APP_UA,
            "X-Requested-With": "com.netmirror.app"
          },
          waitForCookie: "cf_clearance",
          force: true,
          timeoutMs: 12e4
        });
        const rawCookies = extractCookiesFromWebViewResult(wafResult);
        const rawToken = wafResult?.cookieMap?.t_hash_t ?? rawCookies.match(/(?:^|;\s*)t_hash_t=([^;]+)/)?.[1];
        const usableToken = usableSessionToken(rawToken);
        if (usableToken) {
          await persistSessionToken(providerContext.kvStore, usableToken);
        }
        const cleanedCookies = stripNetMirrorManagedCookies(rawCookies);
        const renderedOk = Boolean(wafResult?.data) && !isCloudflareChallenge({ data: wafResult.data });
        const hasClearance = /cf_clearance=/i.test(cleanedCookies);
        if (!hasClearance && !renderedOk) {
          return null;
        }
        const session = {
          cookies: cleanedCookies,
          userAgent: wafResult?.userAgent || NETMIRROR_APP_UA,
          ts: Date.now()
        };
        if (hasClearance) {
          siteCfCache.set(normalizedOrigin, session);
          if (providerContext.kvStore) {
            try {
              await providerContext.kvStore.set(`netmirror_cf:${normalizedOrigin}`, session);
            } catch {
            }
          }
        }
        return {
          ...session,
          ...usableToken ? { sessionToken: usableToken } : {}
        };
      } catch {
        return null;
      }
    })().finally(() => {
      if (cfChallengePromises.get(normalizedOrigin) === promise) {
        cfChallengePromises.delete(normalizedOrigin);
      }
    });
    cfChallengePromises.set(normalizedOrigin, promise);
    return promise;
  };
  var buildTargetUrl = (baseOrigin, pathOrUrl) => {
    if (/^https?:\/\//i.test(pathOrUrl)) {
      return pathOrUrl;
    }
    const cleanOrigin = baseOrigin.replace(/\/+$/, "");
    const cleanPath = pathOrUrl.startsWith("/") ? pathOrUrl : `/${pathOrUrl}`;
    return `${cleanOrigin}${cleanPath}`;
  };
  var toRelativePath = (pathOrUrl) => {
    if (!/^https?:\/\//i.test(pathOrUrl)) {
      return pathOrUrl.startsWith("/") ? pathOrUrl : `/${pathOrUrl}`;
    }
    try {
      const parsed = new URL(pathOrUrl);
      return `${parsed.pathname}${parsed.search}${parsed.hash}`;
    } catch {
      return pathOrUrl;
    }
  };
  var buildRequestHeaders = (origin, cfSession, opts, injectSessionToken) => {
    const initialOrigin = extractOrigin(opts.baseUrl) || opts.baseUrl.replace(/\/+$/, "");
    const baseHeaders = getNetMirrorMobileHeaders(origin, void 0, cfSession?.userAgent);
    const extra = opts.extraHeaders ? { ...opts.extraHeaders } : {};
    let extraCookie = "";
    for (const key of Object.keys(extra)) {
      const lower = key.toLowerCase();
      if (lower === "cookie") {
        extraCookie = mergeCookieHeaders(extraCookie, extra[key]);
        delete extra[key];
      } else if (origin !== initialOrigin && (lower === "referer" || lower === "origin") && typeof extra[key] === "string" && extra[key].startsWith(initialOrigin)) {
        extra[key] = origin + extra[key].slice(initialOrigin.length);
      }
    }
    const tokenFallback = injectSessionToken && !/(?:^|;\s*)t_hash_t=/i.test(opts.cookieStr || "") ? `t_hash_t=${injectSessionToken}` : void 0;
    const mergedCookie = mergeCookieHeaders(
      cfSession?.cookies,
      tokenFallback,
      extraCookie,
      opts.cookieStr
    );
    const headers = {
      ...baseHeaders,
      ...extra
    };
    if (mergedCookie) {
      headers.Cookie = mergedCookie;
    }
    return headers;
  };
  var executeNetMirrorAxios = async (providerContext, method, url, headers, opts) => {
    const config = {
      signal: opts.signal,
      headers,
      validateStatus: () => true,
      timeout: opts.timeout ?? 1e4
    };
    if (typeof opts.maxRedirects === "number") {
      config.maxRedirects = opts.maxRedirects;
    }
    try {
      return method === "post" ? await providerContext.axios.post(url, opts.data ?? "", config) : await providerContext.axios.get(url, config);
    } catch (err) {
      if (err?.response) {
        return err.response;
      }
      throw err;
    }
  };
  var netMirrorRequest = async (providerContext, opts) => {
    let activeOrigin = extractOrigin(opts.baseUrl) || opts.baseUrl.replace(/\/+$/, "");
    const method = opts.method ?? "get";
    let cfSession = await readSiteCfSession(providerContext, activeOrigin);
    let targetUrl = buildTargetUrl(activeOrigin, opts.path);
    let response = await executeNetMirrorAxios(
      providerContext,
      method,
      targetUrl,
      buildRequestHeaders(activeOrigin, cfSession, opts),
      opts
    );
    const responseUrl = response?.request?.res?.responseUrl || response?.request?.responseURL;
    const redirectedOrigin = extractOrigin(responseUrl);
    if (redirectedOrigin && redirectedOrigin !== activeOrigin) {
      let redirectedPath = "";
      try {
        redirectedPath = new URL(responseUrl).pathname;
      } catch {
      }
      const isNetMirrorPath = /^\/(?:mobile\/|home\b|play\.php|playlist\.php)/i.test(
        redirectedPath
      );
      if (isNetMirrorPath && !await getBaseUrlOverride(providerContext)) {
        await cacheResolvedBaseUrl(providerContext, redirectedOrigin);
        activeOrigin = redirectedOrigin;
        cfSession = await readSiteCfSession(providerContext, activeOrigin);
        targetUrl = buildTargetUrl(activeOrigin, toRelativePath(opts.path));
        response = await executeNetMirrorAxios(
          providerContext,
          method,
          targetUrl,
          buildRequestHeaders(activeOrigin, cfSession, opts),
          opts
        );
      }
    }
    if (isCloudflareChallenge(response)) {
      await clearSiteCfSession(providerContext, activeOrigin);
      if (opts.allowCloudflarePrompt !== false && !opts.signal?.aborted) {
        const freshCf = await solveSiteCloudflare(
          providerContext,
          activeOrigin,
          `${activeOrigin}/mobile/home?app=1`,
          opts.signal
        );
        if (freshCf) {
          response = await executeNetMirrorAxios(
            providerContext,
            method,
            targetUrl,
            buildRequestHeaders(activeOrigin, freshCf, opts, freshCf.sessionToken),
            opts
          );
        }
      }
    }
    return { response, baseUrl: activeOrigin };
  };
  var triggerNetMirrorUserver = async (providerContext, baseUrl, userverUrl, initialCookie) => {
    const { axios, kvStore } = providerContext;
    let userverOrigin = "";
    try {
      userverOrigin = new URL(userverUrl).origin;
    } catch {
      userverOrigin = baseUrl.replace(/\/+$/, "");
    }
    const cfCacheKey = `netmirror_cf:${userverOrigin}`;
    let cachedCf;
    try {
      if (kvStore) {
        cachedCf = await kvStore.get(
          cfCacheKey
        );
      }
    } catch {
    }
    if (!cachedCf && sharesRegistrableDomain(userverOrigin, baseUrl)) {
      cachedCf = await readSiteCfSession(providerContext, baseUrl);
    }
    let initialRes;
    try {
      initialRes = await axios.get(userverUrl, {
        headers: {
          "User-Agent": cachedCf?.userAgent || NETMIRROR_APP_UA,
          Referer: `${baseUrl}/mobile/home?app=1`,
          Cookie: mergeCookieHeaders(cachedCf?.cookies, initialCookie),
          Accept: "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"
        },
        maxRedirects: 0,
        validateStatus: () => true,
        timeout: 6e3
      });
    } catch (err) {
      if (err?.response && isCloudflareChallenge(err.response)) {
        initialRes = err.response;
      } else {
        return false;
      }
    }
    if (!isCloudflareChallenge(initialRes)) {
      return true;
    }
    try {
      if (kvStore) {
        await kvStore.delete(cfCacheKey);
      }
    } catch {
    }
    if (typeof providerContext.openWebView !== "function") {
      console.log(
        "NetMirror userver requires Cloudflare WebView verification or manual t_hash_t in Provider Settings."
      );
      return false;
    }
    try {
      const wafResult = await providerContext.openWebView(userverUrl, {
        title: "Verify NetMirror",
        description: "Complete the Cloudflare security check to unlock NetMirror.",
        waitForCookie: "cf_clearance",
        force: true,
        timeoutMs: 12e4
      });
      if (wafResult?.cookies && /cf_clearance=/i.test(wafResult.cookies) && kvStore) {
        try {
          await kvStore.set(cfCacheKey, {
            cookies: wafResult.cookies,
            userAgent: wafResult.userAgent || "",
            ts: Date.now()
          });
        } catch {
        }
      }
      await axios.get(userverUrl, {
        headers: {
          ...wafResult?.userAgent ? { "User-Agent": wafResult.userAgent } : {},
          Referer: `${baseUrl}/mobile/home?app=1`,
          Cookie: mergeCookieHeaders(wafResult?.cookies, initialCookie),
          Accept: "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"
        },
        maxRedirects: 0,
        validateStatus: () => true,
        timeout: 6e3
      }).catch(() => null);
      return true;
    } catch (err) {
      const msg = String(err?.message || err || "");
      if (/navigated to another website/i.test(msg)) {
        return true;
      }
      return false;
    }
  };
  var unlockNetMirrorMobileSession = async (providerContext, baseUrl, options) => {
    const { kvStore } = providerContext;
    const pollIntervalMs = options?.pollIntervalMs ?? 2e3;
    const maxWaitMs = options?.maxWaitMs ?? 45e3;
    const maxWaitingClickPolls = options?.maxWaitingClickPolls ?? 5;
    try {
      const { response: homeRes, baseUrl: effectiveBaseUrl } = await netMirrorRequest(
        providerContext,
        {
          method: "get",
          baseUrl,
          path: "/mobile/home?app=1",
          extraHeaders: {
            "X-Requested-With": "com.netmirror.app",
            Accept: "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"
          },
          timeout: 8e3,
          allowCloudflarePrompt: true
        }
      );
      if (isCloudflareChallenge(homeRes)) {
        return void 0;
      }
      const initialCookie = getSetCookieList(homeRes.headers).map((c) => c.split(";")[0].trim()).filter(Boolean).join("; ");
      const directToken = extractHeaderSessionToken(homeRes.headers);
      if (directToken) {
        await persistSessionToken(kvStore, directToken);
        return directToken;
      }
      const html = typeof homeRes.data === "string" ? homeRes.data : "";
      const matchAddHash = html.match(/data-addhash=["']([^"']+)["']/);
      const addhash = matchAddHash ? matchAddHash[1] : null;
      if (!addhash) {
        const jarToken = await readJarSessionToken(providerContext, effectiveBaseUrl);
        if (jarToken) {
          await persistSessionToken(kvStore, jarToken);
          return jarToken;
        }
        return void 0;
      }
      const { userverUrl, verifyUrl, verifyField } = extractNetMirrorVerifyConfig(
        html,
        effectiveBaseUrl,
        addhash
      );
      const triggered = await triggerNetMirrorUserver(
        providerContext,
        effectiveBaseUrl,
        userverUrl,
        initialCookie
      );
      if (!triggered) {
        return void 0;
      }
      const pollCookie = buildPollCookie(addhash, initialCookie);
      const verifyOrigin = extractOrigin(verifyUrl) || effectiveBaseUrl;
      const startTime = Date.now();
      let verifiedToken;
      let waitingClickCount = 0;
      while (Date.now() - startTime < maxWaitMs) {
        if (pollIntervalMs > 0) {
          await new Promise((resolve) => setTimeout(resolve, pollIntervalMs));
        }
        try {
          const { response: vRes } = await netMirrorRequest(providerContext, {
            method: "post",
            baseUrl: verifyOrigin,
            path: verifyUrl,
            data: `${verifyField}=${encodeURIComponent(addhash)}`,
            cookieStr: pollCookie,
            extraHeaders: {
              "X-Requested-With": "XMLHttpRequest",
              "Content-Type": "application/x-www-form-urlencoded; charset=UTF-8",
              Referer: `${effectiveBaseUrl}/mobile/home`,
              Origin: effectiveBaseUrl
            },
            timeout: 5e3,
            allowCloudflarePrompt: false
          });
          const vData = parseJsonBody(vRes.data);
          verifiedToken = extractHeaderSessionToken(vRes.headers) || await readJarSessionToken(providerContext, effectiveBaseUrl);
          if (verifiedToken) {
            break;
          }
          if (isCloudflareChallenge(vRes)) {
            break;
          }
          const statusUp = vData?.statusup || "";
          if (statusUp.toLowerCase().includes("all done")) {
            const reloadRes = await netMirrorRequest(providerContext, {
              method: "get",
              baseUrl: effectiveBaseUrl,
              path: "/mobile/home?app=1",
              cookieStr: pollCookie,
              extraHeaders: {
                "X-Requested-With": "com.netmirror.app",
                Accept: "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"
              },
              timeout: 6e3,
              allowCloudflarePrompt: false
            }).then((r) => r.response).catch(() => null);
            verifiedToken = extractHeaderSessionToken(reloadRes?.headers) || await readJarSessionToken(providerContext, effectiveBaseUrl);
            break;
          }
          if (/waiting for your ads click/i.test(statusUp)) {
            waitingClickCount++;
            if (waitingClickCount >= maxWaitingClickPolls) {
              break;
            }
          } else {
            waitingClickCount = 0;
          }
        } catch {
        }
      }
      if (verifiedToken) {
        await persistSessionToken(kvStore, verifiedToken);
      }
      return verifiedToken;
    } catch (err) {
      console.log("Mobile ad verification notice:", err?.message || err);
      return void 0;
    }
  };
  var unlockPromises = /* @__PURE__ */ new Map();
  var unlockSharedSession = (providerContext, baseUrl) => {
    let promise = unlockPromises.get(baseUrl);
    if (!promise) {
      promise = unlockNetMirrorMobileSession(providerContext, baseUrl).finally(() => {
        unlockPromises.delete(baseUrl);
      });
      unlockPromises.set(baseUrl, promise);
    }
    return promise;
  };
  var usableSessionToken = (value) => {
    if (typeof value !== "string" || !value.trim()) return void 0;
    let token = value.trim();
    try {
      token = decodeURIComponent(token);
    } catch {
    }
    if (token.includes("::99")) return void 0;
    const timestamp = token.split("::")[2];
    if (timestamp && /^\d{10}$/.test(timestamp) && Date.now() / 1e3 - Number(timestamp) >= 43200) return void 0;
    return token;
  };
  var getNetMirrorCookie = async (providerContext, ott, unlockIfMissing = true) => {
    const { kvStore } = providerContext;
    const baseUrl = await getNetMirrorBaseUrl(providerContext);
    const ottCookie = ott === "hs" ? "dp" : ott === "pv" ? "pv" : "nf";
    let t_hash_t;
    try {
      if (kvStore) {
        const cached = await kvStore.get("t_hash_t_data");
        const userToken = usableSessionToken(await kvStore.get("t_hash_t"));
        if (userToken && userToken !== usableSessionToken(cached?.token)) {
          t_hash_t = userToken;
          await kvStore.set("t_hash_t_data", { token: t_hash_t, ts: Date.now() });
        }
        if (!t_hash_t && cached && Date.now() - cached.ts < 432e5) {
          t_hash_t = usableSessionToken(cached.token);
        }
      }
    } catch {
    }
    if (!t_hash_t) {
      t_hash_t = await readJarSessionToken(providerContext, baseUrl);
      if (t_hash_t) {
        await persistSessionToken(kvStore, t_hash_t);
      }
    }
    if (!t_hash_t && unlockIfMissing) {
      t_hash_t = await unlockSharedSession(providerContext, baseUrl);
      if (t_hash_t) {
        await persistSessionToken(kvStore, t_hash_t);
      }
    }
    return [t_hash_t ? `t_hash_t=${t_hash_t}` : "", "hd=on", `ott=${ottCookie}`].filter(Boolean).join("; ");
  };
  var resolveNewTvApiBase = async (providerContext) => {
    const { axios, kvStore } = providerContext;
    try {
      if (kvStore) {
        const cached = await kvStore.get("newtv_api_base");
        if (cached && cached.apiBase && Date.now() - cached.ts < 864e5) {
          return cached.apiBase;
        }
      }
    } catch {
    }
    for (const domain of NETMIRROR_DISCOVERY_DOMAINS) {
      try {
        const res = await axios.get(`${domain}/checknewtv.php`, {
          headers: {
            "X-Requested-With": "NetmirrorNewTV v1.0",
            "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:136.0) Gecko/20100101 Firefox/136.0 /OS.GatuNewTV v1.0",
            Accept: "application/json, text/plain, */*"
          },
          timeout: 4e3
        });
        const tokenHash = parseJsonBody(res.data)?.token_hash;
        if (tokenHash) {
          const apiBase = decodeBase64Utf8(tokenHash).trim().replace(/\/+$/, "");
          if (extractOrigin(apiBase)) {
            if (kvStore) {
              await kvStore.set("newtv_api_base", { apiBase, ts: Date.now() });
            }
            return apiBase;
          }
        }
      } catch {
      }
    }
    return "https://tv.imgcdn.kim";
  };
  var getPosterUrl = (id, prefix) => {
    if (prefix === "pv") {
      return id.length > 10 ? `https://imgcdn.kim/pv/v/350/${id}.jpg` : `https://imgcdn.kim/pv/341/${id}.jpg`;
    }
    if (prefix === "hs") {
      return `https://imgcdn.kim/hs/v/166/${id}.jpg`;
    }
    return `https://imgcdn.kim/poster/v/${id}.jpg`;
  };
  var netMirrorSearch = async ({
    searchQuery,
    page,
    prefix,
    signal,
    providerContext
  }) => {
    try {
      if (page > 1) return [];
      const baseUrl = await getNetMirrorBaseUrl(providerContext);
      const query = searchQuery?.trim();
      if (!query) return [];
      const cookies = await getNetMirrorCookie(providerContext, prefix);
      const t = Math.round(Date.now() / 1e3);
      const searchPath = `/mobile/search.php?s=${encodeURIComponent(query)}&t=${t}`;
      const { response: res } = await netMirrorRequest(providerContext, {
        method: "get",
        baseUrl,
        path: searchPath,
        cookieStr: cookies,
        signal,
        allowCloudflarePrompt: true
      });
      if (!res || res.status < 200 || res.status >= 300 || isCloudflareChallenge(res)) {
        return [];
      }
      const body = parseJsonBody(res.data);
      const results = body?.searchResult || [];
      const catalog = [];
      for (const item of results) {
        const id = item?.id;
        const title = item?.t || "";
        if (!id) continue;
        const image = getPosterUrl(id, prefix);
        const link = `${id}|${prefix}|${encodeURIComponent(title)}`;
        catalog.push({
          title,
          link,
          image,
          tag: item?.y || (item?.r && item.r !== "Series" ? item.r : void 0),
          aspectRatio: prefix === "pv" ? 16 / 9 : void 0
        });
      }
      return catalog;
    } catch (err) {
      console.error(`netMirrorSearch error [${prefix}]:`, err);
      return [];
    }
  };
  var homeTrayCache = /* @__PURE__ */ new Map();
  var inFlightHomeTrays = /* @__PURE__ */ new Map();
  var titleCache = /* @__PURE__ */ new Map();
  var parseHtmlTrays = (html, cheerio) => {
    const trays = [];
    if (!html || typeof html !== "string") return trays;
    if (cheerio && typeof cheerio.load === "function") {
      try {
        const $ = cheerio.load(html);
        $(".tray-container").each((_i, el) => {
          const title = $(el).find("h2").first().text().trim();
          const items = [];
          $(el).find("article").each((_j, art) => {
            const a = $(art).find("a[data-post]").first();
            const id = a.attr("data-post") || $(art).attr("data-post");
            const img = $(art).find("img").attr("data-src") || $(art).find("img").attr("src");
            const alt = $(art).find("img").attr("alt") || "";
            if (id) {
              items.push({ id, image: img || "", alt });
            }
          });
          if (title && items.length > 0) {
            trays.push({ title, items });
          }
        });
        $("#top10, .top10").each((_i, el) => {
          const title = $(el).find("span").first().text().trim() || "Top 10 Today";
          const items = [];
          $(el).find(".top10-post, article").each((_j, art) => {
            const a = $(art).find("a[data-post]").first();
            const id = a.attr("data-post") || $(art).attr("data-post");
            const img = $(art).find("img").attr("data-src") || $(art).find("img").attr("src");
            if (id) {
              items.push({ id, image: img || "", alt: "" });
            }
          });
          if (title && items.length > 0 && !trays.some((t) => t.title.toLowerCase() === title.toLowerCase())) {
            trays.push({ title, items });
          }
        });
        if (trays.length > 0) return trays;
      } catch {
      }
    }
    const traySections = html.split(/class="[^"]*tray-container[^"]*"/);
    for (let i = 1; i < traySections.length; i++) {
      const sec = traySections[i];
      const h2Match = sec.match(/<h2[^>]*>([^<]+)<\/h2>/);
      const title = h2Match ? h2Match[1].trim() : "";
      const items = [];
      const artMatches = sec.match(/<article[\s\S]*?<\/article>/g) || [];
      for (const art of artMatches) {
        const idMatch = art.match(/data-post="([^"]+)"/);
        const imgMatch = art.match(/data-src="([^"]+)"/) || art.match(/src="([^"]+)"/);
        const altMatch = art.match(/alt="([^"]*)"/);
        if (idMatch) {
          items.push({
            id: idMatch[1],
            image: imgMatch ? imgMatch[1] : "",
            alt: altMatch ? altMatch[1] : ""
          });
        }
      }
      if (title && items.length > 0 && !trays.some((t) => t.title.toLowerCase() === title.toLowerCase())) {
        trays.push({ title, items });
      }
    }
    return trays;
  };
  var getCachedHomeTrays = async (providerContext, prefix) => {
    const baseUrl = await getNetMirrorBaseUrl(providerContext);
    const cacheKey = `${baseUrl}|${prefix}`;
    const cached = homeTrayCache.get(cacheKey);
    if (cached && Date.now() - cached.timestamp < 9e5) {
      return cached.trays;
    }
    const existingRequest = inFlightHomeTrays.get(cacheKey);
    if (existingRequest) {
      return existingRequest;
    }
    const requestPromise = (async () => {
      try {
        const { cheerio } = providerContext;
        let cookies = await getNetMirrorCookie(providerContext, prefix, false);
        const path = "/mobile/home?app=1";
        const homeAcceptHeaders = {
          Accept: "text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,image/apng,*/*;q=0.8,application/signed-exchange;v=b3;q=0.7",
          "Accept-Language": "en-IN,en-US;q=0.9,en;q=0.8",
          "X-Requested-With": "XMLHttpRequest"
        };
        const { response: res, baseUrl: effectiveBaseUrl } = await netMirrorRequest(
          providerContext,
          {
            method: "get",
            baseUrl,
            path,
            cookieStr: cookies,
            extraHeaders: {
              ...homeAcceptHeaders,
              Referer: `${baseUrl}/mobile/home?app=1`
            },
            timeout: 1e4,
            allowCloudflarePrompt: true
          }
        );
        if (isCloudflareChallenge(res)) {
          return cached ? cached.trays : [];
        }
        const html = typeof res.data === "string" ? res.data : "";
        let trays = parseHtmlTrays(html, cheerio);
        if (trays.length === 0 && (html.includes("data-addhash") || html.includes("verify2.php") || !cookies.includes("t_hash_t="))) {
          if (providerContext.kvStore) {
            try {
              await providerContext.kvStore.delete("t_hash_t");
              await providerContext.kvStore.delete("t_hash_t_data");
            } catch {
            }
          }
          const newCookie = await unlockSharedSession(providerContext, effectiveBaseUrl);
          if (newCookie && !newCookie.includes("::99")) {
            const freshCookies = `t_hash_t=${newCookie}; hd=on; ott=${prefix === "hs" ? "dp" : prefix === "pv" ? "pv" : "nf"}`;
            cookies = freshCookies;
            const { response: retryRes } = await netMirrorRequest(providerContext, {
              method: "get",
              baseUrl: effectiveBaseUrl,
              path,
              cookieStr: freshCookies,
              extraHeaders: {
                ...homeAcceptHeaders,
                Referer: `${effectiveBaseUrl}/mobile/home?app=1`
              },
              timeout: 1e4,
              allowCloudflarePrompt: false
            });
            trays = parseHtmlTrays(
              typeof retryRes?.data === "string" ? retryRes.data : "",
              cheerio
            );
          }
        }
        if (prefix === "hs") {
          try {
            const hsCookies = cookies.replace("ott=dp", "ott=hs").replace("ott=nf", "ott=hs");
            const { response: hsRes } = await netMirrorRequest(providerContext, {
              method: "get",
              baseUrl: effectiveBaseUrl,
              path,
              cookieStr: hsCookies,
              extraHeaders: {
                ...homeAcceptHeaders,
                Referer: `${effectiveBaseUrl}/mobile/home?app=1`
              },
              timeout: 1e4,
              allowCloudflarePrompt: false
            });
            const hsTrays = parseHtmlTrays(
              typeof hsRes?.data === "string" ? hsRes.data : "",
              cheerio
            );
            for (const ht of hsTrays) {
              if (!trays.some((t) => t.title.toLowerCase() === ht.title.toLowerCase())) {
                trays.push(ht);
              }
            }
          } catch {
          }
        }
        if (trays.length > 0) {
          const entry = { trays, timestamp: Date.now() };
          homeTrayCache.set(`${effectiveBaseUrl}|${prefix}`, entry);
          if (effectiveBaseUrl !== baseUrl) {
            homeTrayCache.set(cacheKey, entry);
          }
          return trays;
        }
      } catch (err) {
        console.error(`getCachedHomeTrays error [${prefix}]:`, err);
      }
      return cached ? cached.trays : [];
    })().finally(() => {
      if (inFlightHomeTrays.get(cacheKey) === requestPromise) {
        inFlightHomeTrays.delete(cacheKey);
      }
    });
    inFlightHomeTrays.set(cacheKey, requestPromise);
    return requestPromise;
  };
  var netMirrorGetPosts = async ({
    filter,
    page,
    prefix,
    signal,
    providerContext
  }) => {
    try {
      if (page > 1) return [];
      const { axios } = providerContext;
      const baseUrl = await getNetMirrorBaseUrl(providerContext);
      const prefixPath = prefix ? `${prefix}/` : "";
      const t = Math.round(Date.now() / 1e3);
      const cleanFilter = (filter || "").trim().toLowerCase();
      const trays = await getCachedHomeTrays(providerContext, prefix);
      const aliasMap = {
        "us tv shows": "us tv shows",
        "us & international tv shows": "us tv shows dubbed in hindi",
        "action": prefix === "pv" ? "action films" : "blockbuster movies",
        "action & adventure": prefix === "pv" ? "action films" : "blockbuster movies",
        "get in on the action": prefix === "pv" ? "action films" : "blockbuster movies",
        "action films": "action films",
        "drama": prefix === "pv" ? "drama series" : "emotional tv shows",
        "tv dramas": prefix === "pv" ? "drama series" : "emotional tv shows",
        "drama series": "drama series",
        "sci-fi": prefix === "pv" ? "science fiction movies" : "exciting tv shows",
        "sci-fi & fantasy": prefix === "pv" ? "science fiction movies" : "exciting tv shows",
        "tv sci-fi & fantasy": prefix === "pv" ? "science fiction movies" : "exciting tv shows",
        "mystery & thriller": prefix === "pv" ? "mystery and thriller movies" : "crime tv shows",
        "tv thrillers & mysteries": prefix === "pv" ? "mystery and thriller movies" : "crime tv shows",
        "suspense & thriller": prefix === "pv" ? "mystery and thriller movies" : "crime tv shows",
        "comedy": prefix === "pv" ? "comedy movies" : "casual viewing",
        "comedy movies": "comedy movies",
        "kids & family": prefix === "pv" ? "kids and family movies" : "teen tv shows",
        "kids & family movies": "kids and family movies",
        "children & family tv": prefix === "pv" ? "kids and family movies" : "teen tv shows",
        "asian movies & tv": "hindi movies & tv",
        "exciting movies": "exciting tv shows",
        "your next watch": "crowd pleasers",
        "gems for you": "gems for you",
        "international tv shows": "us tv shows dubbed in hindi",
        "korean": "korean",
        "korean dramas": "korean",
        "hotstar specials": "hotstar specials",
        "latest releases": "latest releases",
        "horror": prefix === "pv" ? "horror films" : "horror stories",
        "horror films": "horror films",
        "horror stories": "horror stories",
        "only on netflix": "only on netflix",
        "new on netflix": "new on netflix",
        "top movies": "top 10 movies in netflix today",
        "featured originals: series": "featured originals: series",
        "featured originals: movies": "featured originals: movies",
        "latest movies": "latest movies"
      };
      let matchedTray = trays.find(
        (tr) => tr.title.toLowerCase() === cleanFilter
      );
      if (!matchedTray && aliasMap[cleanFilter]) {
        const alias = aliasMap[cleanFilter];
        matchedTray = trays.find(
          (tr) => tr.title.toLowerCase() === alias
        );
      }
      if (!matchedTray) {
        matchedTray = trays.find((tr) => {
          const trTitle = tr.title.toLowerCase();
          return trTitle.includes(cleanFilter) || cleanFilter.includes(trTitle);
        });
      }
      if (!matchedTray && trays.length > 0) {
        matchedTray = trays[0];
      }
      if (matchedTray && matchedTray.items.length > 0) {
        const effectiveBaseUrl2 = await getNetMirrorBaseUrl(providerContext);
        const cookies2 = await getNetMirrorCookie(providerContext, prefix);
        const itemsToFetch = matchedTray.items.filter(
          (it) => !titleCache.has(it.id) && !it.alt?.trim()
        );
        if (itemsToFetch.length > 0) {
          await Promise.all(
            itemsToFetch.map(async (it) => {
              try {
                const { response: postRes } = await netMirrorRequest(providerContext, {
                  method: "get",
                  baseUrl: effectiveBaseUrl2,
                  path: `/mobile/${prefixPath}post.php?id=${it.id}&t=${t}`,
                  cookieStr: cookies2,
                  timeout: 6e3,
                  allowCloudflarePrompt: false
                });
                const tData = postRes.status >= 200 && postRes.status < 300 && !isCloudflareChallenge(postRes) ? parseJsonBody(postRes.data) : null;
                if (tData && tData.title) {
                  titleCache.set(it.id, tData.title);
                }
              } catch {
              }
            })
          );
        }
        const catalog2 = [];
        for (const it of matchedTray.items) {
          const title = titleCache.get(it.id) || it.alt?.trim() || `Item ${it.id}`;
          const image = it.image || getPosterUrl(it.id, prefix);
          const link = `${it.id}|${prefix}|${encodeURIComponent(title)}`;
          catalog2.push({
            title,
            link,
            image,
            aspectRatio: prefix === "pv" ? 16 / 9 : void 0
          });
        }
        return catalog2;
      }
      const effectiveBaseUrl = await getNetMirrorBaseUrl(providerContext);
      const cookies = await getNetMirrorCookie(providerContext, prefix, false);
      const { response: res } = await netMirrorRequest(providerContext, {
        method: "get",
        baseUrl: effectiveBaseUrl,
        path: `/mobile/search.php?s=${encodeURIComponent(filter)}&t=${t}`,
        cookieStr: cookies,
        signal,
        allowCloudflarePrompt: false
      });
      const searchData = res && res.status >= 200 && res.status < 300 && !isCloudflareChallenge(res) ? parseJsonBody(res.data) : null;
      const results = searchData?.searchResult || [];
      const catalog = [];
      for (const item of results) {
        const id = item?.id;
        const title = item?.t || "";
        if (!id) continue;
        titleCache.set(String(id), title);
        const image = getPosterUrl(id, prefix);
        const link = `${id}|${prefix}|${encodeURIComponent(title)}`;
        catalog.push({
          title,
          link,
          image,
          tag: item?.y || (item?.r && item.r !== "Series" ? item.r : void 0),
          aspectRatio: prefix === "pv" ? 16 / 9 : void 0
        });
      }
      if (catalog.length === 0 && trays.length > 0 && trays[0].items.length > 0) {
        for (const it of trays[0].items) {
          const title = titleCache.get(it.id) || it.alt?.trim() || `Item ${it.id}`;
          const image = it.image || getPosterUrl(it.id, prefix);
          const link = `${it.id}|${prefix}|${encodeURIComponent(title)}`;
          catalog.push({
            title,
            link,
            image,
            aspectRatio: prefix === "pv" ? 16 / 9 : void 0
          });
        }
      }
      return catalog;
    } catch (err) {
      console.error(`netMirrorGetPosts error [${prefix}]:`, err);
      return [];
    }
  };
  var netMirrorGetMeta = async ({
    link,
    prefix: defaultPrefix,
    providerContext
  }) => {
    const { axios } = providerContext;
    const baseUrl = await getNetMirrorBaseUrl(providerContext);
    let id = "";
    let prefix = defaultPrefix;
    let titleFromLink = "";
    if (link.includes("|")) {
      const parts = link.split("|");
      id = parts[0];
      prefix = parts[1] || defaultPrefix;
      if (parts[2]) {
        try {
          titleFromLink = decodeURIComponent(parts[2]);
        } catch {
          titleFromLink = parts[2];
        }
      }
    } else if (link.includes("id=")) {
      try {
        id = link.split("id=")[1].split("&")[0];
        if (link.includes("title=")) {
          titleFromLink = decodeURIComponent(link.split("title=")[1].split("&")[0]);
        }
      } catch {
      }
    } else {
      id = link;
    }
    const cookies = await getNetMirrorCookie(providerContext, prefix);
    const prefixPath = prefix ? `${prefix}/` : "";
    const t = Math.round(Date.now() / 1e3);
    let title = titleFromLink;
    let synopsis = "";
    let image = getPosterUrl(id, prefix);
    let poster = prefix === "pv" ? `https://imgcdn.kim/pv/v/${id}.jpg` : void 0;
    let cast = [];
    const tags = [];
    let imdbId = "";
    let type = "movie";
    const linkList = [];
    try {
      const { response: res } = await netMirrorRequest(providerContext, {
        method: "get",
        baseUrl,
        path: `/mobile/${prefixPath}post.php?id=${id}&t=${t}`,
        cookieStr: cookies,
        allowCloudflarePrompt: true
      });
      const data = res && res.status >= 200 && res.status < 300 && !isCloudflareChallenge(res) ? parseJsonBody(res.data) : null;
      if (data) {
        title = data.title || title;
        synopsis = data.desc || "";
        if (data.year) tags.push(String(data.year));
        if (typeof data.genre === "string") {
          data.genre.split(",").forEach((g) => {
            const trimmed = g.trim();
            if (trimmed) tags.push(trimmed);
          });
        }
        if (typeof data.match === "string" && data.match.includes("IMDb")) {
          tags.push(data.match);
        }
        if (typeof data.cast === "string") {
          cast = data.cast.split(",").map((c) => c.trim()).filter(Boolean);
        }
        if (Array.isArray(data.season) && data.season.length > 0) {
          type = "series";
          data.season.forEach((s) => {
            const sNum = String(s.s || s.name || "1").replace(/[^0-9]/g, "") || "1";
            const seasonNumber = toValidSeason(sNum);
            linkList.push({
              ...seasonNumber !== void 0 ? { seasonNumber } : {},
              title: `Season ${s.s || s.name || "1"}`,
              episodesLink: `${s.id}|${id}|${prefix}|${encodeURIComponent(title)}|${sNum}`
            });
          });
        } else if (Array.isArray(data.episodes) && data.episodes.length > 0) {
          type = "series";
          linkList.push({
            seasonNumber: 1,
            title: "Season 1",
            episodesLink: `${id}|${id}|${prefix}|${encodeURIComponent(title)}|1`
          });
        } else {
          type = "movie";
          linkList.push({
            title: title || "Movie",
            directLinks: [
              {
                title: title || "Movie",
                link: `${id}|${prefix}|${encodeURIComponent(title)}`,
                type: "movie"
              }
            ]
          });
        }
      }
    } catch (err) {
      console.error(`netMirrorGetMeta post.php error [${prefix}]:`, err);
    }
    if (linkList.length === 0) {
      linkList.push({
        title: title || "Movie",
        directLinks: [
          {
            title: title || "Movie",
            link: `${id}|${prefix}|${encodeURIComponent(title)}`,
            type: "movie"
          }
        ]
      });
    }
    return {
      title: title || "Unknown Title",
      synopsis: synopsis || "",
      image: image || "",
      poster,
      imdbId,
      type,
      cast: cast.length > 0 ? cast : void 0,
      tags: tags.length > 0 ? tags : void 0,
      linkList
    };
  };
  var netMirrorGetEpisodes = async ({
    seasonId,
    prefix: defaultPrefix,
    signal,
    providerContext
  }) => {
    const { axios } = providerContext;
    const baseUrl = await getNetMirrorBaseUrl(providerContext);
    const t = Math.round(Date.now() / 1e3);
    let sid = seasonId;
    let seriesId = seasonId;
    let prefix = defaultPrefix;
    let seriesTitle = "";
    let seasonNumber = 1;
    if (seasonId.includes("|")) {
      const parts = seasonId.split("|");
      sid = parts[0];
      seriesId = parts[1] || sid;
      prefix = parts[2] || defaultPrefix;
      if (parts[3]) {
        try {
          seriesTitle = decodeURIComponent(parts[3]);
        } catch {
          seriesTitle = parts[3];
        }
      }
      if (parts[4]) {
        seasonNumber = parseInt(parts[4], 10) || 1;
      }
    }
    const cookies = await getNetMirrorCookie(providerContext, prefix);
    const prefixPath = prefix ? `${prefix}/` : "";
    const episodeList = [];
    let effectiveBaseUrl = baseUrl;
    let page = 1;
    let hasMorePages = true;
    while (hasMorePages && page <= 6) {
      try {
        const reqResult = await netMirrorRequest(providerContext, {
          method: "get",
          baseUrl: effectiveBaseUrl,
          path: `/mobile/${prefixPath}episodes.php?s=${sid}&series=${seriesId}&t=${t}&page=${page}`,
          cookieStr: cookies,
          signal,
          allowCloudflarePrompt: page === 1
        });
        effectiveBaseUrl = reqResult.baseUrl;
        const res = reqResult.response;
        const data = res && res.status >= 200 && res.status < 300 && !isCloudflareChallenge(res) ? parseJsonBody(res.data) : null;
        if (Array.isArray(data?.episodes) && data.episodes.length > 0) {
          data.episodes.forEach((episode) => {
            const epNum = String(episode?.ep || "").replace(/[^0-9]/g, "").trim() || `${episodeList.length + 1}`;
            const sNum = String(episode?.s || "").replace(/[^0-9]/g, "").trim() || `${seasonNumber}`;
            const epTitle = episode?.t ? `Episode ${epNum}: ${episode.t}` : `Episode ${epNum}`;
            const validSeason = toValidSeason(sNum);
            const validEpisode = toValidEpisode(episode?.ep != null ? epNum : void 0);
            episodeList.push({
              ...validSeason !== void 0 ? { seasonNumber: validSeason } : {},
              ...validEpisode !== void 0 ? { episodeNumber: validEpisode } : {},
              title: epTitle,
              link: `${episode?.id}|${prefix}|${encodeURIComponent(seriesTitle)}|${sNum}|${epNum}`,
              description: episode?.ep_desc || void 0
            });
          });
          if (data?.nextPageShow && data.nextPageShow > 0) {
            page++;
          } else {
            hasMorePages = false;
          }
        } else {
          hasMorePages = false;
        }
      } catch (err) {
        console.error(`netMirrorGetEpisodes error [${prefix}]:`, err);
        break;
      }
    }
    if (episodeList.length === 0 && sid) {
      episodeList.push({
        title: "Episode 1",
        link: `${sid}|${prefix}|${encodeURIComponent(seriesTitle)}|${seasonNumber}|1`
      });
    }
    return episodeList;
  };
  var buildStreamPlaybackHeaders = async (providerContext, baseUrl, cookies) => {
    const normalizedOrigin = extractOrigin(baseUrl) || baseUrl.replace(/\/+$/, "");
    const cachedCf = await readSiteCfSession(providerContext, normalizedOrigin);
    let jarCfCookie;
    try {
      if (providerContext.getCookies) {
        const siteCookies = await providerContext.getCookies(normalizedOrigin);
        if (siteCookies?.cf_clearance) {
          jarCfCookie = `cf_clearance=${siteCookies.cf_clearance}`;
        }
      }
    } catch {
    }
    const mergedCookie = mergeCookieHeaders(
      jarCfCookie,
      cachedCf?.cookies,
      cookies
    );
    return getNetMirrorMobileHeaders(
      normalizedOrigin,
      mergedCookie,
      cachedCf?.userAgent
    );
  };
  var netMirrorGetStream = async ({
    id: rawId,
    type,
    prefix: defaultPrefix,
    signal,
    providerContext,
    isDownload
  }) => {
    const { axios } = providerContext;
    const baseUrl = await getNetMirrorBaseUrl(providerContext);
    let effectiveBaseUrl = baseUrl;
    let id = rawId;
    let prefix = defaultPrefix;
    let title = "";
    let seasonNum;
    let episodeNum;
    if (rawId.includes("|")) {
      const parts = rawId.split("|");
      id = parts[0];
      prefix = parts[1] || defaultPrefix;
      if (parts[2]) {
        try {
          title = decodeURIComponent(parts[2]);
        } catch {
          title = parts[2];
        }
      }
      if (parts[3]) seasonNum = parseInt(parts[3], 10) || void 0;
      if (parts[4]) episodeNum = parseInt(parts[4], 10) || void 0;
    }
    if (!title) {
      const cachedTitle = titleCache.get(id);
      if (cachedTitle) {
        title = cachedTitle;
      } else {
        try {
          const cookies2 = await getNetMirrorCookie(providerContext, prefix);
          const prefixPath = prefix ? `${prefix}/` : "";
          const t = Math.round(Date.now() / 1e3);
          const postReq = await netMirrorRequest(providerContext, {
            method: "get",
            baseUrl: effectiveBaseUrl,
            path: `/mobile/${prefixPath}post.php?id=${id}&t=${t}`,
            cookieStr: cookies2,
            signal,
            timeout: 3e3,
            allowCloudflarePrompt: true
          });
          effectiveBaseUrl = postReq.baseUrl;
          const pData = postReq.response.status >= 200 && postReq.response.status < 300 && !isCloudflareChallenge(postReq.response) ? parseJsonBody(postReq.response.data) : null;
          if (pData?.title) {
            title = pData.title;
            titleCache.set(id, title);
            if (pData.s && seasonNum === void 0) {
              seasonNum = parseInt(String(pData.s).replace(/[^0-9]/g, ""), 10) || void 0;
            }
            if (pData.ep && episodeNum === void 0) {
              episodeNum = parseInt(String(pData.ep).replace(/[^0-9]/g, ""), 10) || void 0;
            }
          }
        } catch {
        }
      }
    }
    const ottHeader = prefix === "hs" ? "hs" : prefix === "pv" ? "pv" : "nf";
    const serverName = prefix === "hs" ? "Disney+" : prefix === "pv" ? "Prime Video" : "Netflix";
    const streamLinks = [];
    let cookies = "";
    try {
      cookies = await getNetMirrorCookie(providerContext, prefix);
      const tm = Math.round(Date.now() / 1e3);
      const prefixPath = prefix === "hs" ? "hs/" : prefix === "pv" ? "pv/" : "";
      let plData = null;
      const plPathsToTry = [
        ...prefixPath ? [
          `/mobile/${prefixPath}playlist.php?id=${id}&t=${encodeURIComponent(
            title || "Title"
          )}&tm=${tm}`
        ] : [],
        `/mobile/playlist.php?id=${id}&t=${encodeURIComponent(title || "Title")}&tm=${tm}`
      ];
      for (const plPath of plPathsToTry) {
        try {
          const plReq = await netMirrorRequest(providerContext, {
            method: "get",
            baseUrl: effectiveBaseUrl,
            path: plPath,
            cookieStr: cookies,
            signal,
            timeout: 6e3,
            allowCloudflarePrompt: true
          });
          effectiveBaseUrl = plReq.baseUrl;
          if (plReq.response.status < 200 || plReq.response.status >= 300 || isCloudflareChallenge(plReq.response)) {
            continue;
          }
          const parsed = parseJsonBody(plReq.response.data);
          const resData = Array.isArray(parsed) ? parsed[0] : parsed;
          if (resData && Array.isArray(resData.sources) && resData.sources.length > 0) {
            plData = resData;
            break;
          }
        } catch {
        }
      }
      if (!plData || !Array.isArray(plData.sources)) {
        try {
          const playReq = await netMirrorRequest(providerContext, {
            method: "post",
            baseUrl: effectiveBaseUrl,
            path: "/play.php",
            data: `id=${id}`,
            cookieStr: cookies,
            extraHeaders: {
              "Content-Type": "application/x-www-form-urlencoded; charset=UTF-8",
              "X-Requested-With": "XMLHttpRequest"
            },
            signal,
            timeout: 5e3,
            allowCloudflarePrompt: false
          });
          effectiveBaseUrl = playReq.baseUrl;
          const playData = playReq.response.status >= 200 && playReq.response.status < 300 && !isCloudflareChallenge(playReq.response) ? parseJsonBody(playReq.response.data) : null;
          if (playData && playData.h) {
            const playlistPath = `/playlist.php?id=${id}&t=${encodeURIComponent(
              title || "Title"
            )}&tm=${tm}&h=${encodeURIComponent(playData.h)}`;
            const plReq = await netMirrorRequest(providerContext, {
              method: "get",
              baseUrl: effectiveBaseUrl,
              path: playlistPath,
              cookieStr: cookies,
              extraHeaders: {
                Accept: "application/json, text/javascript, */*; q=0.01",
                "X-Requested-With": "XMLHttpRequest"
              },
              signal,
              timeout: 5e3,
              allowCloudflarePrompt: false
            });
            effectiveBaseUrl = plReq.baseUrl;
            if (plReq.response.status >= 200 && plReq.response.status < 300 && !isCloudflareChallenge(plReq.response)) {
              const parsedPl = parseJsonBody(plReq.response.data);
              plData = Array.isArray(parsedPl) ? parsedPl[0] : parsedPl;
            }
          }
        } catch {
        }
      }
      if (plData && Array.isArray(plData.sources)) {
        const subtitles = [];
        if (Array.isArray(plData.tracks)) {
          plData.tracks.forEach((track) => {
            let uri = track.file || "";
            if (uri.startsWith("//")) uri = "https:" + uri;
            if (!uri) return;
            const isVtt = uri.endsWith(".vtt");
            subtitles.push({
              title: track.label || "Subtitle",
              language: track.label || "English",
              type: isVtt ? "text/vtt" : "application/x-subrip",
              uri
            });
          });
        }
        const resolveStreamFileUrl = (rawFile) => {
          if (rawFile.startsWith("//")) return `https:${rawFile}`;
          if (/^https?:\/\//i.test(rawFile)) return rawFile;
          return `${effectiveBaseUrl}${rawFile.startsWith("/") ? "" : "/"}${rawFile}`;
        };
        let streamHeaders = await buildStreamPlaybackHeaders(
          providerContext,
          effectiveBaseUrl,
          cookies
        );
        let hadAbuseVideo = false;
        const firstSource = plData.sources[0];
        if (firstSource && firstSource.file) {
          const testUrl = resolveStreamFileUrl(firstSource.file);
          try {
            const checkRes = await axios.get(testUrl, {
              signal,
              headers: streamHeaders,
              timeout: 2500
            });
            const content = typeof checkRes.data === "string" ? checkRes.data : "";
            if (content.includes("220884") || content.includes("Only Valid Users Allowed")) {
              hadAbuseVideo = true;
            }
          } catch {
          }
        }
        let validSources = [];
        if (!hadAbuseVideo) {
          for (const s of plData.sources) {
            const fUrl = s.file || "";
            if (!fUrl) continue;
            validSources.push({ ...s, file: resolveStreamFileUrl(fUrl) });
          }
        }
        if (hadAbuseVideo) {
          if (providerContext.kvStore) {
            try {
              await providerContext.kvStore.delete("t_hash_t");
              await providerContext.kvStore.delete("t_hash_t_data");
            } catch {
            }
          }
          const newCookie = await unlockSharedSession(providerContext, effectiveBaseUrl);
          if (newCookie && !newCookie.includes("::99")) {
            if (providerContext.kvStore) {
              await providerContext.kvStore.set("t_hash_t", newCookie);
              await providerContext.kvStore.set("t_hash_t_data", {
                token: newCookie,
                ts: Date.now()
              });
            }
            cookies = `t_hash_t=${newCookie}; hd=on; ott=${ottHeader === "hs" ? "dp" : ottHeader}`;
            streamHeaders = await buildStreamPlaybackHeaders(
              providerContext,
              effectiveBaseUrl,
              cookies
            );
            const retryTm = Math.round(Date.now() / 1e3);
            const retryPaths = [
              ...prefixPath ? [
                `/mobile/${prefixPath}playlist.php?id=${id}&t=${encodeURIComponent(
                  title || "Title"
                )}&tm=${retryTm}`
              ] : [],
              `/mobile/playlist.php?id=${id}&t=${encodeURIComponent(
                title || "Title"
              )}&tm=${retryTm}`
            ];
            for (const rPath of retryPaths) {
              try {
                const retryReq = await netMirrorRequest(providerContext, {
                  method: "get",
                  baseUrl: effectiveBaseUrl,
                  path: rPath,
                  cookieStr: cookies,
                  signal,
                  timeout: 5e3,
                  allowCloudflarePrompt: false
                });
                if (retryReq.response.status < 200 || retryReq.response.status >= 300 || isCloudflareChallenge(retryReq.response)) {
                  continue;
                }
                const parsedRetry = parseJsonBody(retryReq.response.data);
                const newPlData = Array.isArray(parsedRetry) ? parsedRetry[0] : parsedRetry;
                if (newPlData && Array.isArray(newPlData.sources) && newPlData.sources.length > 0) {
                  validSources = [];
                  for (const s of newPlData.sources) {
                    const fUrl = s.file || "";
                    if (!fUrl) continue;
                    validSources.push({ ...s, file: resolveStreamFileUrl(fUrl) });
                  }
                  break;
                }
              } catch {
              }
            }
          }
        }
        validSources.forEach((source) => {
          const fileUrl = source.file;
          let quality = "1080";
          const label = (source.label || "").toLowerCase();
          if (label.includes("full hd") || fileUrl.includes("1080p")) quality = "1080";
          else if (label.includes("mid hd") || fileUrl.includes("720p")) quality = "720";
          else if (label.includes("low hd") || fileUrl.includes("480p")) quality = "480";
          else if (label.includes("360p")) quality = "360";
          streamLinks.push({
            server: `${serverName} ${source.label || "HLS"}`,
            link: fileUrl,
            type: "m3u8",
            quality,
            subtitles: subtitles.length > 0 ? subtitles : void 0,
            headers: streamHeaders
          });
        });
      }
    } catch (err) {
      console.log(`Native NetMirror playlist flow for ${id}:`, err);
    }
    if (streamLinks.length === 0) {
      try {
        const apiBase = await resolveNewTvApiBase(providerContext);
        const playerUrl = `${apiBase}/newtv/player.php?id=${id}`;
        const res = await axios.get(playerUrl, {
          signal,
          headers: {
            Ott: ottHeader,
            "X-Requested-With": "NetmirrorNewTV v1.0",
            "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:136.0) Gecko/20100101 Firefox/136.0 /OS.GatuNewTV v1.0",
            Accept: "application/json, text/plain, */*"
          },
          timeout: 5e3
        });
        const data = res.data;
        if (data && data.status === "ok" && data.video_link && !data.video_link.includes("220884")) {
          try {
            const m3u8Res = await axios.get(data.video_link, {
              signal,
              headers: { Referer: data.referer || `${effectiveBaseUrl}/` },
              timeout: 4e3
            });
            const m3u8Text = typeof m3u8Res.data === "string" ? m3u8Res.data : "";
            if (!m3u8Text.includes("220884")) {
              const variantLines = m3u8Text.split("\n").map((l) => l.trim()).filter((l) => l.startsWith("http") && !l.includes("220884"));
              for (const vUrl of variantLines) {
                let q = "1080";
                if (vUrl.includes("720p")) q = "720";
                else if (vUrl.includes("480p")) q = "480";
                else if (vUrl.includes("360p")) q = "360";
                streamLinks.push({
                  server: `${serverName} HLS (${q}p)`,
                  link: vUrl,
                  type: "m3u8",
                  quality: q,
                  headers: {
                    Referer: `${effectiveBaseUrl}/`,
                    Origin: effectiveBaseUrl
                  }
                });
              }
            }
          } catch {
          }
        }
      } catch (err) {
        console.error(`NewTV player API failed for ${id}:`, err);
      }
    }
    const cleanStreamLinks = streamLinks.filter(
      (s) => !s.link.includes("220884") && !s.server.includes("220884")
    );
    if (cleanStreamLinks.length === 0) {
      cleanStreamLinks.push({
        server: `${serverName} HLS`,
        link: `${effectiveBaseUrl}/mobile/hls/${id}.m3u8`,
        type: "m3u8",
        quality: "1080",
        headers: await buildStreamPlaybackHeaders(
          providerContext,
          effectiveBaseUrl,
          cookies
        )
      });
    }
    cleanStreamLinks.sort((a, b) => {
      if (isDownload) {
        if (a.type === "mp4" && b.type !== "mp4") return -1;
        if (b.type === "mp4" && a.type !== "mp4") return 1;
      }
      const qA = parseInt(a.quality || "0", 10);
      const qB = parseInt(b.quality || "0", 10);
      return qB - qA;
    });
    return cleanStreamLinks;
  };

  // vega-providers/providers/netflixMirror/posts.ts
  var getPosts = async function({
    filter,
    page,
    providerValue,
    signal,
    providerContext
  }) {
    return netMirrorGetPosts({
      filter,
      page,
      prefix: "",
      providerValue,
      signal,
      providerContext
    });
  };
  var getSearchPosts = async function({
    searchQuery,
    page,
    providerValue,
    signal,
    providerContext
  }) {
    return netMirrorSearch({
      searchQuery,
      page,
      prefix: "",
      providerValue,
      signal,
      providerContext
    });
  };

  // vega-providers/providers/netflixMirror/meta.ts
  var getMeta = async function({
    link,
    providerContext
  }) {
    return netMirrorGetMeta({
      link,
      prefix: "",
      providerContext
    });
  };

  // vega-providers/providers/netflixMirror/episodes.ts
  var getEpisodes = async function({
    url: link,
    providerContext
  }) {
    return netMirrorGetEpisodes({
      seasonId: link,
      prefix: "",
      providerContext
    });
  };

  // vega-providers/providers/netflixMirror/stream.ts
  var getStream = async ({
    link: id,
    type,
    signal,
    providerContext,
    isDownload
  }) => {
    return netMirrorGetStream({
      id,
      type,
      prefix: "",
      signal,
      providerContext,
      isDownload
    });
  };

  // vesper-entries/netflix.ts
  var kvStoreMap = /* @__PURE__ */ new Map();
  function makeContext() {
    return {
      axios: {
        get: async (url, config = {}) => {
          const headers = config && config.headers || {};
          const res = await globalThis.fetchv2(url, headers, "GET", null);
          let data = res && res.json !== null && res.json !== void 0 ? res.json : res ? res.body : null;
          if (typeof data === "string") {
            try {
              data = JSON.parse(data);
            } catch (e) {
            }
          }
          return {
            status: res ? res.status : 0,
            data,
            headers: res && res.headers || {},
            request: { res: { responseUrl: url } }
          };
        },
        post: async (url, body, config = {}) => {
          const headers = config && config.headers || {};
          const res = await globalThis.fetchv2(url, headers, "POST", body == null ? null : String(body));
          let data = res && res.json !== null && res.json !== void 0 ? res.json : res ? res.body : null;
          if (typeof data === "string") {
            try {
              data = JSON.parse(data);
            } catch (e) {
            }
          }
          return {
            status: res ? res.status : 0,
            data,
            headers: res && res.headers || {},
            request: { res: { responseUrl: url } }
          };
        }
      },
      kvStore: {
        get: async (key) => kvStoreMap.get(key),
        set: async (key, value) => {
          kvStoreMap.set(key, value);
        },
        delete: async (key) => {
          kvStoreMap.delete(key);
        }
      },
      getCookies: void 0,
      openWebView: void 0,
      cheerio: void 0
    };
  }
  var ctx = makeContext();
  var PROVIDER_VALUE = "netflixMirror";
  var CATALOG = [
    { title: "Only on Netflix", filter: "Only on Netflix" },
    { title: "New on Netflix", filter: "New on Netflix" },
    { title: "Blockbuster Movies", filter: "Blockbuster Movies" },
    { title: "US TV Shows Dubbed in Hindi", filter: "US TV Shows Dubbed in Hindi" }
  ];
  function mapPost(p) {
    return { title: p.title || "", href: p.link || "", image: p.image || "" };
  }
  globalThis.discoveryHome = async function() {
    try {
      const posts = await getPosts({ filter: CATALOG[0].filter, page: 1, providerValue: PROVIDER_VALUE, signal: void 0, providerContext: ctx });
      return { sections: [{ title: CATALOG[0].title, items: (posts || []).map(mapPost) }] };
    } catch (e) {
      return { sections: [] };
    }
  };
  globalThis.discoveryFeed = async function(feedId, page) {
    page = page || 1;
    const filter = feedId || CATALOG[0].filter;
    try {
      const posts = await getPosts({ filter: String(filter), page, providerValue: PROVIDER_VALUE, signal: void 0, providerContext: ctx });
      return (posts || []).map(mapPost);
    } catch (e) {
      return [];
    }
  };
  globalThis.searchResults = async function(query, page) {
    page = page || 0;
    try {
      const posts = await getSearchPosts({ searchQuery: String(query || ""), page: 1, providerValue: PROVIDER_VALUE, signal: void 0, providerContext: ctx });
      return (posts || []).map(mapPost);
    } catch (e) {
      return [];
    }
  };
  globalThis.extractDetails = async function(href) {
    try {
      const info = await getMeta({ link: String(href || ""), providerContext: ctx });
      return {
        title: info && info.title || "",
        description: info && info.synopsis || "",
        image: info && (info.image || info.poster) || "",
        href: String(href || "")
      };
    } catch (e) {
      return { title: "", description: "", image: "", href: String(href || "") };
    }
  };
  globalThis.extractEpisodes = async function(href) {
    try {
      const eps = await getEpisodes({ url: String(href || ""), providerContext: ctx });
      return (eps || []).map((ep) => ({
        number: ep.episodeNumber || 0,
        season: ep.seasonNumber || 1,
        title: ep.title || "",
        href: ep.link || "",
        image: ep.image || ""
      }));
    } catch (e) {
      return [];
    }
  };
  globalThis.extractStreamUrl = async function(episodeHref, lang) {
    try {
      const streams = await getStream({ link: String(episodeHref || ""), type: void 0, signal: void 0, providerContext: ctx, isDownload: false });
      return {
        servers: (streams || []).map((s) => ({
          name: s.server || "",
          url: s.link || "",
          streamType: s.type || "m3u8",
          quality: s.quality || "auto",
          subtitles: s.subtitles || [],
          headers: s.headers || void 0
        }))
      };
    } catch (e) {
      return { servers: [] };
    }
  };
})();
