// OpenSearch / Elasticsearch HTTP client: configuration, URL parsing,
// authentication (Basic, ApiKey, Bearer, AWS SigV4), gzip compression,
// and multi-node round-robin/failover.
//
//     import "opensearch";
//     import "proc";
//     import "time";
//
//     let r = opensearch.from_env(proc.getenv);
//     guard let c = r else |e| { panic(e); }
//     let dl = until_of(time.mono() + 5_000_000_000);
//     let ok_ping = opensearch.ping(c, dl);

import "builder";
import "compress";
import "encoding";
import "httpc";
import "sigv4";
import "strings";

pub let DEFAULT_MAX_RESPONSE_BYTES = 67108864; // 64 MiB

pub enum AuthKind {
    None,
    Basic,
    ApiKey,
    Bearer,
    SigV4,
}

pub gc struct Config {
    endpoints: [str],
    auth_kind: AuthKind,
    username: str,
    password: str,
    api_key: str,
    bearer_token: str,
    aws_region: str,
    aws_service: str,
    aws_access_key: str,
    aws_secret_key: str,
    aws_session_token: str,
    use_gzip: bool,
    max_response_bytes: int,
    ca_path: str,
    headers: map[str]str,
}

pub gc struct Client {
    config: Config,
    http: httpc.Client,
    signer: opt[sigv4.Signer],
    lock: mutex,
    next_node: int,
}

pub gc struct RawResponse {
    status: int,
    headers: map[str]str,
    body: bytes,
}

pub fn default_config(endpoint: str) -> Config {
    let hdrs: map[str]str = {};
    return Config {
        endpoints: [endpoint],
        auth_kind: AuthKind.None,
        username: "",
        password: "",
        api_key: "",
        bearer_token: "",
        aws_region: "",
        aws_service: "es",
        aws_access_key: "",
        aws_secret_key: "",
        aws_session_token: "",
        use_gzip: false,
        max_response_bytes: DEFAULT_MAX_RESPONSE_BYTES,
        ca_path: "",
        headers: hdrs,
    };
}

fn has_crlf(s: str) -> bool {
    for b in to_bytes(s) {
        if b == 10 || b == 13 {
            return true;
        }
    }
    return false;
}

fn normalize_endpoint(raw: str) -> result[str, str] {
    let u = strings.trim(raw);
    while strings.has_suffix(u, "/") {
        u = strings.slice(u, 0, len(u) - 1);
    }
    if len(u) == 0 {
        return err("opensearch: endpoint cannot be empty");
    }
    if has_crlf(u) {
        return err("opensearch: endpoint contains CR or LF");
    }
    if !strings.has_prefix(u, "http://") && !strings.has_prefix(u, "https://") {
        return err("opensearch: endpoint must start with http:// or https://");
    }
    return ok(u);
}

// Validate an index or alias name (1..255 bytes, no path traversal or control chars).
pub fn check_index(name: str) -> result[bool, str] {
    if len(name) == 0 || len(name) > 255 {
        return err("opensearch: index name must be 1 to 255 bytes");
    }
    if name == "." || name == ".." || strings.contains(name, "..") {
        return err("opensearch: index name cannot contain '..'");
    }
    for b in to_bytes(name) {
        let v = b as int;
        if v <= 32 || v == 47 || v == 92 || v == 63 || v == 35 || v == 34 || v == 60 || v == 62 || v == 124 {
            return err("opensearch: index name contains invalid character");
        }
    }
    return ok(true);
}

// Percent-encode a single URL path segment (such as a document ID).
pub fn encode_segment(s: str) -> str {
    return sigv4.uri_encode(s, false);
}

pub fn new_client(cfg: Config) -> result[Client, str] {
    if len(cfg.endpoints) == 0 {
        return err("opensearch: at least one endpoint is required");
    }
    let clean_endpoints: [str] = [];
    for ep in cfg.endpoints {
        guard let norm = normalize_endpoint(ep) else |e| { return err(e); }
        push(clean_endpoints, norm);
    }
    if has_crlf(cfg.username) || has_crlf(cfg.password) || has_crlf(cfg.api_key) || has_crlf(cfg.bearer_token) {
        return err("opensearch: credentials cannot contain CR or LF");
    }
    let max_bytes = cfg.max_response_bytes;
    if max_bytes <= 0 {
        max_bytes = DEFAULT_MAX_RESPONSE_BYTES;
    }
    let hdrs_copy: map[str]str = {};
    for k, v in cfg.headers {
        if has_crlf(k) || has_crlf(v) {
            return err("opensearch: header cannot contain CR or LF");
        }
        hdrs_copy[k] = v;
    }

    let signer_opt: opt[sigv4.Signer] = none;
    if cfg.auth_kind == AuthKind.SigV4 {
        if len(cfg.aws_access_key) == 0 || len(cfg.aws_secret_key) == 0 || len(cfg.aws_region) == 0 {
            return err("opensearch: SigV4 requires aws_access_key, aws_secret_key, and aws_region");
        }
        let svc = cfg.aws_service;
        if len(svc) == 0 {
            svc = "es";
        }
        let s = sigv4.new_signer(cfg.aws_access_key, cfg.aws_secret_key, cfg.aws_region, svc);
        s.session_token = cfg.aws_session_token;
        signer_opt = some(s);
    }

    let out_cfg = Config {
        endpoints: clean_endpoints,
        auth_kind: cfg.auth_kind,
        username: cfg.username,
        password: cfg.password,
        api_key: cfg.api_key,
        bearer_token: cfg.bearer_token,
        aws_region: cfg.aws_region,
        aws_service: cfg.aws_service,
        aws_access_key: cfg.aws_access_key,
        aws_secret_key: cfg.aws_secret_key,
        aws_session_token: cfg.aws_session_token,
        use_gzip: cfg.use_gzip,
        max_response_bytes: max_bytes,
        ca_path: cfg.ca_path,
        headers: hdrs_copy,
    };
    return ok(Client {
        config: out_cfg,
        http: httpc.new_client(),
        signer: signer_opt,
        lock: make_mutex(),
        next_node: 0,
    });
}

// Parse one or more comma-separated http(s)://[user[:pass]@]host[:port] URLs.
pub fn parse_url(raw_url: str) -> result[Config, str] {
    let s = strings.trim(raw_url);
    if len(s) == 0 {
        return err("opensearch: URL cannot be empty");
    }
    let parts = strings.split(s, ",");
    let endpoints: [str] = [];
    let username = "";
    let password = "";
    let has_basic = false;

    for raw_part in parts {
        let part = strings.trim(raw_part);
        if len(part) == 0 {
            continue;
        }
        let scheme = "";
        let rest = "";
        if strings.has_prefix(part, "https://") {
            scheme = "https://";
            rest = strings.slice(part, 8, len(part));
        } else if strings.has_prefix(part, "http://") {
            scheme = "http://";
            rest = strings.slice(part, 7, len(part));
        } else {
            return err("opensearch: URL must start with http:// or https://");
        }
        // Strip trailing slash / path.
        let slash = strings.find(rest, "/");
        if slash >= 0 {
            rest = strings.slice(rest, 0, slash);
        }
        // Optional user:pass@host.
        let at = strings.rfind(rest, "@");
        if at >= 0 {
            let ui = strings.slice(rest, 0, at);
            rest = strings.slice(rest, at + 1, len(rest));
            let colon = strings.find(ui, ":");
            if colon >= 0 {
                guard let u = encoding.url_decode(strings.slice(ui, 0, colon)) else |e| {
                    return err("opensearch: bad username in URL: " + e);
                }
                guard let p = encoding.url_decode(strings.slice(ui, colon + 1, len(ui))) else |e| {
                    return err("opensearch: bad password in URL: " + e);
                }
                username = u;
                password = p;
                has_basic = true;
            } else {
                guard let u = encoding.url_decode(ui) else |e| {
                    return err("opensearch: bad username in URL: " + e);
                }
                username = u;
                has_basic = true;
            }
        }
        if len(rest) == 0 {
            return err("opensearch: URL is missing host");
        }
        push(endpoints, scheme + rest);
    }

    if len(endpoints) == 0 {
        return err("opensearch: URL cannot be empty");
    }
    let cfg = default_config(endpoints[0]);
    cfg.endpoints = endpoints;
    if has_basic {
        cfg.auth_kind = AuthKind.Basic;
        cfg.username = username;
        cfg.password = password;
    }
    return ok(cfg);
}

pub fn connect(url: str) -> result[Client, str] {
    guard let cfg = parse_url(url) else |e| { return err(e); }
    return new_client(cfg);
}

// Reads OPENSEARCH_URL (or ELASTICSEARCH_URL, default http://localhost:9200),
// plus optional auth env vars: OPENSEARCH_API_KEY, OPENSEARCH_BEARER_TOKEN,
// OPENSEARCH_USER/OPENSEARCH_PASSWORD, OPENSEARCH_CA_PATH, OPENSEARCH_COMPRESS.
pub fn from_env(getenv: fn(str) -> opt[str]) -> result[Client, str] {
    let url = getenv("OPENSEARCH_URL") ?? (getenv("ELASTICSEARCH_URL") ?? "http://localhost:9200");
    guard let cfg = parse_url(url) else |e| { return err(e); }

    let api_key = getenv("OPENSEARCH_API_KEY") ?? (getenv("ELASTICSEARCH_API_KEY") ?? "");
    let bearer = getenv("OPENSEARCH_BEARER_TOKEN") ?? "";
    let user = getenv("OPENSEARCH_USER") ?? (getenv("ELASTICSEARCH_USER") ?? "");
    let pass = getenv("OPENSEARCH_PASSWORD") ?? (getenv("ELASTICSEARCH_PASSWORD") ?? "");

    if len(api_key) > 0 {
        cfg.auth_kind = AuthKind.ApiKey;
        cfg.api_key = api_key;
    } else if len(bearer) > 0 {
        cfg.auth_kind = AuthKind.Bearer;
        cfg.bearer_token = bearer;
    } else if len(user) > 0 {
        cfg.auth_kind = AuthKind.Basic;
        cfg.username = user;
        cfg.password = pass;
    }

    let ca = getenv("OPENSEARCH_CA_PATH") ?? "";
    if len(ca) > 0 {
        cfg.ca_path = ca;
    }
    let gz = getenv("OPENSEARCH_COMPRESS") ?? "";
    if gz == "1" || gz == "true" {
        cfg.use_gzip = true;
    }
    return new_client(cfg);
}

pub fn close(c: Client) {
    httpc.close_idle(c.http);
}

fn next_start_index(c: Client) -> int {
    mutex_lock(c.lock);
    defer mutex_unlock(c.lock);
    let idx = c.next_node % len(c.config.endpoints);
    c.next_node = (idx + 1) % len(c.config.endpoints);
    return idx;
}

fn host_from_endpoint(ep: str) -> str {
    if strings.has_prefix(ep, "https://") {
        return strings.slice(ep, 8, len(ep));
    }
    if strings.has_prefix(ep, "http://") {
        return strings.slice(ep, 7, len(ep));
    }
    return ep;
}

fn build_query_string(query: map[str]str) -> str {
    if len(query) == 0 {
        return "";
    }
    return sigv4.canonical_query(query);
}

// Low-level REST request against the cluster.
pub fn do_raw(
    c: Client,
    method: str,
    path: str,
    query: map[str]str,
    body: bytes,
    content_type: str,
    retry_failover: bool,
    deadline: until,
) -> result[RawResponse, str] {
    let send_body = body;
    let use_gzip = c.config.use_gzip;
    if use_gzip && len(body) > 0 {
        guard let gz = compress.gzip(body) else |e| {
            return err("opensearch: gzip request body: " + e);
        }
        send_body = gz;
    }

    let qs = build_query_string(query);
    let n = len(c.config.endpoints);
    let start = next_start_index(c);
    let attempts = 1;
    if retry_failover && n > 1 {
        attempts = n;
    }

    let last_err = "";
    for i in 0..attempts {
        let ep = c.config.endpoints[(start + i) % n];
        let full_url = ep + path;
        if len(qs) > 0 {
            full_url = full_url + "?" + qs;
        }
        let req = httpc.new_request(method, full_url);
        req.body = send_body;
        req.max_redirects = 0;
        if len(c.config.ca_path) > 0 {
            req.ca_path = c.config.ca_path;
        }
        req.headers["Accept"] = "application/json";
        if len(content_type) > 0 && len(send_body) > 0 {
            req.headers["Content-Type"] = content_type;
        }
        if use_gzip {
            req.headers["Accept-Encoding"] = "gzip";
            if len(body) > 0 {
                req.headers["Content-Encoding"] = "gzip";
            }
        }
        for hk, hv in c.config.headers {
            req.headers[hk] = hv;
        }

        // Apply authentication.
        switch c.config.auth_kind {
            case AuthKind.None {}
            case AuthKind.Basic {
                let tok = encoding.base64_encode(to_bytes(c.config.username + ":" + c.config.password));
                req.headers["Authorization"] = "Basic " + tok;
            }
            case AuthKind.ApiKey {
                req.headers["Authorization"] = "ApiKey " + c.config.api_key;
            }
            case AuthKind.Bearer {
                req.headers["Authorization"] = "Bearer " + c.config.bearer_token;
            }
            case AuthKind.SigV4 {
                if let s = c.signer {
                    let amzdate = sigv4.amz_date_now();
                    let phash = sigv4.payload_hash(send_body);
                    let sign_hdrs: map[str]str = {};
                    sign_hdrs["x-amz-content-sha256"] = phash;
                    let auth = sigv4.sign(s, method, host_from_endpoint(ep), path, query, sign_hdrs, phash, amzdate);
                    req.headers["X-Amz-Date"] = amzdate;
                    req.headers["X-Amz-Content-Sha256"] = phash;
                    if len(s.session_token) > 0 {
                        req.headers["X-Amz-Security-Token"] = s.session_token;
                    }
                    req.headers["Authorization"] = auth;
                }
            }
        }

        let resp_r = httpc.client_send(c.http, req, deadline);
        if let resp = resp_r {
            let ce = strings.to_lower(strings.trim(httpc.header(resp, "content-encoding") ?? ""));
            if ce == "gzip" && len(resp.body) > 0 {
                guard let plain = compress.gunzip(resp.body, c.config.max_response_bytes) else |e| {
                    return err("opensearch: gunzip response: " + e);
                }
                resp.body = plain;
            }
            return ok(RawResponse {
                status: resp.status,
                headers: resp.headers,
                body: resp.body,
            });
        } else |e| {
            last_err = e;
        }
    }
    return err("opensearch: request failed: " + last_err);
}

fn check_ok(resp: RawResponse) -> result[RawResponse, str] {
    if resp.status >= 200 && resp.status < 300 {
        return ok(resp);
    }
    return err(format_error(parse_error(resp.status, to_str(resp.body))));
}

fn refresh_query(refresh_mode: str) -> result[map[str]str, str] {
    let q: map[str]str = {};
    if len(refresh_mode) == 0 {
        return ok(q);
    }
    if refresh_mode != "true" && refresh_mode != "false" && refresh_mode != "wait_for" {
        return err("opensearch: refresh_mode must be '', 'true', 'false', or 'wait_for'");
    }
    q["refresh"] = refresh_mode;
    return ok(q);
}
