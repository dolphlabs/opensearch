import "compress";
import "http";
import "net";
import "strings";
import "time";

gc struct Article {
    title: str,
    views: int,
}

fn test_parse_url_and_auth() {
    let r = parse_url("https://admin:p%40ss@os1.local:9200,https://os2.local:9200/");
    guard let cfg = r else |e| { panic(e); }
    assert(len(cfg.endpoints) == 2);
    assert(cfg.endpoints[0] == "https://os1.local:9200");
    assert(cfg.endpoints[1] == "https://os2.local:9200");
    assert(cfg.auth_kind == AuthKind.Basic && cfg.username == "admin" && cfg.password == "p@ss");

    // Bad URLs rejected.
    for b in ["", "ftp://localhost:9200", "http://"] {
        if let _c = parse_url(b) {
            panic("accepted bad url: " + b);
        }
    }
}

fn fake_env(key: str) -> opt[str] {
    if key == "OPENSEARCH_URL" { return some("https://search.example.com:9200"); }
    if key == "OPENSEARCH_API_KEY" { return some("k123"); }
    if key == "OPENSEARCH_COMPRESS" { return some("1"); }
    return none;
}

fn test_from_env() {
    guard let c = from_env(fake_env) else |e| { panic(e); }
    assert(c.config.endpoints[0] == "https://search.example.com:9200");
    assert(c.config.auth_kind == AuthKind.ApiKey && c.config.api_key == "k123");
    assert(c.config.use_gzip == true);
}

fn test_index_validation_and_errors() {
    assert(check_index("logs-2026.12") ?? false);
    assert(check_index("articles_v1") ?? false);
    for bad in ["", "..", "a/b", "a?b=1", "a#b", "bad name", "a..b"] {
        assert(!(check_index(bad) ?? false), "should reject: " + bad);
    }

    let se = parse_error(404, "{\"error\":{\"type\":\"index_not_found_exception\",\"reason\":\"no such index [items]\"},\"status\":404}");
    assert(se.status == 404 && se.error_type == "index_not_found_exception");
    let fmt = format_error(se);
    assert(fmt == "opensearch: HTTP 404 (index_not_found_exception): no such index [items]", fmt);

    let se2 = parse_error(401, "{\"error\":\"Unauthorized\",\"status\":401}");
    assert(format_error(se2) == "opensearch: HTTP 401: Unauthorized");
}

// --- In-process mock OpenSearch / Elasticsearch server ---

gc struct MockState {
    lock: mutex,
    last_auth: str,
    last_method: str,
    last_path: str,
    last_content_type: str,
    last_body: str,
    last_was_gzip: bool,
}

fn new_mock_state() -> MockState {
    return MockState {
        lock: make_mutex(),
        last_auth: "",
        last_method: "",
        last_path: "",
        last_content_type: "",
        last_body: "",
        last_was_gzip: false,
    };
}

fn read_http_req(fd: i32) -> opt[http.Request] {
    let dl = until_of(time.mono() + 5_000_000_000);
    let buf = b"";
    for _i in 0..64 {
        let rr = net.recv_until(fd, 65536, dl);
        guard let chunk = rr else { return none; }
        if len(chunk) == 0 { return none; }
        buf = buf + chunk;
        let pr = http.parse(buf);
        if let req = pr { return some(req); }
    }
    return none;
}

fn send_resp(fd: i32, status: int, text: str, body: bytes, gzip_out: bool) {
    let payload = body;
    let extra = "";
    if gzip_out && len(body) > 0 {
        payload = compress.gzip(body) ?? body;
        extra = "Content-Encoding: gzip\r\n";
    }
    let out = "HTTP/1.1 " + to_str(status) + " " + text + "\r\n" +
        "Content-Type: application/json\r\n" + extra +
        "Content-Length: " + to_str(len(payload)) + "\r\nConnection: close\r\n\r\n";
    let _ = net.send(fd, to_bytes(out) + payload);
}

fn handle_conn(fd: i32, st: MockState) {
    defer net.close(fd);
    guard let req = read_http_req(fd) else { return; }

    let ce = strings.to_lower(http.header_or(req, "content-encoding", ""));
    let was_gzip = (ce == "gzip");
    let body_bytes = req.body;
    if was_gzip && len(body_bytes) > 0 {
        body_bytes = compress.gunzip(body_bytes, 1048576) ?? b"";
    }
    let body_str = to_str(body_bytes);
    let accept_gz = strings.contains(strings.to_lower(http.header_or(req, "accept-encoding", "")), "gzip");

    mutex_lock(st.lock);
    st.last_auth = http.header_or(req, "authorization", "");
    st.last_method = req.method;
    st.last_path = req.path;
    st.last_content_type = http.header_or(req, "content-type", "");
    st.last_body = body_str;
    st.last_was_gzip = was_gzip;
    mutex_unlock(st.lock);

    if req.method == "HEAD" && req.path == "/" {
        send_resp(fd, 200, "OK", b"", false);
        return;
    }
    if req.method == "GET" && req.path == "/" {
        send_resp(fd, 200, "OK", to_bytes("{\"name\":\"node-1\",\"cluster_name\":\"os-cluster\",\"version\":{\"number\":\"2.17.1\",\"distribution\":\"opensearch\"}}"), accept_gz);
        return;
    }
    if req.path == "/_cluster/health" {
        send_resp(fd, 200, "OK", to_bytes("{\"cluster_name\":\"os-cluster\",\"status\":\"green\",\"timed_out\":false,\"number_of_nodes\":3,\"active_primary_shards\":5,\"active_shards\":10,\"unassigned_shards\":0}"), accept_gz);
        return;
    }
    if req.method == "HEAD" && req.path == "/articles" {
        send_resp(fd, 200, "OK", b"", false);
        return;
    }
    if req.method == "HEAD" && req.path == "/missing" {
        send_resp(fd, 404, "Not Found", b"", false);
        return;
    }
    if req.method == "PUT" && req.path == "/articles" {
        send_resp(fd, 200, "OK", to_bytes("{\"acknowledged\":true}"), false);
        return;
    }
    if strings.has_prefix(req.path, "/articles/_doc/1") && req.method == "PUT" {
        send_resp(fd, 201, "Created", to_bytes("{\"_index\":\"articles\",\"_id\":\"1\",\"_version\":1,\"result\":\"created\",\"_seq_no\":0,\"_primary_term\":1}"), false);
        return;
    }
    if req.path == "/articles/_doc/1" && req.method == "GET" {
        send_resp(fd, 200, "OK", to_bytes("{\"_index\":\"articles\",\"_id\":\"1\",\"_version\":1,\"_seq_no\":0,\"_primary_term\":1,\"found\":true,\"_source\":{\"title\":\"Hello Slang\",\"views\":42}}"), accept_gz);
        return;
    }
    if req.path == "/articles/_doc/404" && req.method == "GET" {
        send_resp(fd, 404, "Not Found", to_bytes("{\"_index\":\"articles\",\"_id\":\"404\",\"found\":false}"), false);
        return;
    }
    if strings.has_prefix(req.path, "/articles/_update/1") {
        send_resp(fd, 200, "OK", to_bytes("{\"_index\":\"articles\",\"_id\":\"1\",\"_version\":2,\"result\":\"updated\",\"_seq_no\":1,\"_primary_term\":1}"), false);
        return;
    }
    if strings.has_prefix(req.path, "/articles/_doc/1") && req.method == "DELETE" {
        send_resp(fd, 200, "OK", to_bytes("{\"_index\":\"articles\",\"_id\":\"1\",\"_version\":3,\"result\":\"deleted\",\"_seq_no\":2,\"_primary_term\":1}"), false);
        return;
    }
    if req.path == "/articles/_count" {
        send_resp(fd, 200, "OK", to_bytes("{\"count\":7}"), false);
        return;
    }
    if strings.has_prefix(req.path, "/articles/_search") {
        send_resp(fd, 200, "OK", to_bytes("{\"took\":4,\"timed_out\":false,\"_scroll_id\":\"scr-1\",\"hits\":{\"total\":{\"value\":1,\"relation\":\"eq\"},\"max_score\":1.5,\"hits\":[{\"_index\":\"articles\",\"_id\":\"1\",\"_score\":1.5,\"_source\":{\"title\":\"Hello Slang\",\"views\":42}}]}}"), accept_gz);
        return;
    }
    if req.path == "/_search/scroll" && req.method == "POST" {
        send_resp(fd, 200, "OK", to_bytes("{\"took\":1,\"timed_out\":false,\"_scroll_id\":\"scr-1\",\"hits\":{\"total\":{\"value\":1,\"relation\":\"eq\"},\"hits\":[]}}"), false);
        return;
    }
    if req.path == "/_search/scroll" && req.method == "DELETE" {
        send_resp(fd, 200, "OK", to_bytes("{\"succeeded\":true,\"num_freed\":1}"), false);
        return;
    }
    if strings.has_prefix(req.path, "/_bulk") {
        send_resp(fd, 200, "OK", to_bytes("{\"took\":5,\"errors\":true,\"items\":[{\"index\":{\"_index\":\"articles\",\"_id\":\"1\",\"status\":201}},{\"create\":{\"_index\":\"articles\",\"_id\":\"1\",\"status\":409,\"error\":{\"type\":\"version_conflict_engine_exception\",\"reason\":\"document already exists\"}}}]}"), accept_gz);
        return;
    }
    send_resp(fd, 404, "Not Found", to_bytes("{\"error\":{\"type\":\"index_not_found_exception\",\"reason\":\"no such index\"},\"status\":404}"), false);
}

fn serve_mock(lfd: i32, st: MockState, max_conns: int) {
    for _i in 0..max_conns {
        let ar = net.accept(lfd);
        guard let cfd = ar else { return; }
        handle_conn(cfd, st);
    }
}

fn test_mock_server_end_to_end() {
    guard let lfd = net.listen(0) else |e| { panic(e); }
    defer net.close(lfd);
    guard let port = net.port(lfd) else |e| { panic(e); }

    let st = new_mock_state();
    spawn serve_mock(lfd, st, 30);

    let cfg = default_config("http://127.0.0.1:" + to_str(port));
    cfg.auth_kind = AuthKind.Basic;
    cfg.username = "admin";
    cfg.password = "secret";
    guard let c = new_client(cfg) else |e| { panic(e); }
    defer close(c);
    let dl = until_of(time.mono() + 5_000_000_000);

    // Ping, info, cluster_health.
    assert(ping(c, dl) ?? false);
    assert(strings.has_prefix(st.last_auth, "Basic "), st.last_auth);

    guard let ci = info(c, dl) else |e| { panic(e); }
    assert(ci.version == "2.17.1" && ci.distribution == "opensearch");

    guard let ch = cluster_health(c, dl) else |e| { panic(e); }
    assert(ch.status == "green" && ch.number_of_nodes == 3);

    // Index CRUD.
    assert(create_index(c, "articles", "{\"settings\":{\"number_of_shards\":1}}", dl) ?? false);
    assert(index_exists(c, "articles", dl) ?? false);
    assert(!(index_exists(c, "missing", dl) ?? true));

    // Document CRUD.
    guard let wr = index_doc(c, "articles", "1", Article { title: "Hello Slang", views: 42 }, "true", dl) else |e| { panic(e); }
    assert(wr.outcome == "created" && wr.id == "1");
    assert(strings.contains(st.last_path, "refresh=true"), st.last_path);

    let gr: result[GetResult[Article], str] = get_doc(c, "articles", "1", dl);
    guard let got = gr else |e| { panic(e); }
    assert(got.found == true);
    guard let src = got.source else { panic("missing source"); }
    assert(src.title == "Hello Slang" && src.views == 42);

    let gr404: result[GetResult[Article], str] = get_doc(c, "articles", "404", dl);
    guard let got404 = gr404 else |e| { panic(e); }
    assert(got404.found == false);

    guard let ur = update_doc(c, "articles", "1", "{\"views\":43}", "", dl) else |e| { panic(e); }
    assert(ur.outcome == "updated" && ur.version == 2);

    guard let cnt = count(c, "articles", "", dl) else |e| { panic(e); }
    assert(cnt == 7);

    // Search + Scroll.
    let sr: result[SearchResponse[Article], str] = search_with_scroll(c, "articles", "{\"query\":{\"match_all\":{}}}", "1m", dl);
    guard let sres = sr else |e| { panic(e); }
    assert(sres.total == 1 && len(sres.hits) == 1 && sres.hits[0].source.title == "Hello Slang" && sres.scroll_id == "scr-1");

    let sr2: result[SearchResponse[Article], str] = scroll_next(c, "scr-1", "1m", dl);
    guard let sres2 = sr2 else |e| { panic(e); }
    assert(len(sres2.hits) == 0);
    assert(clear_scroll(c, "scr-1", dl) ?? false);

    // Bulk with partial failure reporting.
    let b = new_bulk();
    let _b1 = bulk_index(b, "articles", "1", Article { title: "One", views: 1 });
    let _b2 = bulk_create(b, "articles", "1", Article { title: "Dup", views: 2 });
    assert(bulk_len(b) == 2);
    guard let bres = bulk_exec(c, b, "wait_for", dl) else |e| { panic(e); }
    assert(bres.errors == true && bres.count == 2 && len(bres.failed) == 1);
    assert(bres.failed[0].op == "create" && bres.failed[0].status == 409);
    assert(bulk_len(b) == 0);
    assert(st.last_content_type == "application/x-ndjson", st.last_content_type);

    // Delete doc.
    guard let dr = delete_doc(c, "articles", "1", "", dl) else |e| { panic(e); }
    assert(dr.outcome == "deleted");

    // SigV4 + Gzip + multi-node failover.
    let fcfg = default_config("http://127.0.0.1:1");
    fcfg.endpoints = ["http://127.0.0.1:1", "http://127.0.0.1:" + to_str(port)];
    fcfg.use_gzip = true;
    fcfg.auth_kind = AuthKind.SigV4;
    fcfg.aws_access_key = "AKIAEXAMPLE";
    fcfg.aws_secret_key = "SECRETEXAMPLE";
    fcfg.aws_region = "us-east-1";
    fcfg.aws_service = "es";
    guard let fc = new_client(fcfg) else |e| { panic(e); }
    defer close(fc);
    guard let fi = info(fc, dl) else |e| { panic("failover info failed: " + e); }
    assert(fi.version == "2.17.1");
    assert(strings.has_prefix(st.last_auth, "AWS4-HMAC-SHA256 "), st.last_auth);
}
